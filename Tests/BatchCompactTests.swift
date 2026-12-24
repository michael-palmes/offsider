import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("batch --compact")
@MainActor
struct BatchCompactTests {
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

    /// Everything an agent would read, from the batch's own output and from the console the steps write to.
    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var written: (out: String, err: String) = ("", "")
        var out: String { lock.withLock { written.out } }
        var err: String { lock.withLock { written.err } }

        lazy var console = Console(out: .agent, err: .agent) { [unowned self] stream, text in
            lock.withLock { if stream == .out { written.out += text } else { written.err += text } }
        }

        func object() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        }
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-compact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func png(width: Int = 40, height: Int = 40) throws -> Data {
        try ScreenImage.encode(TestImages.make(width: width, height: height), as: .png)
    }

    private static func run(
        _ steps: [String], on backend: FakeDeviceBackend, json: Bool = false, compact: Bool = true, continueOnError: Bool = false, captured: Captured
    ) async throws {
        let context = BatchContext(backend: backend, device: Self.device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
        let console = captured.console
        let output = BatchOutput.console(json: json, compact: compact, console: console)
        try await Console.$current.withValue(console) {
            try await DispatchTracker.$current.withValue(DispatchTracker()) {
                try await Batch.runSteps(steps, context: context, session: backend.session, continueOnError: continueOnError, output: output, logger: OffsiderLogger())
            }
        }
    }

    private static func sixSteps(shot: String) -> [String] {
        [
            "tap --id open",
            "wait --id sheet-title --timeout 1",
            "assert --id state --has-value Open",
            "key 40",
            "sleep 0.01",
            "screenshot --output '\(shot)'",
        ]
    }

    @Test("a batch that passes prints one line: the step count, that the tap changed the screen, and the capture")
    func passingBatchIsOneLine() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shot = directory.appendingPathComponent("shot.png").path
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [try Self.png()], screen: Self.screen, advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run(Self.sixSteps(shot: shot), on: backend, captured: captured)

        #expect(captured.out == "ok 6 steps, changed, saved \(shot)\n")
        #expect(captured.err.isEmpty)
        #expect(FileManager.default.fileExists(atPath: shot))
    }

    @Test("with --json, a batch that passes prints one small object and no step records")
    func passingBatchIsOneObject() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shot = directory.appendingPathComponent("shot.png").path
        let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [try Self.png()], screen: Self.screen, advanceTreeOnInput: true)
        let captured = Captured()

        try await Self.run(Self.sixSteps(shot: shot), on: backend, json: true, captured: captured)

        #expect(captured.out.split(separator: "\n").count == 1)
        let object = try captured.object()
        #expect(captured.out.hasPrefix(#"{"ok":true,"steps":6,"changed":true,"path":"#))
        #expect(object["path"] as? String == shot)
        #expect(object["step"] == nil && object["kind"] == nil)
        #expect(captured.err.isEmpty)
    }

    @Test("a selector tap that changed nothing is named, as text and as JSON")
    func unchangedTapIsNamed() async throws {
        let text = Captured()
        try await Self.run(["key 40", "tap --id open"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), captured: text)
        #expect(text.out == "ok 2 steps, nothing changed after step 2\n")

        let json = Captured()
        try await Self.run(["tap --id open"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), json: true, captured: json)
        #expect(json.out == #"{"ok":true,"steps":1,"changed":false,"unchanged":[1]}"# + "\n")
    }

    @Test("a batch with no checked tap and no capture says only ok and the count")
    func plainBatch() async throws {
        let captured = Captured()
        try await Self.run(["key 40", "key 41"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), captured: captured)
        #expect(captured.out == "ok 2 steps\n")
    }

    @Test("a failing step is the only thing reported: its number, reason, message, hint and that input went, with the step's exit code")
    func failingStepAlone() async throws {
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let captured = Captured()

        let error = await #expect(throws: ReportedFailure.self) {
            try await Self.run(["key 40", "tap --id Missing", "key 41"], on: backend, json: true, captured: captured)
        }

        #expect(error?.exitCode == .selectorNotFound)
        #expect(captured.out.split(separator: "\n").count == 1)
        let object = try captured.object()
        #expect(object["ok"] as? Bool == false)
        #expect(object["steps"] as? Int == 3 && object["step"] as? Int == 2 && object["exitCode"] as? Int == 2)
        #expect(object["dispatched"] as? String == "yes")
        let payload = try #require(object["error"] as? [String: Any])
        #expect(payload["reason"] as? String == "selector_not_found")
        #expect((payload["message"] as? String)?.hasPrefix("No accessibility element matched --id 'Missing'.") == true)
        #expect(payload["hint"] as? String == "offsider describe-ui --device <DEVICE_ID> --summary")
        #expect(object["untrusted"] as? [String] == ["error.message"])
        #expect(!captured.out.contains("key 40"))
        #expect(backend.session.calls == [.perform(.shortKeyPress(40))])
    }

    @Test("as text, the failure goes to the error line with its hint, and stdout stays empty")
    func failingStepAsText() async throws {
        let captured = Captured()

        let error = await #expect(throws: ReportedFailure.self) {
            try await Self.run(["key 40", "tap --id Missing"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), captured: captured)
        }

        #expect(captured.out.isEmpty)
        let message = error?.userFacingDescription ?? ""
        #expect(message.hasPrefix("step 2 of 2 failed (selector_not_found): No accessibility element matched --id 'Missing'."))
        #expect(message.hasSuffix("\nDispatched: yes (input may have reached the device; check before resending)"))
        #expect(ErrorReporter.payload(for: try #require(error)).hint == "offsider describe-ui --device <DEVICE_ID> --summary")
    }

    @Test("a check that was not met exits 5 with condition_not_met, and passing steps are not listed")
    func unmetCheck() async throws {
        let captured = Captured()

        let error = await #expect(throws: ReportedFailure.self) {
            try await Self.run(["assert --id state --has-value Open"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), json: true, captured: captured)
        }

        #expect(error?.exitCode == .unverified)
        let object = try captured.object()
        #expect(object["exitCode"] as? Int == 5 && object["dispatched"] as? String == "no")
        #expect((object["error"] as? [String: Any])?["reason"] as? String == "condition_not_met")
    }

    @Test("a wait's near miss, the app's own label, stays in the untrusted message, so no app text sits in an unmarked hint")
    func nearMissStaysUntrusted() async throws {
        let captured = Captured()

        await #expect(throws: ReportedFailure.self) {
            try await Self.run(["wait --label Opan --timeout 0"], on: FakeDeviceBackend(trees: [Self.closed], screen: Self.screen), json: true, captured: captured)
        }

        let object = try captured.object()
        let error = try #require(object["error"] as? [String: Any])
        let untrusted = try #require(object["untrusted"] as? [String])
        #expect((error["message"] as? String)?.contains("nearest: button \"Open\"") == true)
        #expect(untrusted.contains("error.message"))
        #expect(error["hint"] == nil || untrusted.contains("error.hint"))
    }

    @Test("a batch assert's --screenshot-on-fail saves one masked capture and names it in the error, once per batch")
    func failureScreenshot() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secure = UINode(role: .secureTextField, value: "hunter2", frame: FakeUI.frame(100, 200, 100, 40), native: .ios(IOSNativeAttributes()))
        let state = FakeUI.node(.text, id: "state", label: "State", value: "Closed", frame: FakeUI.frame(20, 400, 200, 30))
        let image = try Self.png(width: 1206, height: 2622)
        let backend = FakeDeviceBackend(
            trees: [FakeUI.tree([secure, state])], screenshots: [image, image], screen: UIScreenInfo(width: 402, height: 874, scale: 3, rotation: .portrait)
        )
        let captured = Captured()

        let error = await #expect(throws: ExitCode.self) {
            try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                let context = BatchContext(backend: backend, device: Self.device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
                try await Console.$current.withValue(captured.console) {
                    try await Batch.runSteps(
                        ["assert --id state --has-value Open --screenshot-on-fail", "assert --id state --has-value Gone --screenshot-on-fail"],
                        context: context, session: backend.session, continueOnError: true, output: .console(json: true, console: captured.console), logger: OffsiderLogger()
                    )
                }
            }
        }

        #expect(error?.rawValue == 5)
        #expect(captured.err.contains("Screenshot saved to \(directory.path)"))
        let lines = captured.out.split(separator: "\n").map { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let first = try #require(lines.first??["error"] as? [String: Any])
        let path = try #require(first["screenshot"] as? String)
        #expect(path.hasPrefix(directory.path))
        let shot = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(ScreenshotMaskTests.pixel(shot, 450, 660) == [0, 0, 0])
        #expect((lines.dropFirst().first??["error"] as? [String: Any])?["screenshot"] == nil)
    }

    /// A device whose tree read throws once, after `answered` reads; one that is `lost` answers none.
    private final class FailingReads: FakeDeviceBackend {
        var answered = 0
        var lost = false
        private var reads = 0

        override func accessibilityTree(for id: DeviceID, point: UIPoint?) async throws -> UITree {
            reads += 1
            guard reads != answered + 1, !lost else {
                throw CLIError(errorDescription: "The device did not answer.", reason: .deviceUnresponsive)
            }
            return try await super.accessibilityTree(for: id, point: point)
        }
    }

    @Test("a check that stops with an error saves its capture too, and only with --screenshot-on-fail", arguments: [
        "assert --id state --has-value Open", "wait --id sheet-title --timeout 0",
    ])
    func thrownCheckScreenshot(step: String) async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let errors = { (step: String) async throws -> [String: Any] in
            let backend = FailingReads(trees: [Self.closed], screenshots: [try Self.png()], screen: Self.screen)
            let captured = Captured()
            await #expect(throws: ReportedFailure.self) {
                try await Screenshot.$unnamedFolder.withValue({ directory.path }) { try await Self.run([step], on: backend, json: true, captured: captured) }
            }
            #expect(backend.session.calls.isEmpty)
            return try #require(try captured.object()["error"] as? [String: Any])
        }

        let with = try await errors(step + " --screenshot-on-fail")
        #expect(with["reason"] as? String == "device_unresponsive")
        let path = try #require(with["screenshot"] as? String)
        #expect(path.hasPrefix(directory.path) && FileManager.default.fileExists(atPath: path))
        #expect(try await errors(step)["screenshot"] == nil)
    }

    @Test("a check that stops after an earlier read masks its capture from a fresh one, so a password field that moved since stays painted")
    func thrownCheckMasksFreshTree() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let screens = [200.0, 600].map { top in
            FakeUI.tree([UINode(role: .secureTextField, value: "hunter2", frame: FakeUI.frame(100, top, 100, 40), native: .ios(IOSNativeAttributes()))])
        }
        let backend = FailingReads(
            trees: screens, screenshots: [try Self.png(width: 1206, height: 2622)], screen: UIScreenInfo(width: 402, height: 874, scale: 3, rotation: .portrait)
        )
        backend.answered = 1
        let captured = Captured()

        await #expect(throws: ReportedFailure.self) {
            try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                try await Self.run(["wait --id done --timeout 5 --screenshot-on-fail"], on: backend, json: true, captured: captured)
            }
        }

        let error = try #require(try captured.object()["error"] as? [String: Any])
        #expect(error["reason"] as? String == "device_unresponsive")
        let shot = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: try #require(error["screenshot"] as? String))))
        #expect(ScreenshotMaskTests.pixel(shot, 450, 1860) == [0, 0, 0], "the password field is readable where it is now")
    }

    @Test("a check that loses the device keeps its own error, and says no failure screenshot was saved")
    func lostDeviceSavesNothing() async throws {
        let backend = FailingReads(trees: [Self.closed], screenshots: [try Self.png()], screen: Self.screen)
        backend.lost = true
        let captured = Captured()

        await #expect(throws: ReportedFailure.self) {
            try await Self.run(["assert --id state --has-value Open --screenshot-on-fail"], on: backend, json: true, captured: captured)
        }

        let error = try #require(try captured.object()["error"] as? [String: Any])
        #expect(error["reason"] as? String == "device_unresponsive" && error["screenshot"] == nil)
        #expect(captured.err.contains("No failure screenshot was saved: The device did not answer."))
    }

    @Test("while a run records, a stopped check's capture goes into it with the run's masks and the step's own reason")
    func thrownCheckRecordsIntoRun() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: .defaults)
        let email = try RunTests.emailBackend()
        let backend = FailingReads(trees: email.trees, screenshots: email.screenshots, screen: email.screen)

        await #expect(throws: ReportedFailure.self) {
            try await fixture.command(fixture.recorder("batch")) {
                try await Self.run(["assert --id state --has-value Open --screenshot-on-fail"], on: backend, json: true, captured: Captured())
            }
        }

        let line = try #require(fixture.manifest().first)
        #expect(fixture.manifest().count == 1)
        #expect(line.command == "batch" && line.step == 1 && line.reason == "device_unresponsive" && line.masked == 1 && line.args == nil)
        #expect(line.line == "assert --id state --has-value <redacted> --screenshot-on-fail", "no read said the field is not a password's")
        let picture = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: fixture.folder() + "/" + (line.file ?? ""))))
        #expect(ScreenshotMaskTests.point(picture, 100, 120) == ScreenshotMaskTests.black, "the email is readable")
    }

    @Test("a check refused on a password field takes no capture and leaves its text in no record, and a later check still takes the batch's one", arguments: [
        "assert --id pin --has-value 'correct horse 9'", "assert --id pin --has-value='correct horse 9'", "wait --id pin --has-value 'correct horse 9' --timeout 0",
    ])
    func refusedCheckLeavesNoText(step: String) async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: .defaults)
        let pin = UINode(role: .secureTextField, id: "pin", value: "correct horse 9", frame: FakeUI.frame(20, 100, 200, 30), native: .ios(IOSNativeAttributes()))
        let state = FakeUI.node(.text, id: "state", label: "State", value: "Closed", frame: FakeUI.frame(20, 200, 200, 30))
        let backend = FakeDeviceBackend(trees: [FakeUI.tree([pin, state])], screenshots: [try Self.png(width: 402, height: 874)], screen: Self.screen)
        let captured = Captured()

        await #expect(throws: ReportedFailure.self) {
            try await fixture.command(fixture.recorder("batch")) {
                try await Self.run(
                    [step + " --screenshot-on-fail", "assert --id state --has-value Open --screenshot-on-fail"],
                    on: backend, json: true, compact: false, continueOnError: true, captured: captured
                )
            }
        }

        let records = try captured.out.split(separator: "\n").map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        let refused = try #require(records.first)
        let error = try #require(refused["error"] as? [String: Any])
        #expect(error["reason"] as? String == "secure_field_argument" && error["screenshot"] == nil)
        #expect((refused["line"] as? String)?.contains("--id pin --has-value") == true && (refused["line"] as? String)?.contains("<redacted>") == true)
        #expect(fixture.manifest().map(\.step) == [2])
        #expect(!(captured.out + captured.err).contains("horse"))
        let written = try #require(FileManager.default.enumerator(atPath: fixture.root)).compactMap { FileManager.default.contents(atPath: fixture.root + "/\($0)") }
        #expect(written.count > 2 && written.allSatisfy { $0.range(of: Data("horse".utf8)) == nil })
    }

    @Test("a stopped step's line hides every form of its --has-value text", arguments: [
        ("assert --id pin --has-value 'a b' --json", "assert --id pin --has-value <redacted> --json"),
        ("assert --has-value=a --id pin", "assert --has-value=<redacted> --id pin"),
        ("assert --has-value a b --id pin", "assert --has-value <redacted> --id pin"),
        ("assert --has-value -a --id pin", "assert --has-value <redacted> --id pin"),
        ("assert --id pin --has-value 'a b", "assert <unparsed>"),
        ("wait --id  pin --gone", "wait --id  pin --gone"),
    ])
    func stoppedLine(line: String, shown: String) {
        let tokens = try? ShellTokenizer.tokenize(line)
        #expect(BatchStepRedaction.redactedLine(line, tokens: tokens, stopped: true) == shown)
    }

    @Test("with --json --compact, the failure screenshot is in the one object")
    func compactFailureScreenshot() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [try Self.png()], screen: Self.screen)
        let captured = Captured()

        await #expect(throws: ReportedFailure.self) {
            try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                try await Self.run(["assert --id state --has-value Open --screenshot-on-fail"], on: backend, json: true, captured: captured)
            }
        }

        let payload = try #require(try captured.object()["error"] as? [String: Any])
        #expect((payload["screenshot"] as? String)?.hasPrefix(directory.path) == true)
        #expect(!captured.err.contains("Screenshot saved to"))
    }

    @Test("in a git checkout, compact output says in a few words that the capture lasts a day, not the long note, passing or failing")
    func destinationNoteLeftOut() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.png()

        let passing = Captured()
        try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
            let backend = FakeDeviceBackend(trees: [Self.closed, Self.opened], screenshots: [image], screen: Self.screen, advanceTreeOnInput: true)
            try await Self.run(["tap --id open", "screenshot"], on: backend, captured: passing)
        }
        #expect(passing.out.hasPrefix("ok 2 steps, changed, saved \(directory.path)/"))
        #expect(passing.out.hasSuffix(".png (kept 1 day)\n"))
        #expect(passing.err.isEmpty)

        let failing = Captured()
        await #expect(throws: ReportedFailure.self) {
            try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [image, image], screen: Self.screen)
                try await Self.run(["screenshot", "assert --id state --has-value Open --screenshot-on-fail"], on: backend, json: true, captured: failing)
            }
        }
        let object = try failing.object()
        let payload = try #require(object["error"] as? [String: Any])
        let screenshot = try #require(payload["screenshot"] as? String)
        let earlier = try #require(object["path"] as? String)
        #expect(screenshot.hasPrefix(directory.path) && earlier.hasPrefix(directory.path) && earlier != screenshot)
        #expect(object["kept"] as? String == "1 day")
        #expect(failing.err.isEmpty)
    }

    @Test("a batch that fails names the last capture it chose the file for, never one --output named")
    func failureNamesUnnamedCapture() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.png()
        let named = directory.appendingPathComponent("named.png").path
        let failure = { (steps: [String]) async throws -> String in
            let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [image, image], screen: Self.screen)
            let error = await #expect(throws: ReportedFailure.self) {
                try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                    try await Self.run(steps + ["tap --id Missing"], on: backend, captured: Captured())
                }
            }
            return try #require(error).userFacingDescription
        }

        let both = try await failure(["screenshot", "screenshot --output '\(named)'"])
        let saved = try #require(both.split(separator: "\n").first { $0.hasPrefix("Saved: ") })
        #expect(saved.hasPrefix("Saved: \(directory.path)/") && saved.hasSuffix(".png (kept 1 day)") && !saved.contains("named.png"))
        #expect(FileManager.default.fileExists(atPath: String(saved.dropFirst("Saved: ".count).dropLast(" (kept 1 day)".count))))
        #expect(try await !failure(["screenshot --output '\(named)'"]).contains("Saved: "))
    }

    @Test("compact output keeps every other note, such as a mask that painted nothing, passing or failing")
    func otherNotesKept() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.png()

        let passing = Captured()
        try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
            let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [image], screen: Self.screen)
            try await Self.run(["key 40", "screenshot --mask-id missing"], on: backend, captured: passing)
        }
        #expect(passing.out.hasPrefix("ok 2 steps, saved \(directory.path)/"))
        #expect(passing.err.contains("nothing was painted for it"))
        #expect(!passing.err.contains("No run is recording"))

        let failing = Captured()
        await #expect(throws: ReportedFailure.self) {
            try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
                let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [image, image], screen: Self.screen)
                try await Self.run(["screenshot --mask-id missing", "assert --id state --has-value Open --screenshot-on-fail"], on: backend, json: true, captured: failing)
            }
        }
        #expect(failing.err.contains("nothing was painted for it"))
        #expect(!failing.err.contains("No run is recording"))
    }

    @Test("without --compact, a capture in a git checkout still says where it went")
    func destinationNoteWithoutCompact() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let captured = Captured()

        try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
            let backend = FakeDeviceBackend(trees: [Self.closed], screenshots: [try Self.png()], screen: Self.screen)
            try await Self.run(["screenshot"], on: backend, compact: false, captured: captured)
        }

        #expect(captured.err.contains("No run is recording and this folder is a git checkout, so the capture went to \(directory.path)/"))
    }

    @Test("--compact with --continue-on-error is refused before anything runs")
    func refusesContinueOnError() throws {
        let error = #expect(throws: (any Error).self) {
            _ = try Batch.parse(["--step", "key 40", "--compact", "--continue-on-error", "--device", Self.device.rawValue])
        }
        #expect(OffsiderCommand.exitCode(for: try #require(error)) == .validationFailure)
        #expect(OffsiderCommand.message(for: try #require(error)) == Batch.compactContinueMessage)
    }

    @Test("--compact with a describe-ui step is refused while parsing, under batch's own usage line")
    func refusesDescribeStep() throws {
        let error = #expect(throws: (any Error).self) {
            _ = try OffsiderCommand.parseAsRoot(["batch", "--step", "tap -x 195 -y 122", "--step", "describe-ui --summary", "--compact", "--device", Self.device.rawValue])
        }
        #expect(OffsiderCommand.exitCode(for: try #require(error)) == .validationFailure)
        #expect(OffsiderCommand.message(for: try #require(error)) == Batch.compactDescribeMessage)
        #expect(OffsiderCommand.fullMessage(for: try #require(error)).contains("Usage: offsider batch"))
    }

    @Test("--compact with a describe-ui step from --file is refused before anything is sent")
    func refusesDescribeStepFromFile() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("steps.txt")
        try "tap -x 195 -y 122\ndescribe-ui --summary\n".write(to: file, atomically: true, encoding: .utf8)
        let backend = FakeDeviceBackend(trees: [Self.closed], screen: Self.screen)
        let batch = try Batch.parse(["--file", file.path, "--compact", "--device", Self.device.rawValue])

        let error = await #expect(throws: (any Error).self) {
            try await batch.run(on: DeviceRouter.Route(backend: backend, device: Self.device), logger: OffsiderLogger())
        }

        #expect((error as? ValidationError)?.message == Batch.compactDescribeMessage)
        #expect(backend.session.calls.isEmpty)
    }

    @Test("--compact takes the other read steps and --json")
    func acceptsOtherSteps() throws {
        let batch = try Batch.parse(["--step", "wait --id a", "--step", "assert --id b", "--step", "screenshot", "--compact", "--json", "--device", Self.device.rawValue])
        #expect(batch.compact && batch.json)
        #expect(throws: Never.self) { try Batch.refuseCompactReads(["wait --id a", "assert --id b", "screenshot", "type 'describe-ui'"]) }
    }
}

