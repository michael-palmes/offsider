import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("--screenshot-on-fail", .serialized)
@MainActor
struct FailureScreenshotTests {
    static let screen = UIScreenInfo(width: 402, height: 874, scale: 3, rotation: .portrait)

    nonisolated static let commands: [String] = {
        func leaves(_ commands: [any ParsableCommand.Type]) -> [any ParsableCommand.Type] {
            commands.flatMap { $0.configuration.subcommands.isEmpty ? [$0] : leaves($0.configuration.subcommands) }
        }
        return leaves(OffsiderCommand.configuration.subcommands)
            .filter { OffsiderCommand.helpMessage(for: $0, includeHidden: true, columns: 400).contains("--screenshot-on-fail") }
            .map { CommandPath.of($0) }
    }()

    static func fail(_ command: String, _ arguments: [String] = ["--screenshot-on-fail"], in fixture: RunFixture) async throws -> String? {
        let elsewhere = fixture.folder("elsewhere")
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        let route = DeviceRouter.Route(backend: try RunTests.emailBackend(), device: RunTests.device)
        FailureScreenshot.taken = false
        defer {
            FailureScreenshot.taken = false
            ErrorReporter.failureScreenshot = nil
        }
        var path: String?
        await #expect(throws: ExitCode.self) {
            try await fixture.command(EvidenceRecorder.bound(to: command, arguments: arguments, environment: fixture.environment())) {
                path = await Screenshot.$unnamedFolder.withValue({ elsewhere }) { await FailureScreenshot.take(on: route) }
                throw ExitCode(OffsiderExitCode.unverified.rawValue)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty, "a picture landed outside the run")
        return path
    }

