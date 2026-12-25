import Foundation
import Testing

@Suite("Toolbar group cover", .serialized, .enabled(if: isE2EEnabled || isFoldableE2EEnabled))
struct ToolbarCoverE2ETests {
    @Test("a screen-sized Toolbar group holding only items along its edges covers none of the list between them", arguments: SimulatorPose.ofThisRun)
    func toolbarGroupCoversNothingBetweenItsBars(pose: SimulatorPose) async throws {
        try await pose.open("toolbar-cover-test")

        let summary = try await TestHelpers.runOffsiderCommand("describe-ui --summary", simulatorUDID: defaultSimulatorUDID)
        #expect(!summary.output.contains("# beneath:"), "\(summary.output)")
        #expect(summary.output.contains("toolbar-cover-row-1"), "\(summary.output)")

        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-row-3 --timeout 5", simulatorUDID: defaultSimulatorUDID)

        try await TestHelpers.runOffsiderCommand("tap --id toolbar-cover-add", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --label 'Last: Add' --timeout 5", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("tap --id toolbar-cover-compose", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --label 'Last: Compose' --timeout 5", simulatorUDID: defaultSimulatorUDID)

        try await TestHelpers.runOffsiderCommand("tap --id toolbar-cover-row-2", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-detail-title --timeout 5", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("tap --id toolbar-cover-detail-mark", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("tap --id BackButton --wait-timeout 5", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --label 'Last: Read 2' --timeout 5", simulatorUDID: defaultSimulatorUDID)

        try await TestHelpers.runOffsiderCommand("type --into-id toolbar-cover-note 'hello'", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-note --value hello --timeout 5", simulatorUDID: defaultSimulatorUDID)
    }

    @Test("a tab under the Toolbar group takes a selector tap", arguments: SimulatorPose.ofThisRun)
    func tabTakesSelectorTap(pose: SimulatorPose) async throws {
        try await pose.open("toolbar-cover-test")

        try await TestHelpers.runOffsiderCommand("tap --label Settings --element-type RadioButton", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-settings-panel --timeout 5", simulatorUDID: defaultSimulatorUDID)
        // Unfolded, the screen's own Compose button lies over the Rows tab.
        if pose == .unfolded {
            let covered = try await TestHelpers.runOffsiderCommandAllowFailure("tap --label Rows --element-type RadioButton --fail-if-covered", simulatorUDID: defaultSimulatorUDID)
            #expect(covered.exitCode == 1, "\(covered.output)")
            #expect(covered.output.contains("Compose"), "\(covered.output)")
            return
        }
        try await TestHelpers.runOffsiderCommand("tap --label Rows --element-type RadioButton", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-row-1 --timeout 5", simulatorUDID: defaultSimulatorUDID)
    }

    @Test("a real sheet or alert over the same screen still refuses a tap on the list, and a wait holds under the sheet", arguments: SimulatorPose.ofThisRun)
    func realCoversStillRefuse(pose: SimulatorPose) async throws {
        try await pose.open("toolbar-cover-test")

        for (cover, close) in [("sheet", "--id toolbar-cover-sheet-close"), ("alert", "--label Keep")] {
            try await TestHelpers.runOffsiderCommand("tap --id toolbar-cover-show-\(cover)", simulatorUDID: defaultSimulatorUDID)
            try await TestHelpers.runOffsiderCommand("wait \(close) --timeout 10", simulatorUDID: defaultSimulatorUDID)

            let tapped = try await TestHelpers.runOffsiderCommandSeparated("tap --id toolbar-cover-row-1 --json", simulatorUDID: defaultSimulatorUDID)
            #expect(tapped.exitCode != 0, "the \(cover) let a tap through: \(tapped.stdout) \(tapped.stderr)")
            // Beside an alert's card the list still shows, so there a wait may pass.
            if cover == "sheet" {
                let waited = try await TestHelpers.runOffsiderCommandSeparated("wait --id toolbar-cover-row-1 --timeout 1", simulatorUDID: defaultSimulatorUDID)
                #expect(waited.exitCode == 5, "the sheet let a wait pass: \(waited.stdout) \(waited.stderr)")
            }

            try await TestHelpers.runOffsiderCommand("tap \(close)", simulatorUDID: defaultSimulatorUDID)
            try await TestHelpers.runOffsiderCommand("wait \(close) --gone --timeout 10", simulatorUDID: defaultSimulatorUDID)
            try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-row-1 --timeout 10", simulatorUDID: defaultSimulatorUDID)
        }
    }
}
