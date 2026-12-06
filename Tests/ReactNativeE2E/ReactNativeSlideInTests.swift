import Foundation
import Testing

/// A target that comes up well after the tap that asked for it and slides across a lane: selector waits and taps act where it stops.
@Suite("React Native slide in", .serialized, .enabled(if: RNPlatform.anyEnabled))
struct ReactNativeSlideInTests {
    static let app = "com.mpalmes.offsider.playground.rn"

    @Test("a wait for a target still sliding in passes only once it stops, so the next tap lands", arguments: RNPlatform.enabled)
    func waitHoldsUntilStill(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("slide-in")

        try await app.run("tap --id slide-in-start")
        try await app.run("wait --id slide-in-target --timeout 10")
        try await app.run("tap --id slide-in-target --no-settle")

        _ = try await app.waitForLabel(of: "slide-in-taps", timeout: 5) { $0 == "Slide taps: 1" }
    }

    @Test("a tap that finds its target mid-slide, long after the last input, taps where it stops", arguments: RNPlatform.enabled)
    func tapWaitsForStill(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("slide-in")

        try await app.run("tap --id slide-in-start")
        try await Task.sleep(for: .milliseconds(1_300))
        try await app.run("tap --id slide-in-target")

        _ = try await app.waitForLabel(of: "slide-in-taps", timeout: 5) { $0 == "Slide taps: 1" }
    }

    @Test("app open --wait-for answers once the screen's element is on screen, and exits 5 for one that never shows", arguments: RNPlatform.enabled)
    func openWaitsFor(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("tap-test")

        let ready = try await app.run("app open 'offsiderplaygroundrn://screen/slide-in' --app \(Self.app) --wait-for slide-in-start --json")
        let report = try #require(try JSONSerialization.jsonObject(with: Data(ready.stdout.utf8)) as? [String: Any])
        let readiness = try #require(report["ready"] as? [String: Any])
        #expect(readiness["met"] as? Bool == true, "\(ready.stdout)")
        #expect(readiness["id"] as? String == "slide-in-start")

        let missed = try await app.offsider("app open 'offsiderplaygroundrn://screen/slide-in' --app \(Self.app) --wait-for slide-in-never --timeout 1")
        #expect(missed.exitCode == 5, "\(missed.stderr)")
    }
}
