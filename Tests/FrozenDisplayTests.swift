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
        /// What a recovery's capture shows; nil leaves recovery unsent, as on a backend that cannot press Lock.
        var afterRecovery: (picture: Data, tree: UITree)?
        var restartError: (any Error)?
        private(set) var restarts = 0
        let console = ConsoleCapture()

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("frozen-\(UUID().uuidString)").path
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }

        func remove() {
            try? FileManager.default.removeItem(atPath: directory)
        }

        var err: String { console.err }

        @discardableResult
        func shot(_ tree: UITree, _ png: Data, device: DeviceID = FrozenDisplayTests.simulator) async throws -> FrozenDisplay.Recovered? {
            let directory = directory
            let environment = TreeCacheEnvironment(directory: { directory }, cacheOn: cacheOn, now: { [unowned self] in now }, sleep: { _ in })
            let platform = device.platform
            let screen = screen
            let capture = try ScreenCapture.make(png: png, platform: platform, screen: screen)
            let restart: (@MainActor () async throws -> Void)? = afterRecovery == nil ? nil : { [unowned self] in
                restarts += 1
                if let restartError { throw restartError }
            }
            return await TreeCacheEnvironment.$current.withValue(environment) {
                await Console.$current.withValue(console.console(out: .agent, err: .agent)) {
                    await FrozenDisplay.screen(capture, tree: tree, device: device, restart: restart) { [unowned self] in
                        let after = try #require(afterRecovery)
                        return FrozenDisplay.Recovered(capture: try ScreenCapture.make(png: after.picture, platform: platform, screen: screen), tree: after.tree)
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

    @Test("the record holds digests and a time only, so no label reaches the disk, and a value change alone is no tree change")
    func digestsOnly() throws {
        let record = FrozenDisplayRecord(image: FrozenDisplayRecord.digest(pixels: Data([1])), tree: FrozenDisplayRecord.digest(tree: Self.tree("Secret label")), recoveredAt: Date(timeIntervalSince1970: 1_800_000_000))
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
        #expect(FrozenDisplayRecord(data: Data(#"{"v":2,"image":"a","tree":"b"}"#.utf8)) == nil)
    }

    // MARK: Recovery

    @Test("a frozen display recovers once: Lock and wake are sent, the new capture is kept and the note says recovered")
    func recovers() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        let home = Self.tree("Home")
        harness.afterRecovery = (try Self.picture(marked: [(10, 30)]), home)

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        let recovered = try #require(try await harness.shot(home, try Self.picture()))

        #expect(harness.restarts == 1)
        #expect(recovered.tree == home)
        #expect(harness.err.contains("pressed Lock, then Home, and captured again; the picture now moves (recovered: display)."))
        #expect(!harness.err.contains("Run `offsider button lock"))
    }

    @Test("a display still frozen after recovery keeps the first capture and names doctor")
    func stillFrozen() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = (try Self.picture(), Self.tree("Home"))

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        #expect(try await harness.shot(Self.tree("Home"), try Self.picture()) == nil)

        #expect(harness.restarts == 1)
        #expect(harness.err.contains("after Lock, then Home, the picture still does not move"))
        #expect(harness.err.contains("then `offsider doctor --device \(Self.simulator.rawValue)`."))
        #expect(!harness.err.contains("recovered: display"))
    }

    @Test("a second freeze within 10 minutes only warns, and one after them recovers again")
    func oncePerTenMinutes() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = (try Self.picture(marked: [(10, 30)]), Self.tree("Home"))
        let still = try Self.picture(marked: [(10, 30)])

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        try await harness.shot(Self.tree("Home"), try Self.picture())
        #expect(harness.restarts == 1)

        harness.now += 9 * 60
        #expect(try await harness.shot(Self.tree("Settings"), still) == nil)
        #expect(harness.restarts == 1)
        #expect(harness.err.contains("Offsider recovers a display by itself at most once in 10 minutes. Run `offsider button lock --device \(Self.simulator.rawValue)`"))

        harness.now += 2 * 60
        harness.afterRecovery = (try Self.picture(marked: [(20, 40)]), Self.tree("Profile"))
        #expect(try await harness.shot(Self.tree("Profile"), still) != nil)
        #expect(harness.restarts == 2)
    }

    @Test("a recovery that fails is counted, names what stopped it, and is not tried again within 10 minutes")
    func failedRecoveryCounts() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = (try Self.picture(marked: [(10, 30)]), Self.tree("Home"))
        harness.restartError = CLIError(errorDescription: "Device busy.", reason: .deviceBusy)

        try await harness.shot(Self.tree("Log in"), try Self.picture())
        #expect(try await harness.shot(Self.tree("Home"), try Self.picture()) == nil)
        #expect(harness.err.contains("recovery stopped: Device busy."))

        harness.now += 60
        try await harness.shot(Self.tree("Settings"), try Self.picture())
        #expect(harness.restarts == 1)
    }

    @Test("an iPhone is never checked, so nothing is pressed on it, and no restart can be built for it")
    func neverOnAPhone() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        harness.afterRecovery = (try Self.picture(marked: [(10, 30)]), Self.tree("Home"))

        try await harness.shot(Self.tree("Log in"), try Self.picture(), device: Self.iPhone)
        #expect(try await harness.shot(Self.tree("Home"), try Self.picture(), device: Self.iPhone) == nil)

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
        let unmet = BatchReadResult(WaitOutcome(met: false, elapsed: 1, reason: "not found"), success: "", failure: "State is not Open.")

        let result = try await TreeCacheEnvironment.$current.withValue(environment) {
            try await Console.$current.withValue(harness.console.console(out: .agent, err: .agent)) {
                try await Screenshot.$unnamedFolder.withValue({ directory }) {
                    let first = BatchContext(backend: before, device: Self.simulator, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                    _ = try await Screenshot.parse(["--device", Self.simulator.rawValue]).runInBatch(context: first, logger: OffsiderLogger())
                    let failing = BatchContext(backend: after, device: Self.simulator, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                    return await failing.withFailureScreenshot(unmet, when: true)
                }
            }
        }

        #expect(result.screenshot?.hasPrefix(directory) == true)
        #expect(after.session.calls.isEmpty)
        #expect(harness.err.contains("so the simulator's display may be frozen. Run `offsider button lock --device \(Self.simulator.rawValue)`"))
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
