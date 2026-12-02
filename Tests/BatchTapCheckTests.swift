import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Batch tap hold and change check")
@MainActor
struct BatchTapCheckTests {
    static let device = DeviceID(rawValue: "fake-device", platform: .ios)
    static let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9"]

    /// The playground's keypad with `entered` in its PIN field.
    static func keypad(_ entered: String) -> UITree {
        let field = FakeUI.node(.text, id: "pin", label: "PIN", value: entered.isEmpty ? nil : entered, frame: FakeUI.frame(20, 120, 362, 44))
        let buttons = keys.enumerated().map { index, key in
            FakeUI.node(.button, label: key, frame: FakeUI.frame(20 + Double(index % 3) * 124, 400 + Double(index / 3) * 80, 114, 70))
        }
        return FakeUI.tree([field] + buttons)
    }

    /// The screen before the keypad opened.
    static let entry = FakeUI.tree([FakeUI.node(.button, id: "enter-pin", label: "Enter PIN", frame: FakeUI.frame(20, 700, 362, 50))])

    static func tap(_ key: String) -> RecordingInputSession.Call {
        let index = Double(keys.firstIndex(of: key)!)
        return .perform(.tapAt(x: 20 + index.truncatingRemainder(dividingBy: 3) * 124 + 57, y: 400 + (index / 3).rounded(.down) * 80 + 35))
    }

    final class Captured {
        var out = ""
        var err = ""

        var lines: [String] { out.split(separator: "\n").map(String.init) }

