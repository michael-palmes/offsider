import Foundation
import Testing

/// The motion screen's target that comes up well after the tap that asked for it and slides across a lane.
@Suite("Slide in on a simulator", .serialized, .enabled(if: isE2EEnabled))
struct SlideInE2ETests {
    static func taps() async throws -> String? {
        UIStateParser.findElementContainingLabel(in: try await TestHelpers.getUIState(), containing: "Slide taps:")?.label
    }

    @Test("a wait for a target still sliding in passes only once it stops, so the next tap lands")
    func waitHoldsUntilStill() async throws {
        try await TestHelpers.launchPlaygroundApp(to: "motion-test")

        try await TestHelpers.runOffsiderCommand("tap --id motion-slide-in", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id motion-slide-target --timeout 10", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("tap --id motion-slide-target --no-settle", simulatorUDID: defaultSimulatorUDID)

        #expect(try await Self.taps() == "Slide taps: 1")
    }

    @Test("a tap that finds its target mid-slide, long after the last input, taps where it stops")
    func tapWaitsForStill() async throws {
        try await TestHelpers.launchPlaygroundApp(to: "motion-test")

        try await TestHelpers.runOffsiderCommand("tap --id motion-slide-in", simulatorUDID: defaultSimulatorUDID)
        try await Task.sleep(for: .milliseconds(1_300))
        try await TestHelpers.runOffsiderCommand("tap --id motion-slide-target", simulatorUDID: defaultSimulatorUDID)

        #expect(try await Self.taps() == "Slide taps: 1")
    }

    @Test("app launch --wait-for answers once the element is on screen, and exits 5 with the app launched when it never shows")
    func launchWaitsFor() async throws {
        try await TestHelpers.launchPlaygroundApp(to: "motion-test")
        let ready = try await TestHelpers.runOffsiderCommandSeparated(
            "app launch --app com.mpalmes.offsider.playground --wait-for motion-test-title --json", simulatorUDID: defaultSimulatorUDID
        )
        #expect(ready.exitCode == 0, "\(ready.stderr)")
        let report = try #require(try JSONSerialization.jsonObject(with: Data(ready.stdout.utf8)) as? [String: Any])
        let readiness = try #require(report["ready"] as? [String: Any])
        #expect(readiness["met"] as? Bool == true, "\(ready.stdout)")

        let missed = try await TestHelpers.runOffsiderCommandSeparated(
            "app launch --app com.mpalmes.offsider.playground --wait-for slide-never-there --timeout 1", simulatorUDID: defaultSimulatorUDID
        )
        #expect(missed.exitCode == 5, "\(missed.stderr)")
    }
}
