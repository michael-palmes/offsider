import Foundation

/// Why a command failed; each reason fixes its exit code, so no site can pick one on its own.
public enum FailureReason: String, CaseIterable, Sendable {
    case commandFailed = "command_failed"
    case internalError = "internal_error"
    case inputFailed = "input_failed"
    case inputOutcomeUnknown = "input_outcome_unknown"
    case targetCovered = "target_covered"
    case targetUnderKeyboard = "target_under_keyboard"
    case targetDisabled = "target_disabled"
    case targetHasNoFrame = "target_has_no_frame"
    case targetMoved = "target_moved"
    case notASlider = "not_a_slider"
    case sliderUnreadable = "slider_unreadable"
    case sliderUnverified = "slider_unverified"
    case noFocusedField = "no_focused_field"
    case fieldNotEditable = "field_not_editable"
    case unsupportedText = "unsupported_text"
    case securePasteRefused = "secure_paste_refused"
    case maskUnproven = "mask_unproven"
    case treeReadFailed = "tree_read_failed"
    case noWindow = "no_window"
    case screenNotIdle = "screen_not_idle"
    case screenshotFailed = "screenshot_failed"
    case baselineUnreadable = "baseline_unreadable"
    case baselineMismatch = "baseline_mismatch"
    case displayUnreadable = "display_unreadable"
    case displayOff = "display_off"
    case screenOff = "screen_off"
    case notSupported = "not_supported"
    case postureFailed = "posture_failed"
    case stateNotReached = "state_not_reached"
    case orientationUnknown = "orientation_unknown"
    case deviceRestarted = "device_restarted"
    case deviceUnresponsive = "device_unresponsive"
    case deviceControlFailed = "device_control_failed"
    case appNotInstalled = "app_not_installed"
    case linkNotHandled = "link_not_handled"
    case apkUnreadable = "apk_unreadable"
    case packageMismatch = "package_mismatch"
    case installFailed = "install_failed"
    case bundleUnreadable = "bundle_unreadable"
    case notProvisioned = "not_provisioned"
    case notDebuggable = "not_debuggable"
    case broadcastRefused = "broadcast_refused"
    case receiverNotFound = "receiver_not_found"
    case logStreamFailed = "log_stream_failed"
    case videoFailed = "video_failed"
    case videoUnmasked = "video_unmasked"
    case helperFailed = "helper_failed"
    case helperTimedOut = "helper_timed_out"
    case adbCommandFailed = "adb_command_failed"
    case adbProtocolError = "adb_protocol_error"
    case emulatorGrpcUnavailable = "emulator_grpc_unavailable"
    case emulatorGrpcAuthFailed = "emulator_grpc_auth_failed"
    case emulatorGrpcFailed = "emulator_grpc_failed"
    case emulatorTimedOut = "emulator_timed_out"
    case emulatorLaunchFailed = "emulator_launch_failed"
    case bootTimedOut = "boot_timed_out"
    case bootFailed = "boot_failed"
    case shutdownFailed = "shutdown_failed"
    case shutdownTimedOut = "shutdown_timed_out"
    case hidBrokerFailed = "hid_broker_failed"
    case privateDirectoryUnsafe = "private_directory_unsafe"
    case diskFull = "disk_full"
    case timedOut = "timed_out"
    case initFailed = "init_failed"
    case deviceListFailed = "device_list_failed"
    case expoDevClientFailed = "expo_dev_client_failed"
    case runnerBuildFailed = "runner_build_failed"
    case profileExpired = "profile_expired"
    case runnerUnavailable = "runner_unavailable"
    case runActive = "run_active"
    case runUnavailable = "run_unavailable"
    case runEnded = "run_ended"
    case verifyTargetPresent = "verify_target_present"
    case focusNotConfirmed = "focus_not_confirmed"
    case focusMismatch = "focus_mismatch"
    case textNotAccepted = "text_not_accepted"
    case metroNotRunning = "metro_not_running"
    case metroPortNotAllowed = "metro_port_not_allowed"
    case rnLoadFailed = "rn_load_failed"
    case appCrashed = "app_crashed"
    case appStopped = "app_stopped"
    case appNotResponding = "app_not_responding"
    case logBoxInspectorOpen = "logbox_inspector_open"
    case appNotAllowed = "app_not_allowed"
    case guardedControl = "guarded_control"
    case personRequired = "person_required"
    case keychainLocked = "keychain_locked"
    case managedPolicy = "managed_policy"
    case turnstileRequired = "turnstile_required"
    case foregroundChanged = "foreground_changed"
    case secretWouldShow = "secret_would_show"
    case fieldNotEmpty = "field_not_empty"
    case installDamaged = "install_damaged"

