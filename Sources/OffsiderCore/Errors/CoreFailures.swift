import Foundation

extension PlatformUnavailable: OffsiderFailure {
    public var reason: FailureReason { platform == .ios ? .xcodeMissing : .androidSdkMissing }
    public var failureMessage: String { message }
    public var hint: String? { platform == .ios ? XcodeSuggestion.current.select : nil }
}

extension WaitUnreadableError: OffsiderFailure {
    public var reason: FailureReason { .treeReadFailed }
    public var failureMessage: String { description }
}

extension WaitLeftNothingError: OffsiderFailure {
    public var reason: FailureReason { .usage }
    public var failureMessage: String { message }
}

extension WaitBlockedError: OffsiderFailure {
    public var reason: FailureReason { .logBoxInspectorOpen }
    public var failureMessage: String { message }
}

extension ImageFailure: OffsiderFailure {
    public var reason: FailureReason { .screenshotFailed }
    public var failureMessage: String { description }
}

extension MaskUnproven: OffsiderFailure {
    public var reason: FailureReason { .maskUnproven }
    public var failureMessage: String { description }
}

extension ProcessCaptureTimeoutError: OffsiderFailure {
    public var reason: FailureReason { .timedOut }
    public var failureMessage: String { description }
}

extension ExpoDevClientError: OffsiderFailure {
    public var reason: FailureReason { kind == .managedPolicy ? .managedPolicy : .expoDevClientFailed }
    public var failureMessage: String { description }
}

extension AppLifecycleError: OffsiderFailure {
    public var reason: FailureReason {
        switch kind {
        case .notInstalled: return .appNotInstalled
        case .noLauncher: return .notSupported
        case .linkNotHandled: return .linkNotHandled
        case .failed: return .commandFailed
        case .apkUnreadable: return .apkUnreadable
        case .packageMismatch: return .packageMismatch
        case .installFailed: return .installFailed
        case .bundleUnreadable: return .bundleUnreadable
        case .notProvisioned: return .notProvisioned
        case .notDebuggable: return .notDebuggable
        case .broadcastRefused: return .broadcastRefused
        case .receiverNotFound: return .receiverNotFound
        case .stillRunning: return .stateNotReached
        }
    }
    public var failureMessage: String { message }
    public var hint: String? { hintText }
}

extension DeviceSettingsError: OffsiderFailure {
    public var reason: FailureReason { .deviceControlFailed }
    public var failureMessage: String { description }
}

extension ScreenRegionError: OffsiderFailure {
    public var reason: FailureReason { .usage }
    public var failureMessage: String { description }
}

extension UIFieldError: OffsiderFailure {
    public var reason: FailureReason { .usage }
    public var failureMessage: String { description }
}

extension LogOptionError: OffsiderFailure {
    public var reason: FailureReason { .usage }
    public var failureMessage: String { message }
}
