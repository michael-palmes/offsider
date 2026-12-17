import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Batch read steps")
@MainActor
struct BatchReadStepTests {
    private static let device = DeviceID(rawValue: "fake-device", platform: .ios)
    private static let screen = UIScreenInfo(width: 402, height: 874, scale: 1, rotation: .portrait)

    private static let closed = FakeUI.tree([
        FakeUI.node(.button, id: "open", label: "Open", frame: FakeUI.frame(20, 100, 350, 44)),
        FakeUI.node(.text, id: "state", label: "State", value: "Closed", frame: FakeUI.frame(20, 200, 200, 30)),
    ])
    private static let opened = FakeUI.tree([
        FakeUI.node(.text, id: "sheet-title", label: "Sheet", frame: FakeUI.frame(20, 400, 350, 44)),
        FakeUI.node(.text, id: "state", label: "State", value: "Open", frame: FakeUI.frame(20, 200, 200, 30)),
    ])

    private final class Captured {
        var out = ""
        var err = ""

        /// stdout split into parsed NDJSON objects.
        func records() throws -> [[String: Any]] {
            try out.split(separator: "\n").map { line in
                try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
        }
    }

    private static func png() throws -> Data {
        try ScreenImage.encode(TestImages.make(width: 40, height: 40), as: .png)
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private static func run(
        _ steps: [String],
        on backend: FakeDeviceBackend,
        json: Bool = false,
        continueOnError: Bool = false,
        captured: Captured,
        waitTimeout: TimeInterval = 0,
        noSettle: Bool = false,
        cachedRecord: TreeCacheRecord? = nil
    ) async throws -> [BatchStepRecord] {
        let context = BatchContext(
            backend: backend,
            device: device,
            axCachePolicy: .perBatch,
            typeSubmissionMode: .chunked,
            typeChunkSize: 200,
            waitTimeout: waitTimeout,
            noSettle: noSettle,
            cachedRecord: cachedRecord
        )
        let output = BatchOutput(json: json, write: { captured.out += $0 }, writeError: { captured.err += $0 })
        // Its own tracker: whether a step sent input decides the draw gap, and parallel tests share the default one.
        return try await DispatchTracker.$current.withValue(DispatchTracker()) {
            try await Batch.runSteps(
                steps, context: context, session: backend.session, continueOnError: continueOnError, output: output, logger: OffsiderLogger()
            )
        }
    }

    /// Runs and returns the exit code the batch would end with: 0, 5 (`ExitCode`) or the first failed step's code (`ReportedFailure`).
    private static func exitCode(
        _ steps: [String],
        on backend: FakeDeviceBackend,
        json: Bool = false,
        continueOnError: Bool = false,
        captured: Captured,
        waitTimeout: TimeInterval = 0
    ) async throws -> Int32 {
        do {
            try await run(steps, on: backend, json: json, continueOnError: continueOnError, captured: captured, waitTimeout: waitTimeout)
            return 0
        } catch let exit as ExitCode {
            return exit.rawValue
        } catch let error as ReportedFailure {
            captured.err += error.userFacingDescription
            return error.exitCode.rawValue
        }
    }

    @Test("a batch wait step takes --any and reports the selector it met")
    func waitAnyStep() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let captured = Captured()

        try await Self.run(["wait --any --id never-there --id open --timeout 1"], on: backend, json: true, captured: captured)

        let records = try captured.records()
        #expect(records.first?["met"] as? Bool == true)
        #expect((records.first?["matched"] as? [String: Any])?["text"] as? String == "open")
    }

