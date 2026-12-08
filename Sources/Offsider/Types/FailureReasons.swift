import Foundation
import OffsiderCore

extension TextToHIDEvents.TextConversionError: UserFacingError {}

extension HIDBrokerNotReadyError: OffsiderFailure {
    var reason: FailureReason { .hidBrokerFailed }
    var failureMessage: String { userFacingDescription }
    var hint: String? { "offsider doctor --device <DEVICE_ID>" }
}

extension VideoProcessingError: OffsiderFailure {
    var reason: FailureReason { .videoFailed }
    var failureMessage: String { userFacingDescription }
}

extension SimulatorDTUHID.Failure: OffsiderFailure {
    var reason: FailureReason { .inputFailed }
    var failureMessage: String { description }
    var hint: String? { "offsider doctor --device <DEVICE_ID>" }
}

extension ShellTokenizer.TokenizerError: OffsiderFailure {
    var reason: FailureReason { .usage }
    var failureMessage: String { userFacingDescription }
}

extension Tap: JSONReportingCommand { var wantsJSON: Bool { verification.json } }
extension Type: JSONReportingCommand { var wantsJSON: Bool { verification.json } }
extension Key: JSONReportingCommand { var wantsJSON: Bool { verification.json } }
extension Button: JSONReportingCommand { var wantsJSON: Bool { verification.json } }
extension Swipe: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Drag: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Touch: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Gesture: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension KeySequence: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension KeyCombo: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Slider: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Shake: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Keyboard: JSONReportingCommand { var wantsJSON: Bool { jsonOption.json } }
extension Screenshot: JSONReportingCommand { var wantsJSON: Bool { json } }
extension Wait: JSONReportingCommand { var wantsJSON: Bool { json } }
extension Assert: JSONReportingCommand { var wantsJSON: Bool { json } }
extension Logs: JSONReportingCommand { var wantsJSON: Bool { json } }
extension Doctor: JSONReportingCommand { var wantsJSON: Bool { json } }
extension ContentSizeCommand: JSONReportingCommand { var wantsJSON: Bool { json } }
extension PostureCommand: JSONReportingCommand { var wantsJSON: Bool { json } }
extension OrientationCommand: JSONReportingCommand { var wantsJSON: Bool { json } }
extension ListDevices: JSONReportingCommand { var wantsJSON: Bool { options.json } }
extension ListDevicesAlias: JSONReportingCommand { var wantsJSON: Bool { options.json } }
extension Batch: JSONReportingCommand { var wantsJSON: Bool { json } }
extension Displays: JSONReportingCommand { var wantsJSON: Bool { json } }
extension AppearanceCommand: JSONReportingCommand { var wantsJSON: Bool { json } }
/// JSON by default only for a pipe; on a terminal the default prints the plain error, and an explicit format keeps JSON.
extension DescribeUI: JSONReportingCommand {
    var wantsJSON: Bool {
        if find { return json }
        return !diff && output.writesJSON && (output.format != nil || output.compact || isatty(STDOUT_FILENO) == 0)
    }
}
extension RunStart: JSONReportingCommand { var wantsJSON: Bool { json } }
extension RunStop: JSONReportingCommand { var wantsJSON: Bool { json } }
extension RunStatus: JSONReportingCommand { var wantsJSON: Bool { json } }