    case selectorNotFound = "selector_not_found"
    case selectorFilteredByType = "selector_filtered_by_type"
    case targetOffScreen = "target_off_screen"
    case userNotFound = "user_not_found"

    case notVerified = "not_verified"
    case conditionNotMet = "condition_not_met"
    case maskUnprovable = "mask_unprovable"

    case widgetNotShown = "widget_not_shown"
    case alertNotShown = "alert_not_shown"
    case selectorAmbiguous = "selector_ambiguous"
    case selectorAmbiguousSwitch = "selector_ambiguous_switch"
    case userAmbiguous = "user_ambiguous"

    case deviceNotFound = "device_not_found"
    case deviceNotBooted = "device_not_booted"
    case deviceNotReady = "device_not_ready"
    case deviceUnauthorised = "device_unauthorised"
    case deviceLocked = "device_locked"
    case deviceAmbiguous = "device_ambiguous"
    case avdNotFound = "avd_not_found"
    case deviceNotWired = "device_not_wired"
    case deviceUntrusted = "device_untrusted"
    case developerModeOff = "developer_mode_off"
    case devicePreparing = "device_preparing"
    case uiAutomationOff = "ui_automation_off"
    case systemPromptInFront = "system_prompt_in_front"
    case certificateNotTrusted = "certificate_not_trusted"
    case deviceNotAllowed = "device_not_allowed"

    case deviceBusy = "device_busy"
    case deviceLeased = "device_leased"
    case uiautomationBusy = "uiautomation_busy"

    case xcodeMissing = "xcode_missing"
    case xcodeUnusable = "xcode_unusable"
    case androidSdkMissing = "android_sdk_missing"
    case adbServerUnavailable = "adb_server_unavailable"
    case adbServerMisconfigured = "adb_server_misconfigured"
    case emulatorMissing = "emulator_missing"
    case emulatorGrpcRequired = "emulator_grpc_required"
    case helperUnavailable = "helper_unavailable"
    case xcodeTooOld = "xcode_too_old"
    case teamMissing = "team_missing"
    case usbmuxUnavailable = "usbmux_unavailable"

    case usage
    case invalidDeviceID = "invalid_device_id"
    case invalidSetting = "invalid_setting"
    case unsupportedButton = "unsupported_button"
    case unsupportedKey = "unsupported_key"
    case unknownDisplay = "unknown_display"
    case legacyArgument = "legacy_argument"
    case secureFieldArgument = "secure_field_argument"
    case inputFileRefused = "input_file_refused"

    case deadlineExceeded = "deadline_exceeded"

    public var exitCode: OffsiderExitCode {
        switch self {
        case .selectorNotFound, .selectorFilteredByType, .targetOffScreen, .focusMismatch, .userNotFound, .widgetNotShown, .alertNotShown:
            return .selectorNotFound
        case .notVerified, .conditionNotMet, .focusNotConfirmed, .textNotAccepted:
            return .unverified
        case .selectorAmbiguous, .selectorAmbiguousSwitch, .userAmbiguous:
            return .ambiguousSelector
        case .deviceNotFound, .deviceNotBooted, .deviceNotReady, .deviceUnauthorised, .deviceLocked, .deviceAmbiguous, .avdNotFound,
             .deviceNotWired, .deviceUntrusted, .developerModeOff, .devicePreparing, .uiAutomationOff, .systemPromptInFront, .certificateNotTrusted, .deviceNotAllowed, .metroPortNotAllowed:
            return .deviceUnavailable
        case .deviceBusy, .uiautomationBusy, .deviceLeased:
            return .deviceBusy
        case .xcodeMissing, .xcodeUnusable, .androidSdkMissing, .adbServerUnavailable, .adbServerMisconfigured,
             .emulatorMissing, .emulatorGrpcRequired, .helperUnavailable, .xcodeTooOld, .teamMissing, .usbmuxUnavailable, .metroNotRunning:
            return .toolMissing
        case .usage, .invalidDeviceID, .invalidSetting, .unsupportedButton, .unsupportedKey, .unknownDisplay, .legacyArgument,
             .secureFieldArgument, .inputFileRefused, .maskUnprovable:
            return .usage
        case .deadlineExceeded:
            return .deadlineExceeded
        default:
            return .failure
        }
    }
}