    @Test("wait and assert steps read the tree with the hung-device watchdog armed, and disarm it after")
    func readStepsArmWatchdog() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        // Far past any stall of a full parallel run, which has held the main actor for over 15 s.
        let watchdog = DeviceWatchdog(grace: 600, fire: { _ in Issue.record("the watchdog fired") })
        var armedOnRead: [Bool] = []
        backend.onTreeRead = { armedOnRead.append(watchdog.isArmed) }
        let context = BatchContext(
            backend: backend, device: Self.device, axCachePolicy: .perStep, typeSubmissionMode: .chunked, typeChunkSize: 200, watchdog: watchdog
        )
        let output = BatchOutput(json: true, write: { _ in }, writeError: { _ in })

        try await Batch.runSteps(
            ["wait --id open --timeout 1", "assert --id state --has-value Closed"],
            context: context, session: backend.session, continueOnError: false, output: output, logger: OffsiderLogger()
        )

        #expect(armedOnRead == [true, true, true], "the wait reads once more to see the element hold still")
        #expect(!watchdog.isArmed)
    }

    @Test("a wait step accepts a timeout above the old 300 s cap")
    func waitStepTakesLongTimeout() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let captured = Captured()

        let code = try await Self.exitCode(["wait --id open --timeout 600"], on: backend, captured: captured)