@Suite("batch --compact report")
struct BatchCompactReportTests {
    private static func record(_ step: Int, kind: String = "tap", changed: Bool? = nil, detail: BatchStepRecord.Detail = .none) -> BatchStepRecord {
        BatchStepRecord(step: step, kind: kind, line: kind, elapsed: 0, failure: nil, detail: detail, changed: changed)
    }

    @Test("changed is true only when every checked tap changed the screen, and absent when none was checked")
    func changedAcrossTaps() {
        #expect(BatchCompactReport(steps: 2, records: [Self.record(1, changed: true), Self.record(2, changed: true)]).line == "ok 2 steps, changed")
        #expect(BatchCompactReport(steps: 3, records: [Self.record(1, changed: false), Self.record(2), Self.record(3, changed: false)]).line
            == "ok 3 steps, nothing changed after steps 1, 3")
        #expect(BatchCompactReport(steps: 1, records: [Self.record(1, kind: "key")]).jsonLine == #"{"ok":true,"steps":1}"#)
    }

    @Test("the saved path is the last screenshot step's, with control characters escaped in the line")
    func lastCapture() {
        let report = { (path: String) in
            ScreenshotReport(path: path, width: 1, height: 1, pixelsPerPoint: nil, region: nil, orientation: nil, rotation: nil, upright: true, format: nil, maskedBy: nil)
        }
        let records = [Self.record(1, kind: "screenshot", detail: .screenshot(report("a.png"))), Self.record(2, kind: "screenshot", detail: .screenshot(report("b\u{1B}[2J.png")))]
        let compact = BatchCompactReport(steps: 2, records: records)
        #expect(compact.saved == .init(path: "b\u{1B}[2J.png", keptOneDay: false))
        #expect(!compact.line.contains("\u{1B}") && !compact.line.contains("kept"))
        #expect(!compact.jsonLine.contains("kept"))
    }

    @Test("a capture that lasts a day says so in the object too, and a failure's covers its screenshot alone")
    func keptOneDay() {
        var report = ScreenshotReport(path: "a.png", width: 1, height: 1, pixelsPerPoint: nil, region: nil, orientation: nil, upright: true, format: nil)
        report.unnamed = true
        report.keptOneDay = true
        #expect(BatchCompactReport(steps: 1, records: [Self.record(1, kind: "screenshot", detail: .screenshot(report))]).jsonLine
            == #"{"ok":true,"steps":1,"path":"a.png","kept":"1 day"}"#)
        var payload = ErrorPayload(reason: .conditionNotMet, message: "Timed out")
        payload.screenshot = "fail.png"
        let failure = BatchCompactReport.Failure(step: 1, steps: 2, error: payload, dispatched: .no, screenshotKeptOneDay: true)
        #expect(failure.jsonLine.contains(#""dispatched":"no","kept":"1 day","error":{"#))
        #expect(failure.message.hasSuffix("\nScreenshot: fail.png (kept 1 day)"))
    }

    @Test("a failure names an ask and a screenshot when it has them, and lists the app's text as untrusted")
    func failureFields() throws {
        var payload = ErrorPayload(reason: .personRequired, message: "Sign in on the phone", hint: "offsider doctor", ask: "Can you sign in on the playground?")
        payload.screenshot = "captures/fail.png"
        let failure = BatchCompactReport.Failure(step: 4, steps: 5, error: payload, dispatched: .no)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(failure.jsonLine.utf8)) as? [String: Any])
        let error = try #require(object["error"] as? [String: Any])
        #expect(error["ask"] as? String == "Can you sign in on the playground?" && error["screenshot"] as? String == "captures/fail.png")
        #expect(object["untrusted"] as? [String] == ["error.message", "error.ask"])
        #expect(failure.message == "step 4 of 5 failed (person_required): Sign in on the phone\nDispatched: no\nScreenshot: captures/fail.png")
    }
}
