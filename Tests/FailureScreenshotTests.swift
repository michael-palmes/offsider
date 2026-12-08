import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("--screenshot-on-fail", .serialized)
@MainActor
struct FailureScreenshotTests {
    static let screen = UIScreenInfo(width: 402, height: 874, scale: 3, rotation: .portrait)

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