        #expect(code == 0)
    }

    @Test("one batch taps, waits, asserts, captures and reads the tree, with one NDJSON line per step and a summary")
    func wholeCaseAsNDJSON() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shot = directory.appendingPathComponent("shot.png").path
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [try Self.png()], screen: Self.screen, advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run([
            "tap --id open",
            "wait --id sheet-title --timeout 1",
            "assert --id state --has-value Open",
            "screenshot --output '\(shot)'",
            "describe-ui --summary",
        ], on: backend, json: true, captured: captured)

        let lines = captured.out.split(separator: "\n").map(String.init)
        let records = try captured.records()
        #expect(lines.count == 6)
        #expect(lines[0].hasPrefix(#"{"step":1,"kind":"tap","line":"tap --id open","ok":true,"ms":"#))
        #expect(records.map { $0["kind"] as? String } == ["tap", "wait", "assert", "screenshot", "describe-ui", "batch"])
        #expect(records.dropLast().allSatisfy { $0["ok"] as? Bool == true && $0["error"] == nil })
        #expect(records[1]["met"] as? Bool == true && records[1]["reason"] as? String == "on screen")
        #expect((records[1]["match"] as? [String: Any])?["id"] as? String == "sheet-title")
        #expect((records[2]["match"] as? [String: Any])?["value"] as? String == "Open")
        #expect(records[3]["path"] as? String == shot && records[3]["width"] as? Int == 40)
        #expect((records[4]["output"] as? String)?.contains("sheet-title") == true)
        #expect(lines[5].hasPrefix(#"{"step":null,"kind":"batch","ok":true,"ms":"#))
        #expect(lines[5].hasSuffix(#","steps":5,"failed":0,"dispatched":"yes"}"#))
        #expect(backend.session.calls == [.perform(.tapAt(x: 195, y: 122))])
    }

    @Test("without --json, read steps print their standalone output and input steps print nothing")
    func humanOutput() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shot = directory.appendingPathComponent("shot.png").path
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [try Self.png()], screen: Self.screen, advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run([
            "tap --id open",
            "assert --id state --has-value Open",
            "screenshot --output '\(shot)'",
            "describe-ui --summary",
        ], on: backend, captured: captured)

        let lines = captured.out.split(separator: "\n").map(String.init)
        #expect(lines.first == "✓ --id 'state' is on screen with value 'Open'")
        #expect(lines.dropFirst().first == shot)
        #expect(captured.out.contains("sheet-title"))
        #expect(!captured.out.contains(#""step""#))
        #expect(FileManager.default.fileExists(atPath: shot))
    }

    @Test("assert and describe-ui steps straight after a tap see what it drew, waiting 100 ms once")
    func readsAfterInputSeeItsScreen() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screen: Self.screen, advanceTreeOnInput: true)
        backend.drawDelay = 0.05
        let captured = Captured()

        let code = try await fixture.run {
            try await Self.exitCode(
                ["tap -x 195 -y 122", "assert --id state --has-value Open", "describe-ui --summary"], on: backend, json: true, captured: captured
            )
        }

        let records = try captured.records()
        #expect(code == 0, "\(captured.err)")
        #expect(records[1]["met"] as? Bool == true)
        #expect((records[2]["output"] as? String)?.contains("sheet-title") == true)
        #expect(fixture.sleeps == [.milliseconds(100)])
    }

    @Test("a screenshot step straight after a tap captures the frame the tap drew")
    func screenshotAfterInputShowsItsFrame() async throws {
        let fixture = try TreeCacheFixture()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shot = directory.appendingPathComponent("shot.png").path
        let before = try ScreenImage.encode(TestImages.make(width: 40, height: 40), as: .png)
        let after = try ScreenImage.encode(TestImages.make(width: 48, height: 48), as: .png)
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [before, after], screen: Self.screen, advanceTreeOnInput: true)
        backend.drawDelay = 0.05
        let captured = Captured()

        try await fixture.run {
            try await Self.run(["tap -x 195 -y 122", "screenshot --output '\(shot)'"], on: backend, json: true, captured: captured)
        }

        let records = try captured.records()
        #expect(records[1]["width"] as? Int == 48)
    }

    @Test("with --no-settle, a read step straight after input reads at once")
    func noSettleReadsAtOnce() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screen: Self.screen, advanceTreeOnInput: true)
        backend.drawDelay = 0.05
        let captured = Captured()

        try await fixture.run {
            try await Self.run(["tap -x 195 -y 122", "describe-ui --summary"], on: backend, captured: captured, noSettle: true)
        }

        #expect(fixture.sleeps.isEmpty)
    }

    @Test("read steps at the start of a batch give the command just before it the rest of 100 ms to draw, once")
    func readsAfterEarlierCommandWaitOutItsGap() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let captured = Captured()
        let record = fixture.settledRecord(Self.closed, age: 0.02, inputAge: 0.02)

        try await fixture.run {
            try await Self.run(["describe-ui --summary", "describe-ui --summary"], on: backend, captured: captured, cachedRecord: record)
        }

        let sleep = try #require(fixture.sleeps.first)
        #expect(fixture.sleeps.count == 1)
        #expect(abs(TransitionGuard.seconds(sleep) - 0.08) < 0.002)
    }

    @Test("a read step after an input step that failed before sending anything reads at once")
    func readAfterUnsentInputReadsAtOnce() async throws {
        let fixture = try TreeCacheFixture()
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let captured = Captured()

        let code = try await fixture.run {
            try await Self.exitCode(["tap --id missing", "describe-ui --summary"], on: backend, json: true, continueOnError: true, captured: captured)
        }

        let records = try captured.records()
        #expect(code != 0)
        #expect(records.first?["ok"] as? Bool == false)
        #expect(backend.session.calls.isEmpty)
        #expect(fixture.sleeps.isEmpty)
    }

    @Test("a describe-ui step names a prompt another process draws over an iOS app, as describe-ui does")
    func describeStepNamesSystemPrompt() async throws {
        let backend = SystemPromptCoverTests.prompting([SystemPromptCoverTests.signedIn(prompt: true)])
        let captured = Captured()

        try await Self.run(["describe-ui --summary"], on: backend, captured: captured)

        #expect(captured.out.contains("\n# window: Save Password? (system)\n"), "\(captured.out)")
    }

    @Test("a failed assert under --continue-on-error runs later steps and exits 5")
    func failedAssertExitsFive() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed])
        let captured = Captured()

        let code = try await Self.exitCode(
            ["assert --id state --has-value Open", "key 40"], on: backend, json: true, continueOnError: true, captured: captured
        )

        #expect(code == 5)
        let records = try captured.records()
        #expect(records[0]["ok"] as? Bool == false && records[0]["exitCode"] as? Int == 5)
        let error = records[0]["error"] as? [String: Any]
        #expect(error?["reason"] as? String == "condition_not_met")
        #expect(error?["message"] as? String == "Assertion failed: --id 'state' has value 'Closed', expected 'Open'.")
        #expect(records[0]["met"] as? Bool == false)
        #expect(records.last?["failed"] as? Int == 1)
        #expect(captured.err.contains("Batch completed with 1 failure(s):\nStep 1 failed: [assert] -> Assertion failed:"))
        #expect(backend.session.calls == [.perform(.shortKeyPress(40))])
    }

    @Test("a failed assert with a step that cannot run exits with that step's code (64 for an unknown step)")
    func runFailureOutranksConditionFailure() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed])
        let captured = Captured()

        let code = try await Self.exitCode(
            ["assert --id state --has-value Open", "unknown-command"], on: backend, json: true, continueOnError: true, captured: captured
        )

        #expect(code == 64)
        let records = try captured.records()
        #expect(records.map { $0["exitCode"] as? Int } == [5, 64, nil])
        #expect(captured.err.contains("Step 2 failed: [unknown-command] -> Unsupported batch step 'unknown-command'."))
    }

    @Test("without --continue-on-error a failed wait stops the batch with exit 5")
    func failedWaitStopsBatch() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed])
        let captured = Captured()

        let code = try await Self.exitCode(["wait --id sheet-title --timeout 0", "key 40"], on: backend, json: true, captured: captured)

        #expect(code == 5)
        #expect(backend.session.calls.isEmpty)
        let records = try captured.records()
        #expect(records.count == 2)
        #expect((records[0]["error"] as? [String: Any])?["message"] as? String == "Timed out after 0 s waiting for --id 'sheet-title' (last: not found).")
        #expect(records[1]["ok"] as? Bool == false && records[1]["steps"] as? Int == 2 && records[1]["failed"] as? Int == 1)
        #expect(records[1]["dispatched"] as? String == "no")
        #expect(captured.err == "Step 1 failed: [wait]\nTimed out after 0 s waiting for --id 'sheet-title' (last: not found).\nDispatched: no\n")
    }

    @Test("a wait met after polling shares its last tree with the next selector tap")
    func waitThenTapSharesTree() async throws {
        let backend = FakeDeviceBackend(trees: [FakeUI.tree([]), Self.closed])
        let captured = Captured()
        var readsAtTap: Int?
        backend.session.onPerform = { _ in readsAtTap = readsAtTap ?? backend.treeReads }

        try await Self.run(["wait --id open --timeout 10 --poll-interval 0.05", "tap --id open"], on: backend, captured: captured)

        #expect(readsAtTap == 3, "the wait reads once more to see the element hold still")
        #expect(backend.session.calls == [.perform(.tapAt(x: 195, y: 122))])
    }

    @Test("an assert and a describe-ui with no input between them read the tree once")
    func readStepsShareTree() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened])
        let captured = Captured()
        var readsAtTap: Int?
        backend.session.onPerform = { _ in readsAtTap = readsAtTap ?? backend.treeReads }

        try await Self.run(["assert --id open", "describe-ui --summary", "tap --id open"], on: backend, captured: captured)

        #expect(readsAtTap == 1)
        #expect(!captured.out.contains("sheet-title"))
    }

    @Test("a describe-ui step renders exactly as the standalone command does")
    func describeMatchesStandalone() async throws {
        var expected = Self.closed
        expected.screen = Self.screen

        for options in [["--summary"], ["--format", "ndjson", "--on-screen"]] {
            let captured = Captured()
            try await Self.run(["describe-ui " + options.joined(separator: " ")], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), captured: captured)
            let standalone = String(decoding: try DescribeUIOutputOptions.parse(options).render(expected), as: UTF8.self)
            #expect(captured.out == standalone)

            let jsonCaptured = Captured()
            try await Self.run(["describe-ui " + options.joined(separator: " ")], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), json: true, captured: jsonCaptured)
            #expect(try jsonCaptured.records()[0]["output"] as? String == standalone)
        }

        let captured = Captured()
        try await Self.run(["describe-ui --flat"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), json: true, captured: captured)
        let tree = try #require(try captured.records()[0]["tree"] as? NSDictionary)
        let standalone = try DescribeUIOutputOptions.parse(["--flat"]).render(expected)
        #expect(tree == (try JSONSerialization.jsonObject(with: standalone) as? NSDictionary))
    }

    @Test("a describe-ui --display step refuses a display that is not active, as the standalone command does")
    func describeRefusesInactiveDisplay() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        backend.displayList = DisplayReportTests.folded
        let captured = Captured()

        let code = try await Self.exitCode(["describe-ui --display inner"], on: backend, captured: captured)

        #expect(code == 1)
        #expect(captured.err.contains("describe-ui reads the active display only, and inner is not active (posture closed)."))
        #expect(backend.treeReads == 0)

        let active = Captured()
        try await Self.run(["describe-ui --display cover --summary"], on: backend, captured: active)
        #expect(backend.treeReads == 1)
    }

    @Test("an unchanged screenshot --compare fails the step with exit 5")
    func unchangedCompareExitsFive() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let baseline = directory.appendingPathComponent("baseline.png")
        try Self.png().write(to: baseline)
        let captured = Captured()

        let code = try await Self.exitCode(
            ["screenshot --compare '\(baseline.path)'"], on: FakeDeviceBackend(trees: [], screenshots: [try Self.png()]), json: true, captured: captured
        )

        #expect(code == 5)
        let record = try captured.records()[0]
        #expect(record["changed"] as? Bool == false && record["exitCode"] as? Int == 5)
        #expect(((record["error"] as? [String: Any])?["message"] as? String)?.hasPrefix("Unchanged: ") == true)
    }

    @Test("a screenshot --compare --expect unchanged step passes an unchanged screen and fails a changed one with exit 5")
    func expectUnchangedCompare() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let baseline = directory.appendingPathComponent("baseline.png")
        try Self.png().write(to: baseline)
        let step = "screenshot --compare '\(baseline.path)' --expect unchanged"

        let still = Captured()
        try await Self.run([step], on: FakeDeviceBackend(trees: [], screenshots: [try Self.png()]), json: true, captured: still)
        let passed = try still.records()[0]
        #expect(passed["changed"] as? Bool == false && passed["expected"] as? String == "unchanged" && passed["met"] as? Bool == true)

        let moved = Captured()
        let changedPNG = try ScreenImage.encode(TestImages.make(width: 40, height: 40, marked: [(5, 5)]), as: .png)
        let code = try await Self.exitCode([step], on: FakeDeviceBackend(trees: [], screenshots: [changedPNG]), json: true, captured: moved)
        #expect(code == 5)
        let failed = try moved.records()[0]
        #expect(failed["changed"] as? Bool == true && failed["met"] as? Bool == false)
        #expect(((failed["error"] as? [String: Any])?["message"] as? String)?.hasSuffix(", expected unchanged") == true)
    }

    @Test("a tap step's own --wait-timeout overrides the batch-level value")
    func stepWaitTimeoutOverrides() async throws {
        let trees = [FakeUI.tree([]), FakeUI.tree([]), Self.closed]

        let ignored = FakeDeviceBackend(trees: trees)
        let code = try await Self.exitCode(["tap --id open"], on: ignored, captured: Captured())
        #expect(code == 2)

        let honoured = FakeDeviceBackend(trees: trees)
        try await Self.run(["tap --id open --wait-timeout 30 --poll-interval 0.01"], on: honoured, captured: Captured())
        #expect(honoured.session.calls == [.perform(.tapAt(x: 195, y: 122))])

        let disabled = FakeDeviceBackend(trees: trees)
        let disabledCode = try await Self.exitCode(["tap --id open --wait-timeout 0"], on: disabled, captured: Captured(), waitTimeout: 2)
        #expect(disabledCode == 2)
        #expect(disabled.treeReads == 1)
    }

    @Test("a step the tokens alone rule out stops the batch before anything is sent", arguments: [
        ("swipe --start-x 1 --start-y 1 --end-x 2 --end-y 2 --screenshot-at 100", "Batch steps do not take --screenshot-at"),
        ("drag --start-x 1 --start-y 1 --end-x 2 --end-y 2 --screenshot-at=100", "Batch steps do not take --screenshot-at"),
        ("wait --id open --device other", "--device"),
        ("wait --id open --wait-lock 5", "--wait-lock"),
        ("nonsense", "Unsupported batch step"),
        ("rn logbox", "The only rn batch step"),
        ("tap --id open --dry-run", "tap --dry-run"),
    ])
    func preflightSendsNothing(step: String, message: String) async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let batch = try Batch.parse(["--step", "tap -x 195 -y 122", "--step", step, "--device", Self.device.rawValue])

        let error = await #expect(throws: (any Error).self) {
            try await batch.run(on: DeviceRouter.Route(backend: backend, device: Self.device), logger: OffsiderLogger())
        }

        #expect((error as? ValidationError)?.message.contains(message) == true, "\(String(describing: error))")
        #expect(backend.session.calls.isEmpty)
    }

    @Test("bad quoting stops the batch before anything is sent")
    func preflightRefusesBadQuoting() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let batch = try Batch.parse(["--step", "tap -x 195 -y 122", "--step", "type 'oops", "--device", Self.device.rawValue])

        await #expect(throws: (any Error).self) {
            try await batch.run(on: DeviceRouter.Route(backend: backend, device: Self.device), logger: OffsiderLogger())
        }
        #expect(backend.session.calls.isEmpty)
    }

    @Test("--continue-on-error reports an unknown step and runs the rest, as it always has")
    func continueOnErrorKeepsItsContract() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let batch = try Batch.parse(["--continue-on-error", "--step", "nonsense", "--step", "tap -x 195 -y 122", "--device", Self.device.rawValue])

        await #expect(throws: (any Error).self) {
            try await batch.run(on: DeviceRouter.Route(backend: backend, device: Self.device), logger: OffsiderLogger())
        }
        #expect(backend.session.calls == [.perform(.tapAt(x: 195, y: 122))])
    }

    @Test("--screenshot-at as the text a type step sends is not refused")
    func preflightLeavesTypedText() throws {
        #expect(throws: Never.self) { try BatchStepParser.preflight(["type", "--screenshot-at"]) }
    }

    @Test("a batch screenshot step on an iPhone says where its image came from")
    func screenshotStepReportsCapture() async throws {
        final class Streaming: FakeDeviceBackend, CaptureSourceReporting {
            func captureSource(for id: DeviceID) -> String? { "devicectl" }
        }
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let captured = Captured()

        try await Self.run(
            ["screenshot --output '\(directory.appendingPathComponent("step.png").path)'"],
            on: Streaming(trees: [Self.closed], screenshots: [try Self.png()], screen: Self.screen), json: true, captured: captured
        )

        #expect(try captured.records().first?["capture"] as? String == "devicectl")
    }

    @Test("--json on a step is refused with a pointer to batch --json")
    func stepJSONRejected() async throws {
        let captured = Captured()
        let code = try await Self.exitCode(["wait --id open --json"], on: FakeDeviceBackend(trees: [Self.closed]), captured: captured)

        #expect(code == 64)
        #expect(captured.err.contains("Batch steps do not take --json. Use batch --json for one JSON line per step."))
        #expect(throws: ValidationError.self) { try BatchStepParser.rejectUnsupportedFlags(["tap", "--id", "x", "--json"]) }
    }
}
