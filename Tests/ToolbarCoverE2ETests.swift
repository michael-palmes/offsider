import Foundation
import Testing

@Suite("Toolbar group cover", .serialized, .enabled(if: isE2EEnabled))
struct ToolbarCoverE2ETests {
    @Test("a screen-sized Toolbar group holding only items along its edges covers none of the list between them")
    func toolbarGroupCoversNothingBetweenItsBars() async throws {
        try await TestHelpers.launchPlaygroundApp(to: "toolbar-cover-test")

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

    @Test("a tab under the Toolbar group takes a selector tap")
    func tabTakesSelectorTap() async throws {
        try await TestHelpers.launchPlaygroundApp(to: "toolbar-cover-test")

        try await TestHelpers.runOffsiderCommand("tap --label Settings --element-type RadioButton", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-settings-panel --timeout 5", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("tap --label Rows --element-type RadioButton", simulatorUDID: defaultSimulatorUDID)
        try await TestHelpers.runOffsiderCommand("wait --id toolbar-cover-row-1 --timeout 5", simulatorUDID: defaultSimulatorUDID)
    }
}