    @Test("while a run records, the capture is the one `screenshot` saves there: numbered, listed and masked as the run masks", arguments: commands)
    func recordsAsScreenshotDoes(command: String) async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: .defaults)
        let screenshot = try Screenshot.parse(["--mask-secure", "--device", RunTests.device.rawValue])
        try await fixture.command(fixture.recorder("screenshot")) {
            let masks = try screenshot.masksWithRunDefaults(try screenshot.maskPlan(), device: RunTests.device)
            _ = try await screenshot.take(try screenshot.request(), on: DeviceRouter.Route(backend: try RunTests.emailBackend(), device: RunTests.device), masks: masks)
        }

        let path = try #require(try await Self.fail(command, in: fixture))

        let lines = fixture.manifest()
        #expect(lines.map(\.command) == ["screenshot", command])
        let (shot, failed) = (try #require(lines.first), try #require(lines.last))
        #expect(failed.n == 2 && failed.exit == 5 && failed.reason == "condition_not_met")
        #expect(failed.masked == 1 && failed.masked == shot.masked)
        #expect(path == fixture.folder() + "/" + (failed.file ?? ""))
        let picture = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(ScreenshotMaskTests.point(try ScreenImage.decode(picture), 100, 120) == ScreenshotMaskTests.black, "the email is readable")
        #expect(picture == (try Data(contentsOf: URL(fileURLWithPath: fixture.folder() + "/" + (shot.file ?? "")))))
    }

    @Test("a failed type's manifest line leaves out the text it typed; other commands keep their arguments")
    func typedTextStaysOut() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: .defaults)
        _ = try await Self.fail("type", ["plain words", "--verify", "--screenshot-on-fail"], in: fixture)
        _ = try await Self.fail("tap", ["--id", "save", "--verify", "--screenshot-on-fail"], in: fixture)

        let lines = fixture.manifest()
        #expect(lines.map(\.command) == ["type", "tap"])
        #expect(lines.first?.args == nil && lines.first?.jsonLine().contains("plain words") == false)
        #expect(lines.last?.args == ["--id", "save", "--verify", "--screenshot-on-fail"])
    }

    @Test("a run that cannot be read withholds the capture, never saving one without its masks")
    func unreadableRunWithholds() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: .defaults)
        chmod(RunFolder(path: fixture.folder()).file(RunFolder.stateName), 0o644)

        #expect(try await Self.fail("tap", in: fixture) == nil)
    }

    @Test("a command that captures nothing leaves the run alone, and makes no OFFSIDER_RUN folder", arguments: commands.filter { $0 != "batch" })
    func passingLeavesRunAlone(command: String) async throws {
        let fixture = try RunFixture()
        let named = fixture.folder("named")
        let recorder = EvidenceRecorder.bound(to: command, arguments: ["--screenshot-on-fail"], environment: fixture.environment(variables: ["OFFSIDER_RUN": named]))

        try await fixture.command(recorder) { _ = try AmbientMasks.treeMask() }

        #expect(!FileManager.default.fileExists(atPath: named))
    }

    @Test("a failed wait's JSON error names the capture; a met wait has no error and no capture")
    func waitReportCarriesPath() throws {
        let failed = WaitReport(WaitOutcome(met: false, elapsed: 1, reason: "not found"), screenshot: "/Users/me/shot.png").jsonLine()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(failed.utf8)) as? [String: Any])
        #expect((object["error"] as? [String: Any])?["screenshot"] as? String == "/Users/me/shot.png")
        let met = WaitReport(WaitOutcome(met: true, elapsed: 1, reason: "on screen")).jsonLine()
        #expect(!met.contains("screenshot"))
    }

    @Test("any other failure's error envelope names the capture the command took")
    func envelopeCarriesPath() {
        ErrorReporter.failureScreenshot = "/Users/me/shot.png"
        defer { ErrorReporter.failureScreenshot = nil }
        let payload = ErrorReporter.payload(for: CLIError(errorDescription: "No element matches.", reason: .selectorNotFound))
        #expect(payload.screenshot == "/Users/me/shot.png")
    }

    @Test("the capture is masked: a password field is painted black even with OFFSIDER_MASK_SECURE off, and it is taken once")
    func capturesMaskedOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secure = UINode(role: .secureTextField, value: "hunter2", frame: FakeUI.frame(100, 200, 100, 40), native: .ios(IOSNativeAttributes()))
        let image = try ScreenImage.encode(TestImages.make(width: 1206, height: 2622), as: .png)
        let backend = FakeDeviceBackend(trees: [FakeUI.tree([secure])], screenshots: [image, image], screen: Self.screen)
        let route = DeviceRouter.Route(backend: backend, device: DeviceID(rawValue: "fake-device", platform: .ios))
        FailureScreenshot.taken = false
        defer {
            FailureScreenshot.taken = false
            ErrorReporter.failureScreenshot = nil
        }
        let path = try await Screenshot.$unnamedFolder.withValue({ directory.path }) {
            try #require(await FailureScreenshot.take(on: route))
        }
        #expect(path.hasPrefix(directory.path))
        let shot = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(ScreenshotMaskTests.pixel(shot, 450, 660) == [0, 0, 0])
        #expect(ErrorReporter.failureScreenshot == path)
        #expect(await FailureScreenshot.take(on: route) == nil)
    }

    @Test("it needs a check that can fail", arguments: [
        ["tap", "--id", "save", "--screenshot-on-fail"], ["wait", "--seconds", "1", "--screenshot-on-fail"],
    ])
    func refusedWithoutCheck(arguments: [String]) {
        #expect(throws: (any Error).self) { _ = try OffsiderCommand.parseAsRoot(arguments + ["--device", "fake-device"]) }
    }

    @Test("tap --verify, wait and assert take it")
    func parses() throws {
        #expect((try Tap.parse(["--id", "save", "--verify", "--screenshot-on-fail", "--device", "fake-device"])).verification.screenshotOnFail)
        #expect((try Wait.parse(["--id", "save", "--screenshot-on-fail", "--device", "fake-device"])).screenshotOnFail)
        #expect((try Assert.parse(["--id", "save", "--screenshot-on-fail", "--device", "fake-device"])).screenshotOnFail)
    }
}
