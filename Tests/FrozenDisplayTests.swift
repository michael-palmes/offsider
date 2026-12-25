import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Frozen display", .serialized)
@MainActor
struct FrozenDisplayTests {
    static let simulator = DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)
    static let iPhone = DeviceID(rawValue: "00008130-0000000000000ABC", platform: .ios)

    static func tree(_ label: String) -> UITree {
        FakeUI.tree([FakeUI.node(.button, label: label, frame: FakeUI.frame(20, 100, 200, 44))])
    }

    static func picture(marked: [(x: Int, y: Int)] = []) throws -> Data {
        try ScreenImage.encode(TestImages.make(width: 30, height: 60, marked: marked), as: .png)
    }

    /// Screenshots of one device in turn against one private directory and a clock the test moves, with a scripted recovery.
    @MainActor
    final class Harness {
        let directory: String
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var cacheOn = true
        var screen: UIScreenInfo?
        /// What each capture taken to check a freeze shows, the last repeating; empty repeats the capture being checked.
        var fresh: [(picture: Data, tree: UITree)] = []
        /// What each capture after a recovery shows, the last repeating; empty leaves recovery unsent, as on a backend that cannot press Lock.
        var afterRecovery: [(picture: Data, tree: UITree)] = []
        var restartError: (any Error)?
        /// Runs as Lock would be sent.
        var onRestart: (() throws -> Void)?
        /// Runs as each further capture is taken, as another command would act meanwhile.
        var onRecapture: (() throws -> Void)?
        private(set) var restarts = 0
        /// Captures taken after the first one of the last `shot`.
        private(set) var recaptures = 0
        let console = ConsoleCapture()

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("frozen-\(UUID().uuidString)").path
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }

        func remove() {
            try? FileManager.default.removeItem(atPath: directory)
        }

        var err: String { console.err }

        var recordURL: URL { URL(fileURLWithPath: directory).appendingPathComponent(FrozenDisplayRecord.fileName(device: FrozenDisplayTests.simulator.rawValue)) }

        @discardableResult
        func shot(_ tree: UITree, _ png: Data, device: DeviceID = FrozenDisplayTests.simulator) async throws -> FrozenDisplay.Outcome {
            let directory = directory
            let environment = TreeCacheEnvironment(directory: { directory }, cacheOn: cacheOn, now: { [unowned self] in now }, sleep: { [unowned self] in now += $0 / .seconds(1) })
            let platform = device.platform
            let screen = screen
            let capture = try ScreenCapture.make(png: png, platform: platform, screen: screen)
            var script = fresh.isEmpty ? [(picture: png, tree: tree)] : fresh
            recaptures = 0
            let restart: (@MainActor () async throws -> Void)? = afterRecovery.isEmpty ? nil : { [unowned self] in
                restarts += 1
                try onRestart?()
                if let restartError { throw restartError }
                script = afterRecovery
            }
            return try await TreeCacheEnvironment.$current.withValue(environment) {
                try await Console.$current.withValue(console.console(out: .agent, err: .agent)) {
                    try await FrozenDisplay.screen(capture, tree: tree, device: device, restart: restart) { [unowned self] in
                        now += 0.1
                        recaptures += 1
                        try onRecapture?()
                        let next = script.count > 1 ? script.removeFirst() : script[0]
                        return FrozenDisplay.Shot(capture: try ScreenCapture.make(png: next.picture, platform: platform, screen: screen), tree: next.tree)
                    }
                }
            }
        }
    }

    /// The notices `screenshot` gives for each tree in turn, all over the same picture unless `images` says otherwise, with no recovery.
    static func warnings(trees: [UITree], images: [Data]? = nil, screen: UIScreenInfo? = nil, device: DeviceID = simulator, cacheOn: Bool = true) async throws -> String {
        let harness = try Harness()
        defer { harness.remove() }
        harness.cacheOn = cacheOn
        harness.screen = screen
        let same = try picture()
        for (index, tree) in trees.enumerated() {
            try await harness.shot(tree, images?[index] ?? same, device: device)
        }
        if !cacheOn { #expect(try FileManager.default.contentsOfDirectory(atPath: harness.directory).isEmpty) }
        return harness.err
    }

    @Test("the same picture over a changed tree warns, naming lock, then wake")
    func frozen() async throws {
        let err = try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")])
        #expect(err.contains("This screenshot matches the last one, though the elements on screen changed"))
        #expect(err.contains("offsider button lock --device \(Self.simulator.rawValue)"))
        #expect(err.contains("then `offsider wake --device \(Self.simulator.rawValue)`."))
        #expect(err.contains("with masks placed for a screen it does not show (maskUnproven)"))
    }

    @Test("a still screen, a new picture and the first capture stay quiet")
    func quiet() async throws {
        #expect(try await Self.warnings(trees: [Self.tree("Log in")]).isEmpty)
        #expect(try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Log in")]).isEmpty)
        let other = try Self.picture(marked: [(5, 5)])
        #expect(try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")], images: [try Self.picture(), other]).isEmpty)
    }

    /// A 402 x 874 point screen at one pixel a point, marked at each point given.
    static func screenPicture(marked: [(x: Int, y: Int)] = []) throws -> Data {
        try ScreenImage.encode(TestImages.make(width: 402, height: 874, marked: marked), as: .png)
    }

    static let screen = UIScreenInfo(width: 402, height: 874, captureArrivesUpright: true)

    @Test("a frozen display whose status bar clock and bottom edge still change warns, and a change between them stays quiet")
    func bandsLeftOut() async throws {
        let moved = try Self.screenPicture(marked: [(30, 20), (200, 860)])
        let err = try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")], images: [try Self.screenPicture(), moved], screen: Self.screen)
        #expect(err.contains("This screenshot matches the last one, though the elements on screen changed"))

        let changed = try Self.screenPicture(marked: [(200, 400)])
        #expect(try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")], images: [try Self.screenPicture(), changed], screen: Self.screen).isEmpty)
    }

    @Test("an element wholly in the status bar or bottom edge is no tree change, as the picture leaves those rows out")
    func bandElementsLeftOut() {
        let plain = FakeUI.tree([FakeUI.node(.button, label: "Log in", frame: FakeUI.frame(20, 100, 200, 44))])
        let clock = FakeUI.tree([
            FakeUI.node(.button, label: "Log in", frame: FakeUI.frame(20, 100, 200, 44)),
            FakeUI.node(.text, label: "9:41", frame: FakeUI.frame(30, 14, 40, 20)),
            FakeUI.node(.other, label: "Home indicator", frame: FakeUI.frame(130, 850, 140, 8)),
        ])
        #expect(FrozenDisplayRecord.digest(tree: plain, leavingOut: FrozenDisplay.bands) == FrozenDisplayRecord.digest(tree: clock, leavingOut: FrozenDisplay.bands))
        #expect(FrozenDisplayRecord.digest(tree: plain) != FrozenDisplayRecord.digest(tree: clock))
    }

    @Test("an emulator is never checked")
    func onlySimulators() async throws {
        let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
        #expect(try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")], device: emulator).isEmpty)
    }

    @Test("with the tree cache off no digest is kept, so nothing warns")
    func cacheOff() async throws {
        #expect(try await Self.warnings(trees: [Self.tree("Log in"), Self.tree("Home")], cacheOn: false).isEmpty)
    }

    @Test("the record holds digests, positions and a time only, so no label reaches the disk, and a value change alone is no tree change")
    func digestsOnly() throws {
        var record = FrozenDisplayRecord(image: FrozenDisplayRecord.digest(pixels: Data([1])), tree: Self.tree("Secret label"))
        record.recoveredAt = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(record.elements?.frames.contains("20,100,200,44") == true)
        #expect(!String(decoding: record.encoded(), as: UTF8.self).contains("Secret"))
        #expect(FrozenDisplayRecord(data: record.encoded()) == record)
        #expect(FrozenDisplayRecord.digest(tree: FakeUI.tree([FakeUI.node(.textField, label: "Name", value: "a", frame: FakeUI.frame(1, 1, 9, 9))]))
            == FrozenDisplayRecord.digest(tree: FakeUI.tree([FakeUI.node(.textField, label: "Name", value: "b", frame: FakeUI.frame(1, 1, 9, 9))])))
    }

    /// One sign-in screen before and after its app is stopped and launched again: the same text in the same places, built afresh.
    static func signIn(relaunched: Bool, heading: String = "Welcome back") -> UITree {
        let suffix = relaunched ? "b41" : "7f2"
        let fields = [
            FakeUI.node(.textField, id: "field-\(suffix)-1", label: "Email", value: relaunched ? nil : "a@example.com", frame: FakeUI.frame(24, 300, 354, 44)),
            FakeUI.node(.secureTextField, id: "field-\(suffix)-2", label: "Password", frame: FakeUI.frame(24, relaunched ? 360.2 : 360, 354, 44)),
        ]
        let body = [
            FakeUI.node(.header, id: "title-\(suffix)", label: heading, frame: FakeUI.frame(24, 200, 354, 40)),
            FakeUI.node(.other, id: "form-\(suffix)", frame: FakeUI.frame(24, 300, 354, 104), children: relaunched ? fields.reversed() : fields),
            FakeUI.node(relaunched ? .other : .button, id: "submit-\(suffix)", label: "Log in", frame: FakeUI.frame(24, 440, 354, 50)),
        ]
        return FakeUI.tree(relaunched ? [FakeUI.node(.other, frame: FakeUI.frame(0, 0, 402, 874), children: body)] : body)
    }

    @Test("a relaunch onto the same screen, with new ids, roles, wrappers, order and a fraction of a point, is no tree change, while new text is")
    func relaunchSameScreen() async throws {
        #expect(FrozenDisplayRecord.digest(tree: Self.signIn(relaunched: false)) == FrozenDisplayRecord.digest(tree: Self.signIn(relaunched: true)))
        #expect(try await Self.warnings(trees: [Self.signIn(relaunched: false), Self.signIn(relaunched: true)]).isEmpty)
        #expect(try await Self.warnings(trees: [Self.signIn(relaunched: false), Self.signIn(relaunched: true, heading: "Create an account")]).contains("the elements on screen changed"))
    }

    @Test("a recovered capture says so in --json and on its manifest line, and every other capture leaves the key out")
    func recoveredReported() throws {
        var report = ScreenshotReport(path: nil, width: 1, height: 1, pixelsPerPoint: nil, region: nil, orientation: nil, upright: true, format: .png)
        #expect(!report.jsonLine().contains("recovered"))
        report.recovered = "display"
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(report.jsonLine().utf8)) as? [String: Any])
        #expect(payload["recovered"] as? String == "display")

        let plain = RunManifestLine(n: 1, file: "001.png", command: "screenshot", time: Date(timeIntervalSince1970: 0), ms: 40, exit: 0)
        #expect(!plain.jsonLine().contains("recovered"))
        let line = RunManifestLine(n: 2, file: "002.png", command: "screenshot", time: Date(timeIntervalSince1970: 0), ms: 900, exit: 0, recovered: "display")
        #expect(line.jsonLine().contains(#""recovered":"display""#))
        #expect(try RunManifestLine(jsonLine: line.jsonLine()) == line)
    }

    @Test("a record from an older build is not read, so an upgrade never takes its first capture for a frozen one")
    func olderRecordIgnored() {
        #expect(FrozenDisplayRecord(data: Data(#"{"v":3,"image":"a","tree":"b"}"#.utf8)) == nil)
    }

    /// The marked pixels an outcome's picture shows.
    static func marks(_ outcome: FrozenDisplay.Outcome) -> [[Int]] {
        TestImages.markedPixels(outcome.shot.capture.image).map { [$0.x, $0.y] }
    }

    // MARK: Telling a change from an incomplete read

    /// A page with a toolbar around its rows, as a read that overlapped another can lose it, or a row's own children.
    static func page(_ title: String = "Sign up", toolbar: Bool = true, rowText: Bool = true, wrapper: Bool = true) -> UITree {
        let text = FakeUI.node(.text, id: "row-text", label: "Show password", frame: FakeUI.frame(16, 257, 120, 20))
        let row = FakeUI.node(.switch, id: "row", label: "Show password", frame: FakeUI.frame(16, 253, 358, 28), children: rowText ? [text] : [])
        let body = [FakeUI.node(.header, label: title, frame: FakeUI.frame(100, 60, 10 * Double(title.count), 20)), row]
        return FakeUI.tree((wrapper ? [FakeUI.node(.other, frame: FakeUI.frame(0, 0, 402, 874), children: body)] : body)
            + (toolbar ? [FakeUI.node(.group, label: "Toolbar", frame: FakeUI.frame(0, 0, 402, 874))] : []))
    }

    @Test("elements only missing or only added could be an incomplete read, and only a move, a new name or a swap proves the screen changed")
    func changeEvidence() {
        func change(_ before: UITree, _ after: UITree) -> FrozenDisplayRecord.Change {
            FrozenDisplayRecord(image: "", tree: after).change(since: FrozenDisplayRecord(image: "", tree: before))
        }
        #expect(change(Self.page(), Self.page()) == .none)
        #expect(change(Self.page(), Self.page(toolbar: false)) == .unsure)
        #expect(change(Self.page(toolbar: false), Self.page()) == .unsure)
        #expect(change(Self.page(), Self.page(rowText: false)) == .unsure)
        #expect(change(Self.page(), Self.page("Home")) == .certain)
        #expect(change(Self.tree("Log in"), Self.tree("Home")) == .certain, "a new name in the same place")
        let many = FakeUI.tree((0...FrozenDisplayRecord.maximumFrames).map { FakeUI.node(.text, label: "\($0)", frame: FakeUI.frame(0, 100, 10, 10)) })
        #expect(change(Self.page(), many) == .unsure, "too many elements to keep")
    }

    @Test("the largest record still reads back, so the time of the last recovery is never lost to its size")
    func largestRecordReads() {
        let frame = FakeUI.frame(-99_999, -99_999, 400_000, 400_000)
        let small = FakeUI.frame(-99_999, -99_999, 99_999, 99_999)
        func record(_ frame: UIFrame) -> FrozenDisplayRecord {
            let nodes = (0..<FrozenDisplayRecord.maximumFrames).map { FakeUI.node(.text, label: "\($0)", frame: frame) }
            var record = FrozenDisplayRecord(image: FrozenDisplayRecord.digest(pixels: Data()), tree: UITree(platform: .ios, device: "", roots: nodes.map { FakeUI.node(.other, children: [$0]) }))
            record.recoveredAt = Date(timeIntervalSince1970: 1_800_000_000)
            return record
        }
        #expect(record(frame).elements == nil)
        #expect(record(small).elements?.frames.count == FrozenDisplayRecord.maximumFrames)
        #expect(record(small).encoded().count < FrozenDisplayRecord.maximumBytes)
    }

    @Test("one incomplete read, now or in the last capture, presses nothing, and the fuller tree places the masks")
    func incompleteReadPressesNothing() async throws {
        let full = Self.page(), short = Self.page(toolbar: false, rowText: false)
        for (last, now, fresh) in [(full, short, full), (short, full, full), (short, full, short), (full, short, short)] {
            let harness = try Harness()
            defer { harness.remove() }
            harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), full)]
            harness.fresh = [(try Self.picture(), fresh)]

            try await harness.shot(last, try Self.picture())
            let outcome = try await harness.shot(now, try Self.picture())

            #expect(harness.restarts == 0)
            #expect(!outcome.recovered)
            #expect(outcome.shot.tree == (now == full || fresh == full ? full : short))
            // Twice short, or twice full after a short one: the screen may have changed, so it warns and says the masks are unproven.
            #expect(outcome.unproven == (now == fresh))
            #expect(harness.err.contains("display may be frozen") == (now == fresh))
        }
    }

    @Test("a new picture whose tree only lost elements is read again: a whole read places the masks, a closed view costs one more read, and one that never agrees proves no mask")
    func lostElementsAreReadAgain() async throws {
        let full = Self.page(), noToolbar = Self.page(toolbar: false), noRow = Self.page(toolbar: false, rowText: false)
        let moved = try Self.picture(marked: [(5, 5)])
        let cases: [(name: String, now: UITree, fresh: [UITree], tree: UITree, reads: Int, overlapped: Bool)] = [
            ("cut short once", noToolbar, [full, full], full, 2, false),
            ("a closed view", noToolbar, [noToolbar], noToolbar, 1, false),
            ("cut short each time", noRow, [noToolbar, noRow, noToolbar], noToolbar, 3, true),
        ]
        for (name, now, fresh, tree, reads, overlapped) in cases {
            let harness = try Harness()
            defer { harness.remove() }
            harness.afterRecovery = [(moved, full)]
            try await harness.shot(full, try Self.picture())
            harness.fresh = fresh.map { (moved, $0) }
            let outcome = try await harness.shot(now, moved)
            #expect(harness.restarts == 0, "\(name)")
            #expect(harness.recaptures == reads, "\(name)")
            #expect(outcome.shot.tree == (overlapped ? tree.overlapping() : tree), "\(name)")
            #expect(ScreenCapture.unproven(outcome.shot.tree) == (overlapped ? "overlap" : nil), "\(name)")
        }
    }

    @Test("a capture that may press nothing, as of a held finger, is read again once at most, and is unproven when that read lists another number of elements")
    func heldFingerIsReadAgainOnce() async throws {
        let full = Self.page(), noToolbar = Self.page(toolbar: false)
        let moved = try Self.picture(marked: [(5, 5)])
        for (fresh, unproven) in [(noToolbar, nil), (full, "overlap")] {
            let harness = try Harness()
            defer { harness.remove() }
            try await harness.shot(full, try Self.picture())
            harness.fresh = [(moved, fresh)]
            let outcome = try await harness.shot(noToolbar, moved)
            #expect(harness.recaptures == 1)
            #expect(ScreenCapture.unproven(outcome.shot.tree) == unproven)
        }
    }

    @Test("a recovery another command began while the tree was read again keeps its sign and its time, and leaves the picture unproven even when it has ended", arguments: [(true, true), (true, false), (false, true)])
    func rereadsKeepAnotherRecoverysSign(agrees: Bool, underWay: Bool) async throws {
        let full = Self.page(), noToolbar = Self.page(toolbar: false)
        let moved = try Self.picture(marked: [(5, 5)])
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.shot(full, try Self.picture())
        let began = harness.now
        harness.fresh = [(moved, agrees ? noToolbar : full)]
        harness.onRecapture = {
            var record = try #require(FrozenDisplayRecord(data: try Data(contentsOf: harness.recordURL)))
            (record.recoveredAt, record.recovering) = (began, underWay)
            try OffsiderPrivateDirectory.writeAtomically(record.encoded(), named: harness.recordURL.lastPathComponent, in: harness.directory)
        }
        let outcome = try await harness.shot(noToolbar, moved)
        let kept = try #require(FrozenDisplayRecord(data: try Data(contentsOf: harness.recordURL)))
        #expect(kept.recovering == underWay && kept.recoveredAt == began)
        #expect(outcome.unproven == agrees && (ScreenCapture.unproven(outcome.shot.tree) == "overlap") == !agrees)
        #expect(harness.err.contains("cannot tell that the screen has been still since") == agrees)
    }

    @Test("a new picture whose tree gained an element, is the same, or is the first costs no second read, and a second read that fails keeps the picture unproven")
    func ordinaryScreensAreReadOnce() async throws {
        let full = Self.page(), noToolbar = Self.page(toolbar: false)
        let moved = try Self.picture(marked: [(5, 5)])
        for (last, now) in [(noToolbar, full), (full, full), (full, Self.page("Home", toolbar: false))] {
            let harness = try Harness()
            defer { harness.remove() }
            try await harness.shot(last, try Self.picture())
            #expect(harness.recaptures == 0)
            #expect(try await harness.shot(now, moved).shot.tree == now)
            #expect(harness.recaptures == 0)
        }
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.shot(full, try Self.picture())
        harness.fresh = [(Data(), full)]
        #expect(try await harness.shot(noToolbar, moved).shot.tree == noToolbar.overlapping())
    }

    @Test("over one still picture, every read that leaves something out is unproven, none presses Lock, and a whole one clears it")
    func incompleteReadsClear() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let full = Self.page(), noToolbar = Self.page(toolbar: false), noRow = Self.page(rowText: false)
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), full)]

        var unproven: [Bool] = []
        for tree in [full, noToolbar, noToolbar, full, noToolbar, noRow, full] {
            unproven.append(try await harness.shot(tree, try Self.picture()).unproven)
        }

        #expect(unproven == [false, true, true, false, true, true, false])
        #expect(harness.restarts == 0)
    }

    @Test("a first read that left something out clears itself after two whole ones agree, but not when a label changed too")
    func shortFirstReadClears() async throws {
        let renamed = FakeUI.tree([
            FakeUI.node(.header, label: "Sign in", frame: FakeUI.frame(100, 60, 70, 20)),
            FakeUI.node(.text, label: "Welcome", frame: FakeUI.frame(16, 257, 120, 20)),
        ])
        for (first, now, later) in [(Self.page(toolbar: false), Self.page(), false), (FakeUI.tree([FakeUI.node(.header, label: "Sign up", frame: FakeUI.frame(100, 60, 70, 20))]), renamed, true)] {
            let harness = try Harness()
            defer { harness.remove() }
            try await harness.shot(first, try Self.picture())
            #expect(try await harness.shot(now, try Self.picture()).unproven)
            #expect(try await harness.shot(now, try Self.picture()).unproven == later)
        }
    }

    @Test("every screenshot of a display that stays frozen is unproven, whether nothing could be pressed or a recovery did not help, until the picture changes", arguments: [false, true])
    func markLasts(recovers: Bool) async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home"), still = try Self.picture()
        if recovers { harness.afterRecovery = [(still, home)] }

        #expect(try await harness.shot(Self.tree("Log in"), still).unproven == false)
        for tree in [home, home, Self.tree("Settings"), home] {
            harness.now += 6 * 60
            #expect(try await harness.shot(tree, still).unproven)
        }
        #expect(harness.err.components(separatedBy: "This screenshot matches the last one").count == 5)
        #expect(harness.restarts == (recovers ? 1 : 0), "a recovery that did not help is not tried on the same picture again")

        #expect(try await harness.shot(home, try Self.picture(marked: [(5, 5)])).unproven == false)
        #expect(try await harness.shot(home, try Self.picture(marked: [(5, 5)])).unproven == false)
    }

    @Test("a page pushed over the screen a display froze on keeps the mark, though the tree still lists that screen beneath it")
    func pushedPageStaysMarked() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        func screen(_ id: String, _ title: String, _ text: String, at y: Double) -> UINode {
            FakeUI.node(.group, id: id, frame: FakeUI.frame(0, 0, 402, 874), children: [
                FakeUI.node(.header, label: title, frame: FakeUI.frame(60, 70, 282, 22)),
                FakeUI.node(.text, label: text, frame: FakeUI.frame(16, y, 370, 22)),
            ])
        }
        let home = screen("home", "Home", "Balance", at: 300)
        let pushed = FakeUI.tree([home, screen("details", "Details", "Ready", at: 600)])

        #expect(try await harness.shot(FakeUI.tree([home]), try Self.picture()).unproven == false)
        for _ in 0..<3 { #expect(try await harness.shot(pushed, try Self.picture()).unproven) }
    }

    @Test("each screenshot of an unchanged picture writes its record again, so a long freeze does not outlive it")
    func recordStaysFresh() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.shot(Self.tree("Log in"), try Self.picture())
        for tree in [Self.tree("Home"), Self.tree("Log in")] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -590)], ofItemAtPath: harness.recordURL.path)
            try await harness.shot(tree, try Self.picture())
            TreeCache.sweep(harness.directory, now: Date(timeIntervalSinceNow: 60))
            #expect(FileManager.default.fileExists(atPath: harness.recordURL.path))
        }
        #expect(try await harness.shot(Self.tree("Home"), try Self.picture()).unproven)
    }

    @Test("a freeze needs a fresh capture to agree: one that moved is an ordinary change of screen, kept once still, with nothing pressed or warned")
    func movedOnFreshCapture() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.page("Home")
        harness.afterRecovery = [(try Self.picture(marked: [(1, 1)]), home)]
        harness.fresh = [(try Self.picture(marked: [(5, 50)]), home), (try Self.picture(marked: [(5, 40)]), home), (try Self.picture(marked: [(5, 30)]), home)]

        try await harness.shot(Self.page(), try Self.picture())
        let outcome = try await harness.shot(home, try Self.picture())

        #expect(harness.restarts == 0)
        #expect(!outcome.recovered && !outcome.unproven)
        #expect(Self.marks(outcome) == [[5, 30]])
        #expect(harness.err.isEmpty)
    }

    @Test("a fresh capture that fails presses nothing, keeps the first capture and says its masks are unproven")
    func freshCaptureFails() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), Self.tree("Home"))]
        harness.fresh = [(Data(), Self.tree("Home"))]

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let outcome = try await harness.shot(Self.tree("Home"), try Self.picture())

        #expect(harness.restarts == 0)
        #expect(!outcome.recovered && outcome.unproven)
        #expect(outcome.shot.tree == Self.tree("Home"))
    }

    // MARK: A still screen after a recovery

    /// The screen after Lock and Home: `moving` one capture each, then `end` for good.
    static func recovery(_ moving: [(picture: Data, tree: UITree)], end: (picture: Data, tree: UITree)) async throws -> (outcome: FrozenDisplay.Outcome, harness: Harness) {
        let harness = try Harness()
        harness.afterRecovery = moving + [end]
        try await harness.shot(tree("Log in"), try picture())
        return (try await harness.shot(tree("Home"), try picture()), harness)
    }

    @Test("a capture taken while the app slides in is never kept, though its tree already reads as settled, nor is one that only paused")
    func movingCaptureNeverKept() async throws {
        let home = Self.tree("Home")
        let slide = try [55, 50, 50, 45, 40, 40, 40].map { (picture: try Self.picture(marked: [(10, $0)]), tree: home) }
        let (outcome, harness) = try await Self.recovery(slide, end: (try Self.picture(marked: [(10, 30)]), home))
        defer { harness.remove() }
        #expect(outcome.recovered)
        #expect(Self.marks(outcome) == [[10, 30]])
    }

    @Test("a tree that changes over a still picture starts the wait again, and the masks come from the tree read last")
    func masksFromTheLastTree() async throws {
        let picture = try Self.picture(marked: [(10, 30)])
        let sliding = [400, 300, 200].map { y in (picture: picture, tree: FakeUI.tree([FakeUI.node(.secureTextField, id: "password", frame: FakeUI.frame(20, Double(y), 200, 44))])) }
        let settled = FakeUI.tree([FakeUI.node(.secureTextField, id: "password", frame: FakeUI.frame(20, 100, 200, 44))])
        let (outcome, harness) = try await Self.recovery(sliding, end: (picture, settled))
        defer { harness.remove() }
        #expect(outcome.recovered)
        #expect(outcome.shot.tree == settled)
    }

    @Test("a screen that never holds still withholds the screenshot within the limit, naming the command to run again, and the next freeze waits its 10 minutes")
    func neverStill() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let two = try [10, 11].map { (picture: try Self.picture(marked: [($0, 30)]), tree: Self.tree("Home")) }
        harness.afterRecovery = (0..<200).map { two[$0 % 2] }
        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let started = harness.now

        let error = await #expect(throws: CLIError.self) { try await harness.shot(Self.tree("Home"), try Self.picture()) }
        #expect(error?.reason == .maskUnproven)
        #expect(error?.hint == "offsider screenshot --device \(Self.simulator.rawValue)")
        #expect(harness.now.timeIntervalSince(started) < FrozenDisplay.settleLimit + 1)

        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), Self.tree("Profile"))]
        #expect(try await harness.shot(Self.tree("Profile"), try Self.picture()).recovered == false)
        #expect(harness.restarts == 1)
    }

    @Test("another app in front after the recovery withholds the screenshot, however still it is")
    func anotherAppInFront() async throws {
        func app(_ pid: Int, _ label: String) -> UITree {
            UITree(platform: .ios, device: "", roots: [FakeUI.node(.application, label: label, frame: FakeUI.frame(0, 0, 402, 874), pid: pid)])
        }
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), app(7, "Home screen"))]
        try await harness.shot(app(12, "Log in"), try Self.picture())
        let error = await #expect(throws: CLIError.self) { try await harness.shot(app(12, "Home"), try Self.picture()) }
        #expect(error?.reason == .maskUnproven)

        harness.now += 11 * 60
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), app(7, "Home screen")), (try Self.picture(marked: [(10, 40)]), app(12, "Home"))]
        let back = try await harness.shot(app(12, "Profile"), try Self.picture())
        #expect(back.recovered)
        #expect(Self.marks(back) == [[10, 40]])
    }

    @Test("a caret blinking in the field in focus does not keep a still screen waiting, and movement beside the field or in one without focus does")
    func caretBlinks() async throws {
        func form(focused: Bool) -> UITree {
            FakeUI.tree([FakeUI.node(.secureTextField, label: "Password", frame: FakeUI.frame(20, 300, 360, 44), state: UIState(focused: focused))])
        }
        func blinking(at point: (x: Int, y: Int), focused: Bool) async throws -> FrozenDisplay.Outcome {
            let harness = try Harness()
            defer { harness.remove() }
            harness.screen = Self.screen
            let two = try [[], [point]].map { (picture: try Self.screenPicture(marked: [(200, 500)] + $0), tree: form(focused: focused)) }
            harness.afterRecovery = (0..<200).map { two[$0 % 2] }
            try await harness.shot(Self.tree("Log in"), try Self.screenPicture())
            return try await harness.shot(form(focused: focused), try Self.screenPicture())
        }
        #expect(try await blinking(at: (30, 320), focused: true).recovered)
        await #expect(throws: CLIError.self) { try await blinking(at: (30, 320), focused: false) }
        await #expect(throws: CLIError.self) { try await blinking(at: (30, 600), focused: true) }
    }

    // MARK: Whole screenshots

    /// A simulator whose display repeats `frozen` until Home clears the lock screen Lock put up, then shows each of `after` in turn, holding the last.
    final class FreezingSimulator: WakeCommandTests.SimulatorLockFake {
        var frozen = Data()
        /// The tree beside each capture, holding the last, whether the display moves or not.
        var beside: [UITree] = []
        var after: [Data] = []
        private(set) var shots = 0
        private var shown = 0

        /// Lock, then one Home that clears it.
        func scriptPresses() {
            afterPresses = [WakeCommandTests.lockScreen, WakeCommandTests.unlocked]
            session.onPerform = { [unowned self] _ in pressed(at: 0) }
        }

        override func accessibilityTree(for id: DeviceID, point: UIPoint?) async throws -> UITree { beside[min(shots, beside.count - 1)] }

        override func screenshotPNG(for id: DeviceID) async throws -> Data {
            shots += 1
            guard session.calls.contains(.perform(.shortButtonPress(.home))) else { return frozen }
            shown += 1
            return after[min(shown, after.count) - 1]
        }
    }

    /// Takes one screenshot per tree on a device of its own, as a batch step or a command does, recovery included.
    @MainActor
    final class Shots {
        let device = DeviceID(rawValue: "00000000-0000-0000-0000-" + UUID().uuidString.suffix(12), platform: .ios)
        let harness: Harness

        init() throws { harness = try Harness() }

        func end() {
            DeviceClaims.current.release(DeviceLockKey(platform: .ios, id: device.rawValue))
            harness.remove()
        }

        func take(_ arguments: [String] = [], on backend: FakeDeviceBackend, batch: Bool = false) async throws -> ScreenshotReport {
            let harness = harness, directory = harness.directory
            let environment = TreeCacheEnvironment(directory: { directory }, cacheOn: true, now: { harness.now }, sleep: { harness.now += $0 / .seconds(1) })
            let command = try Screenshot.parse(["--device", device.rawValue, "--mask-secure"] + arguments)
            return try await TreeCacheEnvironment.$current.withValue(environment) {
                try await Console.$current.withValue(harness.console.console(out: .agent, err: .agent)) {
                    guard batch else {
                        return try await command.take(
                            try command.request(), on: DeviceRouter.Route(backend: backend, device: device), masks: try command.maskPlan(environment: [:]), recover: true
                        )
                    }
                    let context = BatchContext(backend: backend, device: device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                    guard case .screenshot(let report) = try await command.runInBatch(context: context, logger: OffsiderLogger()).detail else {
                        throw CLIError(errorDescription: "no screenshot")
                    }
                    return report
                }
            }
        }
    }

    /// A sign-up form whose password field sits at `y`.
    static func signUp(at y: Double, title: String = "Sign up") -> UITree {
        FakeUI.tree([
            FakeUI.node(.header, label: title, frame: FakeUI.frame(100, 60, 10 * Double(title.count), 20)),
            FakeUI.node(.secureTextField, id: "password", label: "Password", frame: FakeUI.frame(20, y, 360, 44)),
        ])
    }

    @Test("one incomplete tree sends no press, and the screenshot keeps the mask that tree lost", arguments: [false, true])
    func incompleteTreeSendsNothing(batch: Bool) async throws {
        let shots = try Shots()
        defer { shots.end() }
        let backend = FreezingSimulator(trees: [], screen: Self.screen)
        backend.scriptPresses()
        backend.frozen = try Self.screenPicture()
        backend.after = [try Self.screenPicture(marked: [(1, 400)])]
        backend.beside = [Self.page(), Self.page(rowText: false), Self.page()]
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try await shots.take(["--output", path, "--mask-id", "row-text"], on: backend, batch: batch)
        let report = try await shots.take(["--output", path, "--mask-id", "row-text"], on: backend, batch: batch)

        #expect(backend.session.calls.isEmpty)
        #expect(report.recovered == nil)
        #expect(report.maskedBy == [.secure: 0, .rules: 1])
        #expect(report.maskUnproven == nil)
        #expect(!shots.harness.err.contains("Warning:"))
    }

    @Test("after a recovery the file shows the screen once it stopped, with the password box where the field came to rest", arguments: [false, true])
    func onlyAStillScreenIsWritten(batch: Bool) async throws {
        let shots = try Shots()
        defer { shots.end() }
        let backend = FreezingSimulator(trees: [], screen: Self.screen)
        backend.scriptPresses()
        backend.frozen = try Self.screenPicture()
        // The typed text slides up beside a tree that already gives its last place, so only the last picture has it under the box.
        backend.after = try [620, 520, 420, 322].map { try Self.screenPicture(marked: [(30, $0)]) }
        backend.beside = [Self.signUp(at: 300, title: "Log in"), Self.signUp(at: 300)]
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try await shots.take(["--output", path], on: backend, batch: batch)
        let report = try await shots.take(["--output", path], on: backend, batch: batch)

        #expect(backend.session.calls == [.perform(.shortButtonPress(.lock)), .perform(.shortButtonPress(.home))])
        #expect(report.recovered == "display")
        #expect(report.maskedBy?[.secure] == 1)
        #expect(report.maskUnproven == nil)
        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(TestImages.markedPixels(image).isEmpty, "the typed text shows outside its box")
        #expect(ScreenshotMaskTests.pixel(image, 30, 322) == ScreenshotMaskTests.black)
    }

    @Test("a screen that never holds still writes neither the file nor an evidence run's copy")
    func neverStillWritesNothing() async throws {
        let shots = try Shots()
        defer { shots.end() }
        let fixture = try RunFixture()
        _ = try fixture.start()
        let backend = FreezingSimulator(trees: [], screen: Self.screen)
        backend.scriptPresses()
        backend.frozen = try Self.screenPicture()
        let two = try [400, 401].map { try Self.screenPicture(marked: [(30, $0)]) }
        backend.after = (0..<200).map { two[$0 % 2] }
        backend.beside = [Self.signUp(at: 300, title: "Log in"), Self.signUp(at: 300)]
        let path = ScreenshotMaskTests.temporaryPath()

        try await fixture.command(fixture.recorder("screenshot")) { _ = try await shots.take(on: backend) }
        let error = await #expect(throws: CLIError.self) {
            try await fixture.command(fixture.recorder("screenshot")) { _ = try await shots.take(["--output", path], on: backend) }
        }

        #expect(error?.reason == .maskUnproven)
        #expect(!FileManager.default.fileExists(atPath: path))
        let lines = fixture.manifest()
        #expect(lines.map(\.n) == [1, nil])
        #expect(lines.last?.file == nil && lines.last?.reason == "mask_unproven")
    }

    enum Kept: CaseIterable { case recoveredLately, pressFails, sameAfterwards }

    @Test("a frozen picture no fresh one replaces says maskUnproven: frozen, in the report and on its manifest line, with one warning", arguments: Kept.allCases)
    func keptPictureIsUnproven(why: Kept) async throws {
        let shots = try Shots()
        defer { shots.end() }
        let fixture = try RunFixture()
        _ = try fixture.start()
        let picture = try Self.screenPicture()
        let backend = FreezingSimulator(trees: [], screen: Self.screen)
        backend.scriptPresses()
        backend.frozen = picture
        backend.after = [picture]
        backend.beside = [Self.signUp(at: 200)]
        if why == .pressFails { backend.readError = CLIError(errorDescription: "No lock state.") }

        var report: ScreenshotReport?
        try await fixture.command(fixture.recorder("screenshot")) { _ = try await shots.take(on: backend) }
        if why == .recoveredLately {
            let name = FrozenDisplayRecord.fileName(device: shots.device.rawValue)
            let url = URL(fileURLWithPath: shots.harness.directory).appendingPathComponent(name)
            var record = try #require(FrozenDisplayRecord(data: try Data(contentsOf: url)))
            record.recoveredAt = shots.harness.now
            try record.encoded().write(to: url)
        }
        backend.beside = [Self.signUp(at: 300)]
        try await fixture.command(fixture.recorder("screenshot")) { report = try await shots.take(on: backend) }

        #expect(report?.maskUnproven == "frozen" && report?.recovered == nil)
        #expect(fixture.manifest().last?.maskUnproven == "frozen")
        #expect(shots.harness.err.components(separatedBy: "Warning:").count == 2, "\(shots.harness.err)")
        #expect(shots.harness.err.contains(why == .recoveredLately ? "at most once in 10 minutes" : why == .pressFails ? "recovery stopped: No lock state." : "the picture still does not move"))
    }

    // MARK: Recovery

    @Test("a frozen display recovers once: Lock and wake are sent, the new capture is kept and the note says recovered")
    func recovers() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home")
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), home)]

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let outcome = try await harness.shot(home, try Self.picture())

        #expect(harness.restarts == 1)
        #expect(outcome.recovered && !outcome.unproven)
        #expect(outcome.shot.tree == home)
        #expect(Self.marks(outcome) == [[10, 30]])
        #expect(harness.err.contains("pressed Lock, then Home, and captured again once the screen was still; the picture now moves (recovered: display)."))
        #expect(!harness.err.contains("Run `offsider button lock"))
    }

    @Test("a display still frozen after recovery keeps the first capture and names doctor")
    func stillFrozen() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(), Self.tree("Home"))]

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let outcome = try await harness.shot(Self.tree("Home"), try Self.picture())
        #expect(!outcome.recovered && outcome.unproven)

        #expect(harness.restarts == 1)
        #expect(harness.err.contains("after Lock, then Home, the picture still does not move"))
        #expect(harness.err.contains("then `offsider doctor --device \(Self.simulator.rawValue)`."))
        #expect(!harness.err.contains("recovered: display"))
    }

    @Test("a second freeze within 10 minutes only warns, and one after them recovers again")
    func oncePerTenMinutes() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), Self.tree("Home"))]
        let still = try Self.picture(marked: [(10, 30)])

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        try await harness.shot(Self.tree("Home"), try Self.picture())
        #expect(harness.restarts == 1)

        harness.now += 9 * 60
        #expect(try await harness.shot(Self.tree("Settings"), still).recovered == false)
        #expect(harness.restarts == 1)
        #expect(harness.err.contains("Offsider recovers a display by itself at most once in 10 minutes. Run `offsider button lock --device \(Self.simulator.rawValue)`"))

        harness.now += 2 * 60
        harness.afterRecovery = [(try Self.picture(marked: [(20, 40)]), Self.tree("Profile"))]
        #expect(try await harness.shot(Self.tree("Profile"), still).recovered)
        #expect(harness.restarts == 2)
    }

    @Test("a recovery that fails is counted, names what stopped it, and is not tried again within 10 minutes")
    func failedRecoveryCounts() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), Self.tree("Home"))]
        harness.restartError = CLIError(errorDescription: "Device busy.", reason: .deviceBusy)

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let outcome = try await harness.shot(Self.tree("Home"), try Self.picture())
        #expect(!outcome.recovered && outcome.unproven)
        #expect(harness.err.contains("recovery stopped: Device busy."))

        harness.now += 60
        try await harness.shot(Self.tree("Settings"), try Self.picture())
        #expect(harness.restarts == 1)
    }

    @Test("a recovery cut short after Lock leaves a sign: the next screenshot waits for a still screen, says so once, and presses nothing")
    func cutShort() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home")
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), home)]
        harness.restartError = CancellationError()
        try await harness.shot(Self.tree("Log in"), try Self.picture())
        try await harness.shot(home, try Self.picture())

        harness.fresh = [(try Self.picture(marked: [(10, 50)]), home), (try Self.picture(marked: [(10, 40)]), home), (try Self.picture(marked: [(10, 30)]), home)]
        let next = try await harness.shot(home, try Self.picture(marked: [(10, 55)]))
        #expect(Self.marks(next) == [[10, 30]])
        #expect(!next.unproven && !next.recovered)
        #expect(harness.err.contains("so this one waited for a still screen"))

        let after = try await harness.shot(home, try Self.picture(marked: [(10, 55)]))
        #expect(Self.marks(after) == [[10, 55]] && harness.recaptures == 0)
        #expect(harness.restarts == 1)
    }

    @Test("a command ended between Lock and Home leaves enough on disk that every later picture of the same frozen screen is marked")
    func endedDuringRestart() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home"), still = try Self.picture()
        var saved = Data()
        harness.afterRecovery = [(still, home)]
        harness.onRestart = { [unowned harness] in saved = try Data(contentsOf: harness.recordURL) }
        try await harness.shot(Self.tree("Log in"), still)
        try await harness.shot(home, still)
        try saved.write(to: harness.recordURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: harness.recordURL.path)

        for _ in 0..<3 { #expect(try await harness.shot(home, still).unproven) }
        #expect(harness.restarts == 1)
    }

    @Test("after a recovery cut short, a picture that has not moved is unproven, and so is one of a screen that never holds still")
    func cutShortStillFrozenOrMoving() async throws {
        let home = Self.tree("Home")
        for moving in [false, true] {
            let harness = try Harness()
            defer { harness.remove() }
            harness.afterRecovery = [(try Self.picture(), home)]
            harness.restartError = CancellationError()
            try await harness.shot(Self.tree("Log in"), try Self.picture())
            try await harness.shot(home, try Self.picture())

            harness.fresh = moving ? try (0..<80).map { (try Self.picture(marked: [($0 % 8, 30)]), home) } : [(try Self.picture(), home)]
            let started = harness.now
            let next = try await harness.shot(home, try Self.picture())
            #expect(next.unproven)
            #expect(harness.err.contains(moving ? "cannot tell that the screen has been still since" : "at most once in 10 minutes"))
            #expect(harness.now.timeIntervalSince(started) >= (moving ? FrozenDisplay.settleLimit : FrozenDisplay.stillTime))
        }
    }

    @Test("after a recovery cut short, a capture that may press nothing is unproven without a wait, and the next screenshot still waits")
    func cutShortWithNoRestart() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home")
        let recovery = [(picture: try Self.picture(marked: [(10, 30)]), tree: home)]
        harness.afterRecovery = recovery
        harness.restartError = CancellationError()
        try await harness.shot(Self.tree("Log in"), try Self.picture())
        try await harness.shot(home, try Self.picture())

        harness.afterRecovery = []
        #expect(try await harness.shot(home, try Self.picture(marked: [(10, 55)])).unproven)
        #expect(harness.recaptures == 0)
        #expect(harness.err.contains("cannot tell that the screen has been still since"))

        harness.afterRecovery = recovery
        harness.fresh = recovery
        let next = try await harness.shot(home, try Self.picture(marked: [(10, 55)]))
        #expect(!next.unproven && Self.marks(next) == [[10, 30]])
    }

    @Test("an iPhone is never checked, so nothing is pressed on it, and no restart can be built for it")
    func neverOnAPhone() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = [(try Self.picture(marked: [(10, 30)]), Self.tree("Home"))]

        try await harness.shot(Self.tree("Log in"), try Self.picture(), device: Self.iPhone)
        let outcome = try await harness.shot(Self.tree("Home"), try Self.picture(), device: Self.iPhone)
        #expect(!outcome.recovered && !outcome.unproven && harness.recaptures == 0)

        #expect(harness.restarts == 0)
        #expect(harness.err.isEmpty)
        #expect(FrozenDisplay.restart(on: WakeCommandTests.SimulatorLockFake(platform: .ios, trees: []), device: Self.iPhone) == nil)
    }

    @Test("a batch --screenshot-on-fail capture on a frozen simulator display only warns, presses nothing and keeps its capture")
    func failureCaptureOnlyWarns() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let directory = harness.directory
        let environment = TreeCacheEnvironment(directory: { directory }, cacheOn: true, now: { Date(timeIntervalSince1970: 1_800_000_000) }, sleep: { _ in })
        let png = try Self.screenPicture()
        let before = FakeDeviceBackend(trees: [Self.tree("Log in")], screenshots: [png], screen: Self.screen)
        let after = WakeCommandTests.SimulatorLockFake(trees: [Self.tree("Home")], screenshots: [png], screen: Self.screen)
        #expect(FrozenDisplay.restart(on: after, device: Self.simulator) != nil)

        let path = try await TreeCacheEnvironment.$current.withValue(environment) {
            try await Console.$current.withValue(harness.console.console(out: .agent, err: .agent)) {
                try await Screenshot.$unnamedFolder.withValue({ directory }) {
                    let first = BatchContext(backend: before, device: Self.simulator, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                    _ = try await Screenshot.parse(["--device", Self.simulator.rawValue]).runInBatch(context: first, logger: OffsiderLogger())
                    let failing = BatchContext(backend: after, device: Self.simulator, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                    return await failing.failureScreenshot()
                }
            }
        }

        #expect(path?.hasPrefix(directory) == true)
        #expect(after.session.calls.isEmpty)
        #expect(harness.err.contains(". Run `offsider button lock --device \(Self.simulator.rawValue)`"))
        #expect(!harness.err.contains("recovered: display"))
    }

    @Test("on a simulator the restart takes the device's lock, presses Lock, then Home once the lock screen is up")
    func restartPressesLockThenHome() async throws {
        let backend = WakeCommandTests.SimulatorLockFake(platform: .ios, trees: [])
        backend.afterPresses = [WakeCommandTests.lockScreen, WakeCommandTests.unlocked]
        backend.session.onPerform = { [unowned backend] _ in backend.pressed(at: 0) }
        let claims = BiometricCommandTests.claims()
        defer { claims.releaseAll() }

        let restart = try #require(FrozenDisplay.restart(on: backend, device: Self.simulator, claims: claims))
        try await restart()

        #expect(backend.session.calls == [.perform(.shortButtonPress(.lock)), .perform(.shortButtonPress(.home))])
        #expect(claims.heldKeys == [DeviceLockKey(platform: .ios, id: Self.simulator.rawValue)])
    }
}