        func records() throws -> [[String: Any]] {
            try lines.map { line in try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) }
        }
    }

    /// Runs `steps` on the fixture's clock and returns the batch's exit code, recording how many milliseconds in each input went out.
    @discardableResult
    static func run(
        _ steps: [String], on backend: FakeDeviceBackend, fixture: TreeCacheFixture, cachedRecord: TreeCacheRecord?,
        cache: AXCachePolicy = .perBatch, noSettle: Bool = false, captured: Captured = Captured(), sentAt: ((Int) -> Void)? = nil
    ) async throws -> Int32 {
        let started = fixture.now
        let advance = backend.session.onPerform
        backend.session.onPerform = { event in
            sentAt?(Int((fixture.now.timeIntervalSince(started) * 1000).rounded()))
            advance?(event)
        }
        let context = BatchContext(
            backend: backend, device: device, axCachePolicy: cache, typeSubmissionMode: .chunked, typeChunkSize: 200, noSettle: noSettle, cachedRecord: cachedRecord
        )
        let output = BatchOutput(json: true, write: { captured.out += $0 }, writeError: { captured.err += $0 })
        do {
            try await fixture.run {
                try await DispatchTracker.$current.withValue(DispatchTracker()) {
                    _ = try await Batch.runSteps(steps, context: context, session: backend.session, continueOnError: false, output: output, logger: OffsiderLogger())
                }
            }
            return 0
        } catch let exit as ExitCode {
            return exit.rawValue
        }
    }

    // MARK: Hold

    @Test("a keypad the batch's baseline lacked has its first key tapped once it held still 500 ms, and its later keys at once")
    func newKeypadHoldsFirstKey() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5"), Self.keypad("57")], advanceTreeOnInput: true)
        var sent: [Int] = []

        let code = try await Self.run(
            ["tap --label 5", "tap --label 7"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.entry),
            sentAt: { sent.append($0) }
        )

        #expect(code == 0)
        #expect(backend.session.calls == [Self.tap("5"), Self.tap("7")])
        #expect(sent == [500, 600], "key 5 after its hold, key 7 straight after key 5's change showed")
        #expect(fixture.sleeps == [.milliseconds(500), .milliseconds(100), .milliseconds(100)])
        #expect(backend.treeReads == 4, "the hold's read, the one after it, and one change read per key, which key 7 resolves on")
    }

    @Test("a keypad that moved after the hold is read until it rests, never tapped where it passed")
    func movingKeypadKeepsMovingLoop() async throws {
        let fixture = try TreeCacheFixture()
        let lower = FakeUI.tree(Self.keypad("").roots[0].children.map { node in
            var moved = node
            moved.frame = node.frame.map { FakeUI.frame($0.x, $0.y + 40, $0.width, $0.height) }
            return moved
        })
        let backend = FakeDeviceBackend(trees: [lower, Self.keypad(""), Self.keypad(""), Self.keypad("5")])

        try await Self.run(["tap --label 5"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.entry))

        #expect(backend.session.calls == [Self.tap("5")])
        #expect(Array(fixture.sleeps.prefix(2)) == [.milliseconds(500), .milliseconds(100)])
    }

    @Test("a key the cached record already shows is tapped at once")
    func listedKeyTapsAtOnce() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5")], advanceTreeOnInput: true)
        var sent: [Int] = []

        try await Self.run(["tap --label 5"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.keypad("")), sentAt: { sent.append($0) })

        #expect(sent == [0])
        #expect(fixture.sleeps == [.milliseconds(100)], "the change read's alone")
    }

    @Test("--no-settle on the batch or the step taps at once and reads nothing after", arguments: [true, false])
    func noSettleTapsAtOnce(onBatch: Bool) async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5")], advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run(
            [onBatch ? "tap --label 5" : "tap --label 5 --no-settle"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.entry),
            noSettle: onBatch, captured: captured
        )

        #expect(backend.session.calls == [Self.tap("5")])
        #expect(fixture.sleeps.isEmpty)
        #expect(backend.treeReads == 1)
        #expect(try captured.records().first?["changed"] == nil)
    }

    // MARK: Change check

    @Test("a first key that changed nothing, then a key on the same screen that did, fails the batch with exit 5 at that step, naming step 1")
    func droppedFirstKeyFails() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad(""), Self.keypad("7")], advanceTreeOnInput: true)
        let captured = Captured()

        let code = try await Self.run(
            ["tap --label 5", "tap --label 7", "tap --label 8"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.keypad("")), captured: captured
        )

        #expect(code == 5)
        #expect(backend.session.calls == [Self.tap("5"), Self.tap("7")], "nothing sent again, and the batch stopped")
        let records = try captured.records()
        #expect(records.count == 3)
        #expect(records[0]["ok"] as? Bool == true && records[0]["changed"] as? Bool == false)
        #expect(records[1]["ok"] as? Bool == false && records[1]["exitCode"] as? Int == 5 && records[1]["changed"] as? Bool == true)
        let error = try #require(records[1]["error"] as? [String: Any])
        #expect(error["reason"] as? String == "not_verified")
        #expect(error["dispatched"] as? String == "yes")
        #expect((error["message"] as? String)?.hasPrefix("Step 1 (tap --label 5) changed nothing, but step 2 on the same screen did") == true)
        #expect(records[2]["dispatched"] as? String == "yes" && records[2]["failed"] as? Int == 1)
        #expect(captured.err.contains("Step 2 failed: [tap]\nStep 1 (tap --label 5) changed nothing"))
        #expect(captured.err.contains("Input was sent; the batch resent nothing."))
    }

    @Test("a tap on a control unlike the next, as a checkbox drawn without state before a submit button, is never called missed")
    func unlikeLaterTapProvesNothing() async throws {
        let fixture = try TreeCacheFixture()
        let checkbox = FakeUI.node(.checkbox, id: "remember-me", label: "Remember me", frame: FakeUI.frame(20, 300, 24, 24))
        let submit = FakeUI.node(.button, id: "sign-in", label: "Sign in", frame: FakeUI.frame(20, 700, 362, 50))
        let form = FakeUI.tree([checkbox, submit])
        let next = FakeUI.tree([FakeUI.node(.header, id: "home", label: "Home", frame: FakeUI.frame(20, 100, 362, 30))])
        let backend = FakeDeviceBackend(trees: [form, form, next], advanceTreeOnInput: true)
        let captured = Captured()

        let code = try await Self.run(["tap --id remember-me", "tap --id sign-in"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(form), captured: captured)

        #expect(code == 0, "\(captured.out)")
        let records = try captured.records()
        #expect(records[0]["changed"] as? Bool == false && records[1]["changed"] as? Bool == true)
    }

    @Test("a tap that changed nothing with no later tap on its screen passes")
    func unchangedTapAlonePasses() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad("")])
        let captured = Captured()

        let code = try await Self.run(["tap --label 5"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.keypad("")), captured: captured)

        #expect(code == 0)
        #expect(try captured.records().first?["changed"] as? Bool == false)
        #expect(fixture.sleeps.reduce(.zero, +) == .milliseconds(500), "it reads for 500 ms after the tap and no longer")
    }

    @Test("a screen that moved on after an unchanged tap, as a key typing into a field does, says nothing of that tap")
    func movedOnScreenReleasesUnchangedTap() async throws {
        let field = { (text: String?) in FakeUI.node(.textField, id: "email", label: "Email", value: text, frame: FakeUI.frame(20, 100, 362, 44)) }
        let submit = FakeUI.node(.button, id: "submit", label: "Submit", frame: FakeUI.frame(20, 300, 362, 50))
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(
            trees: [FakeUI.tree([field(nil), submit]), FakeUI.tree([field(nil), submit]), FakeUI.tree([field("a"), submit]), Self.entry],
            advanceTreeOnInput: true
        )
        let captured = Captured()

        let code = try await Self.run(
            ["tap --id email", "key 4", "tap --id submit"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(FakeUI.tree([field(nil), submit])),
            captured: captured
        )

        #expect(code == 0)
        #expect(try captured.records().compactMap { $0["changed"] as? Bool } == [false, true])
    }

    @Test("a change that shows on the second read stops the reads there, and the next step reads that tree instead of its own")
    func secondReadHandsTreeOn() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5")], advanceTreeOnInput: true)
        backend.drawDelay = 0.15

        try await Self.run(
            ["tap --label 5", "assert --id pin --has-value 5"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.keypad(""))
        )

        #expect(fixture.sleeps == [.milliseconds(100), .milliseconds(100)])
        #expect(backend.treeReads == 3, "the tap's read and two change reads; the assert reads none")
    }

    @Test("a screenshot straight after a tap that changed the screen reads its own tree for the masks, as the change read may show it still moving")
    func screenshotReadsOwnMaskTree() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-tap-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(
            trees: [Self.keypad(""), Self.keypad("5")], screenshots: [try ScreenImage.encode(TestImages.make(width: 40, height: 40), as: .png)],
            screen: UIScreenInfo(width: 402, height: 874, scale: 1, rotation: .portrait), advanceTreeOnInput: true
        )

        try await Self.run(
            ["tap --label 5", "screenshot --output '\(directory.appendingPathComponent("shot.png").path)'"], on: backend, fixture: fixture,
            cachedRecord: fixture.settledRecord(Self.keypad(""))
        )

        #expect(backend.treeReads == 3, "the tap's read, its change read and the screenshot's own")
    }

    @Test("perStep still checks the change but reads fresh for the next step")
    func perStepReadsFresh() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5")], advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run(
            ["tap --label 5", "assert --id pin --has-value 5"], on: backend, fixture: fixture, cachedRecord: fixture.settledRecord(Self.keypad("")),
            cache: .perStep, captured: captured
        )

        #expect(backend.treeReads == 3)
        #expect(try captured.records().first?["changed"] as? Bool == true)
    }

    @Test("a selector tap's NDJSON line ends with changed; coordinate and held taps carry none")
    func changedField() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.keypad(""), Self.keypad("5")], advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run(
            ["tap --label 5", "tap -x 10 -y 10", "tap --label 9 --hold 100"], on: backend, fixture: fixture,
            cachedRecord: fixture.settledRecord(Self.keypad("")), captured: captured
        )

        let lines = captured.lines
        #expect(lines.count == 4)
        #expect(lines[0].hasPrefix(#"{"step":1,"kind":"tap","line":"tap --label 5","ok":true,"ms":"#) && lines[0].hasSuffix(#","changed":true}"#))
        #expect(!lines[1].contains("changed") && !lines[2].contains("changed"))
    }

    // MARK: Decisions

    @Test("a target the baseline did not show holds for the rest of 500 ms from the read that first showed it; one it showed on screen does not")
    func heldDecision() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = Self.keypad("").roots[0].children[5]
        let parked = FakeUI.tree([FakeUI.node(.button, label: "5", frame: FakeUI.frame(144, 1400, 114, 70))]).roots

        #expect(TransitionGuard.held(key, baseline: Self.entry.roots, shownAt: now - 0.2, now: now) == .hold(after: .milliseconds(300)))
        #expect(TransitionGuard.held(key, baseline: nil, shownAt: now, now: now) == .hold(after: .milliseconds(500)), "no baseline, or a cut one, shows nothing")
        #expect(TransitionGuard.held(key, baseline: parked, shownAt: now, now: now) == .hold(after: .milliseconds(500)), "listed off screen is not shown")
        #expect(TransitionGuard.held(key, baseline: Self.keypad("").roots, shownAt: now, now: now) == nil)
        #expect(TransitionGuard.held(key, baseline: Self.entry.roots, shownAt: now - 0.5, now: now) == nil)
    }

    @Test("the hold wins over a shorter recheck or acting at once, and a longer recheck wins over it")
    func longerDecision() {
        #expect(TransitionGuard.longer(.actNow(.noRecentInput), .hold(after: .milliseconds(300))) == .hold(after: .milliseconds(300)))
        #expect(TransitionGuard.longer(.recheck(after: .milliseconds(200)), .hold(after: .milliseconds(300))) == .hold(after: .milliseconds(300)))
        #expect(TransitionGuard.longer(.recheck(after: .milliseconds(300)), .hold(after: .milliseconds(300))) == .hold(after: .milliseconds(300)))
        #expect(TransitionGuard.longer(.recheck(after: .milliseconds(400)), .hold(after: .milliseconds(300))) == .recheck(after: .milliseconds(400)))
        #expect(TransitionGuard.longer(.actNow(.sameFrame), nil) == .actNow(.sameFrame))
    }
}
