import Foundation
import OffsiderCore

/// Every Android failure a user can see; each message says what happened and what to do next.
public struct AndroidError: LocalizedError, CustomStringConvertible, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case sdkVariableWithoutAdb
        case nonLoopbackAdbServer
        case invalidAdbServerSetting
        case foreignAdbServer
        case adbServerNotRunning
        case adbServerStartFailed
        case adbServerNoAnswer
        case adbProtocol
        case adbCommandFailed
        case serialNotRunning
        case deviceOffline
        case deviceUnauthorised
        case stillBooting
        case deviceLocked
        case avdNotRunning
        case noDeviceNamed
        case avdRunningTwice
        case ambiguousDeviceName
        case unsupportedDevice
        case appNotInstalled
        case grpcRequired
        case uiautomatorBusy
        case uiautomatorIdle
        case uiautomatorNoWindow
        case uiautomatorFailed
        case helperUnavailable
        case helperBusy
        case helperCrashed
        case helperTimedOut
        case helperFailed
        case noWindow
        case noFocusedField
        case fieldNotEditable
        case securePasteRefused
        case appNotAllowed
        /// `app_not_allowed` only because of what is in front now; it clears when the app under test comes back.
        case otherAppInFront
        /// The named app's widget is not on the screen, or something beyond it would show in the crop.
        case widgetNotShown
        case textNotAccepted
        case unsupportedKey
        case unsupportedButton
        case unsupportedControlCharacter
        case displayProbeUnparseable
        case displaysUnreadable
        case unknownDisplay
        case displayOff
        case postureUnavailable
        case postureFailed
        case notSupported
        case inputFailed
        case invalidSetting
        case grpcNoCredentials
        case grpcKeyNotActivated
        case grpcUnauthenticated
        case grpcPermissionDenied
        case grpcUnavailable
        case grpcDeadlineExceeded
        case grpcFailed
        case screenshotFailed
        case videoOutputFailed
        case noAVDNamed
        case shutdownPhone
        case emulatorUnconfirmed
        case emulatorStillStarting
        case emulatorStopRefused
        case emulatorStopTimedOut
        case emulatorMissing
        case emulatorLaunchFailed
        case emulatorExited
        case bootTimeout
    }

    public let kind: Kind
    /// adb's own `FAIL`: the service did not run, unlike a timeout or a dropped link, which leave that open.
    public private(set) var refusedByAdb = false
    public let message: String
    /// The command to run next, when the message does not quote it.
    public let explicitHint: String?
    /// What to ask the user when only their hands can clear this and the reason alone does not say so.
    public let explicitAsk: String?

    public init(_ kind: Kind, _ message: String, hint: String? = nil, ask: String? = nil) {
        self.kind = kind
        self.message = message
        self.explicitHint = hint
        self.explicitAsk = ask
    }

    public var errorDescription: String? { message }
    public var description: String { message }

    static func sdkVariableWithoutAdb(variable: String, path: String) -> AndroidError {
        AndroidError(
            .sdkVariableWithoutAdb,
            "\(variable) is \(path), which has no platform-tools/adb. Install Android SDK Platform-Tools there, or unset \(variable)."
        )
    }

    static func nonLoopbackAdbServer(variable: String, value: String) -> AndroidError {
        AndroidError(
            .nonLoopbackAdbServer,
            "\(variable) is \(value), which is not on this Mac. Offsider only talks to an adb server on 127.0.0.1, ::1 or a Unix socket. Unset it or point it at a local server."
        )
    }

    static func invalidAdbServerSetting(variable: String, value: String) -> AndroidError {
        let expected = variable == "ADB_SERVER_SOCKET"
            ? "tcp:<port>, tcp:127.0.0.1:<port>, tcp:[::1]:<port> or localfilesystem:<path>"
            : "a port from 1 to 65535"
        return AndroidError(
            .invalidAdbServerSetting,
            "\(variable) is \(value), which Offsider cannot read. Use \(expected), or unset it."
        )
    }

    static func foreignAdbServer(endpoint: String, uid: uid_t) -> AndroidError {
        AndroidError(
            .foreignAdbServer,
            "The adb server socket \(endpoint) belongs to another user (uid \(uid)), so Offsider did not use it. Point ADB_SERVER_SOCKET at a server you started, or unset it."
        )
    }

    static func foreignAdbServerPort(endpoint: String) -> AndroidError {
        AndroidError(
            .foreignAdbServer,
            "Another user's process answers on \(endpoint), or your adb server did not accept within 2 s, so Offsider did not use it. Stop the other user's server, or set ANDROID_ADB_SERVER_PORT to a free port so Offsider starts its own there; if the Mac is busy, run the command again."
        )
    }

    static func adbServerNotRunning(endpoint: String) -> AndroidError {
        AndroidError(.adbServerNotRunning, "No adb server is running on \(endpoint). Run the command again and Offsider starts one.")
    }

    /// Stopping a stuck server is the one manual step; the next command starts a fresh one with mDNS off.
    static func restartHint(adb: String?) -> String { "\(adb ?? "adb") kill-server" }

    static func adbServerStartFailed(adb: String, status: Int32, detail: String) -> AndroidError {
        let reason = detail.isEmpty ? "" : " (\(detail))"
        return AndroidError(
            .adbServerStartFailed,
            "Could not start the adb server: \(adb) start-server exited \(status)\(reason).",
            hint: "offsider doctor"
        )
    }

    static func adbServerNoAnswer(endpoint: String, seconds: Int, adb: String? = nil) -> AndroidError {
        AndroidError(
            .adbServerNoAnswer,
            "The adb server on \(endpoint) did not answer within \(seconds) s. Stop it, then run the command again.",
            hint: restartHint(adb: adb)
        )
    }

    static func adbProtocol(_ detail: String, adb: String? = nil) -> AndroidError {
        AndroidError(
            .adbProtocol,
            "The adb server sent a reply Offsider could not read (\(detail)). Stop it, then run the command again.",
            hint: restartHint(adb: adb)
        )
    }

    static func adbCommandFailed(serial: String, command: String, detail: String, refused: Bool = false) -> AndroidError {
        let reason = detail.isEmpty ? "" : ": \(detail)"
        var error = AndroidError(.adbCommandFailed, "`\(command)` failed on \(serial)\(reason).")
        error.refusedByAdb = refused
        return error
    }

    /// A read an emulator never answered: it is more often frozen than slow, and only starting it again brings it back.
    func frozenEmulator(serial: String, avd: String) -> AndroidError {
        adding("\(avd) may be frozen; start it again: `offsider shutdown \(serial)`, then `offsider boot \(avd)`.", hint: "offsider shutdown \(serial)")
    }

    func adding(_ tail: String, hint: String? = nil) -> AndroidError {
        var error = AndroidError(kind, "\(message) \(tail)", hint: hint ?? explicitHint, ask: explicitAsk)
        error.refusedByAdb = refusedByAdb
        return error
    }

    /// This error, as adb's own refusal of the service.
    var asAdbRefusal: AndroidError {
        var error = self
        error.refusedByAdb = true
        return error
    }

    static func serialNotRunning(_ serial: String) -> AndroidError {
        AndroidError(
            .serialNotRunning,
            "No emulator with serial \(serial) is running. Run `offsider devices` to see running emulators."
        )
    }

    static func phoneNotConnected(_ serial: String) -> AndroidError {
        AndroidError(
            .serialNotRunning,
            "No device with serial \(serial) is connected. Check the cable, then run `offsider devices` to see connected devices."
        )
    }

    static func phoneOffline(_ serial: String) -> AndroidError {
        AndroidError(.deviceOffline, "Phone \(serial) is offline in adb. Reconnect the cable and unlock the phone, then retry.")
    }

    static func phoneUnauthorised(_ serial: String) -> AndroidError {
        AndroidError(
            .deviceUnauthorised,
            "Phone \(serial) is not authorised for adb. Unlock it and accept the \"Allow USB debugging?\" prompt, then retry."
        )
    }

    public static func networkDevice(_ serial: String) -> AndroidError {
        AndroidError(
            .unsupportedDevice,
            "Offsider drives Android phones over USB only, and \(serial) is a network adb connection. Connect the phone with a cable and use its USB serial from `offsider devices`; for an emulator, use its emulator-NNNN serial."
        )
    }

    static func bootPhone(_ serial: String) -> AndroidError {
        AndroidError(.unsupportedDevice, "boot starts emulators, and \(serial) is a connected phone. Run `offsider devices` to see AVD names.")
    }

    static func shutdownPhone(_ serial: String) -> AndroidError {
        AndroidError(.shutdownPhone, "shutdown stops simulators and emulators, and \(serial) is a connected phone. Nothing was sent to it.")
    }

    static func emulatorUnconfirmed(_ serial: String) -> AndroidError {
        AndroidError(.emulatorUnconfirmed, "Offsider could not confirm which emulator is on \(serial), so it stopped nothing. Close that emulator's window instead.")
    }

    static func emulatorNamesDiffer(_ serial: String, file: String, device: String) -> AndroidError {
        AndroidError(.emulatorUnconfirmed, "\(serial) reads as \(device), but its discovery file says \(file), so Offsider stopped nothing. Check with `offsider devices`, then name the AVD.")
    }

    static func emulatorStillStarting(_ name: String, pid: Int32) -> AndroidError {
        AndroidError(.emulatorStillStarting, "\(name) is still starting (pid \(pid)). Wait with `offsider boot \(name)`, then run this again.")
    }

    static func emulatorStopRefused(_ name: String, detail: String) -> AndroidError {
        AndroidError(.emulatorStopRefused, "\(name) did not take the stop (\(detail)). adb signs in with ~/.emulator_console_auth_token, so check that file is yours, then run this again.")
    }

    static func emulatorStopTimedOut(_ name: String, pid: Int32, seconds: Int64) -> AndroidError {
        AndroidError(.emulatorStopTimedOut, "\(name) was still running after \(seconds) s. Run this again with a longer --timeout, or stop it with `kill \(pid)`.")
    }

    static func ambiguousDeviceName(_ name: String, emulatorSerial: String) -> AndroidError {
        AndroidError(
            .ambiguousDeviceName,
            "\(name) names both a connected phone and a running AVD. Pass the emulator serial (\(emulatorSerial)) for the AVD; to drive the phone, rename the AVD or stop the emulator."
        )
    }

    static func appNotInstalled(_ package: String, serial: String) -> AndroidError {
        let install = "offsider app install <path-to-apk> --app \(package) --device \(serial)"
        return AndroidError(
            .appNotInstalled,
            "\(package) is not installed on \(serial). Install it with `\(install)`, or check the package name (the app's applicationId).",
            hint: install
        )
    }

    /// `feature` works only on emulators; the advice is the alternative, never `offsider boot`.
    static func emulatorOnly(_ feature: String, serial: String, model: String?, alternative: String) -> AndroidError {
        let name = model.map { " (\($0))" } ?? ""
        return AndroidError(.unsupportedDevice, "\(feature) on Android needs an emulator, and \(serial) is a physical device\(name). \(alternative)")
    }

    static func deviceOffline(_ serial: String, avd: String?) -> AndroidError {
        AndroidError(
            .deviceOffline,
            "Emulator \(serial) is offline in adb. Wait a few seconds and retry, or restart it with `offsider boot \(avd ?? "<AVD>")`."
        )
    }

    static func deviceUnauthorised(_ serial: String, avd: String?) -> AndroidError {
        AndroidError(
            .deviceUnauthorised,
            "Emulator \(serial) is not authorised for adb. Accept the prompt on the emulator, or restart it with `offsider boot \(avd ?? "<AVD>")`."
        )
    }

    static func stillBooting(_ serial: String, avd: String?) -> AndroidError {
        let name = avd.map { " (\($0))" } ?? ""
        return AndroidError(
            .stillBooting,
            "Emulator \(serial)\(name) is still booting. Wait for it, or run `offsider boot \(avd ?? "<AVD>")`, which waits until it is ready."
        )
    }

    static func avdNotRunning(_ name: String) -> AndroidError {
        AndroidError(.avdNotRunning, "Emulator \(name) is not running. Start it with `offsider boot \(name)`.")
    }

    static func noDeviceNamed(_ name: String) -> AndroidError {
        AndroidError(.noDeviceNamed, "No device named \(name). Run `offsider devices` to find device IDs.")
    }

    static func avdRunningTwice(_ name: String, serials: [String]) -> AndroidError {
        AndroidError(
            .avdRunningTwice,
            "\(name) is running more than once (\(serials.joined(separator: ", "))). Pass one serial with --device."
        )
    }

    static func invalidSetting(variable: String, value: String, expected: String) -> AndroidError {
        AndroidError(.invalidSetting, "\(variable) is \(value), which Offsider cannot read. Use \(expected), or unset it.")
    }

    static func grpcNoCredentials(port: Int, avd: String?, missing: String) -> AndroidError {
        AndroidError(
            .grpcNoCredentials,
            "The emulator's gRPC endpoint on port \(port) offers no credentials Offsider can use (its discovery file has no \(missing)). Restart it with `offsider boot \(avd ?? "<AVD>")`."
        )
    }

    static func grpcKeyNotActivated(activeListPath: String, avd: String?) -> AndroidError {
        AndroidError(
            .grpcKeyNotActivated,
            "The emulator did not accept Offsider's signing key within 3 s (`\(activeListPath)`). Restart it with `offsider boot \(avd ?? "<AVD>")`."
        )
    }

    static func grpcKeyNotWritten(directory: String, detail: String) -> AndroidError {
        AndroidError(
            .grpcKeyNotActivated,
            "Could not give the emulator Offsider's signing key in \(directory) (\(detail)). Check that the folder is writable, or restart the emulator."
        )
    }

    static func grpcUnauthenticated(endpoint: String, method: String, avd: String?) -> AndroidError {
        AndroidError(
            .grpcUnauthenticated,
            "The emulator's gRPC endpoint (\(endpoint)) rejected Offsider's credentials for `\(method)`. Restart the emulator with `offsider boot \(avd ?? "<AVD>")` so it issues fresh credentials."
        )
    }

    static func grpcPermissionDenied(allowlist: String, issuer: String, method: String, avd: String?) -> AndroidError {
        AndroidError(
            .grpcPermissionDenied,
            "The emulator's gRPC allowlist (`\(allowlist)`) does not let issuer \(issuer) call `\(method)`. Restart the emulator with `offsider boot \(avd ?? "<AVD>")` so it offers a token."
        )
    }

    static func grpcUnavailable(port: Int) -> AndroidError {
        AndroidError(
            .grpcUnavailable,
            "The emulator's gRPC endpoint on port \(port) did not answer on 127.0.0.1 or [::1]; it may be shutting down."
        )
    }

    static func grpcDeadlineExceeded(method: String, seconds: Int) -> AndroidError {
        AndroidError(
            .grpcDeadlineExceeded,
            "The emulator did not answer `\(method)` within \(seconds) s. It may be overloaded; retry, or check it with `offsider devices`."
        )
    }

    static func grpcFailed(endpoint: String, method: String, detail: String) -> AndroidError {
        AndroidError(.grpcFailed, "The emulator's gRPC endpoint (\(endpoint)) failed `\(method)`: \(detail).")
    }

    static func screenshotFailed(_ serial: String, detail: String) -> AndroidError {
        AndroidError(.screenshotFailed, "Could not read the screen of \(serial) (\(detail)). Retry, or check it with `offsider devices`.")
    }

    static func videoOutputFailed(detail: String) -> AndroidError {
        AndroidError(.videoOutputFailed, "Could not write video frames to standard output (\(detail)).")
    }

    static func grpcForced(serial: String, reason: String) -> AndroidError {
        AndroidError(
            .grpcRequired,
            "OFFSIDER_ANDROID_TRANSPORT is grpc, which needs the emulator's gRPC endpoint, and \(serial) \(reason). Unset it to fall back to adb."
        )
    }

    static func grpcRequiredForText(serial: String, avd: String?, reason: AdbReason) -> AndroidError {
        if reason == .physicalDevice {
            return emulatorOnly(
                "Typing non-ASCII text key by key",
                serial: serial,
                model: nil,
                alternative: "Use `offsider type --replace <full text> --device \(serial)`, which sets the field through the helper."
            )
        }
        return grpcRequired(feature: "Typing non-ASCII text", serial: serial, avd: avd, reason: reason, alternative: "type ASCII only")
    }

    /// `feature` needs gRPC and this command is on adb; the advice follows from why.
    static func grpcRequired(feature: String, serial: String, avd: String?, reason: AdbReason, alternative: String) -> AndroidError {
        let prefix = "\(feature) on Android needs the emulator's gRPC endpoint, and"
        if reason == .physicalDevice {
            let advice = alternative.prefix(1).uppercased() + alternative.dropFirst()
            return emulatorOnly(feature, serial: serial, model: nil, alternative: "\(advice).")
        }
        if reason == .forced {
            return AndroidError(.grpcRequired, "\(prefix) OFFSIDER_ANDROID_TRANSPORT is adb. Unset it, or \(alternative).")
        }
        return AndroidError(
            .grpcRequired,
            "\(prefix) \(serial) \(reason.clause). Restart it with `offsider boot \(avd ?? "<AVD>")`, or \(alternative)."
        )
    }

    static func uiautomatorBusy(_ serial: String) -> AndroidError {
        AndroidError(
            .uiautomatorBusy,
            "uiautomator returned no screen hierarchy on \(serial). Another UiAutomation client (Appium, Maestro, uiautomator, an instrumentation test or Layout Inspector) may be connected: stop it and retry. \(whyHint(serial))"
        )
    }

    /// A phone reads its whole log only when a person allowed any app, so it is sent to `doctor` instead.
    static func whyHint(_ serial: String) -> String {
        DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice
            ? "`offsider doctor --device \(serial)` checks the device."
            : "`offsider logs --all --last 1m --device \(serial)` shows why."
    }

    static func uiautomatorIdle(_ serial: String) -> AndroidError {
        AndroidError(
            .uiautomatorIdle,
            "The screen on \(serial) did not settle within uiautomator's idle wait (an animation may be running). Retry when the screen is still."
        )
    }

    static func uiautomatorNoWindow(_ serial: String) -> AndroidError {
        AndroidError(.uiautomatorNoWindow, "uiautomator found no window on \(serial). \(bringAppForward(serial))")
    }

    static func bringAppForward(_ serial: String) -> String {
        "Unlock the \(DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice ? "phone" : "emulator") and bring an app to the front."
    }

    static func uiautomatorFailed(_ serial: String, detail: String) -> AndroidError {
        AndroidError(.uiautomatorFailed, "uiautomator could not read the screen on \(serial) (\(detail)). Retry; \(whyHint(serial))")
    }

    static func helperUnavailableForced(_ serial: String, reason: HelperUnavailableReason) -> AndroidError {
        AndroidError(
            .helperUnavailable,
            "The UiAutomation helper is unavailable on \(serial) (\(reason)), and OFFSIDER_ANDROID_TREE is helper. Unset it to fall back to uiautomator."
        )
    }

    static func helperUnavailableForInput(_ serial: String, reason: HelperUnavailableReason) -> AndroidError {
        AndroidError(
            .helperUnavailable,
            "The UiAutomation helper is unavailable on \(serial) (\(reason)), and OFFSIDER_ANDROID_INPUT is helper. Unset it to send input with `input` instead."
        )
    }

    /// `input` drops a key combination before Android 12, and a drag or held touch before Android 10, with no error, so only the helper can send one.
    static func inputNeedsHelper(_ serial: String, for gap: AdbInputGap, apiLevel: Int, reason: HelperUnavailableReason?) -> AndroidError {
        let lead = switch gap {
        case .keyCombination:
            "\(serial) runs API \(apiLevel), where `input` has no key combinations (Android 12, API 31, added them), so Offsider sent nothing. Combinations go through the UiAutomation helper there,"
        case .motionEvent:
            "\(serial) runs API \(apiLevel), where `input` has no motionevent (Android 10, API 29, added it), so Offsider sent nothing. A drag, or a touch held across other steps, goes through the UiAutomation helper there,"
        }
        switch reason {
        case nil: return AndroidError(.helperUnavailable, "\(lead) and OFFSIDER_ANDROID_INPUT is input: unset it, then retry.")
        case .forcedOff?: return AndroidError(.helperUnavailable, "\(lead) and OFFSIDER_ANDROID_TREE is uiautomator: unset it, then retry.")
        case let reason?: return AndroidError(.helperUnavailable, "\(lead) which is unavailable on \(serial) (\(reason)).")
        }
    }

    /// A script `input` on this API level would ignore; the session sends such steps through the helper first, so this is a last check.
    static func inputLacks(_ gap: AdbInputGap, apiLevel: Int) -> AndroidError {
        let lacking = gap == .motionEvent ? "motionevent (Android 10, API 29, added it)" : "keycombination (Android 12, API 31, added it)"
        return AndroidError(
            .notSupported,
            "`input` on API \(apiLevel) has no \(lacking), so Offsider sent nothing. These steps need the UiAutomation helper there: unset OFFSIDER_ANDROID_INPUT and OFFSIDER_ANDROID_TREE, then retry."
        )
    }

    /// Before Android 10 only the helper holds a finger down, and it ends with the command.
    static func detachedTouchNeedsMotionEvent(_ serial: String, apiLevel: Int) -> AndroidError {
        AndroidError(
            .notSupported,
            "\(serial) runs API \(apiLevel), where `input` has no motionevent (Android 10, API 29, added it), so a touch cannot stay down between commands, and Offsider sent nothing. Use `touch --down --up` in one command (with --delay for a long press), or both touch steps in one `batch`."
        )
    }

    static func sliderNeedsHelper(_ serial: String, reason: HelperUnavailableReason) -> AndroidError {
        guard reason != .forcedOff else {
            return AndroidError(
                .helperUnavailable,
                "slider on Android reads slider values through the UiAutomation helper, and OFFSIDER_ANDROID_TREE is uiautomator. Unset it, then retry."
            )
        }
        return AndroidError(
            .helperUnavailable,
            "slider on Android reads slider values through the UiAutomation helper, which is unavailable on \(serial) (\(reason))."
        )
    }

    static func helperBusy(_ serial: String) -> AndroidError {
        AndroidError(
            .helperBusy,
            "Another UiAutomation client is connected to \(serial) (Appium, Maestro, uiautomator, an instrumentation test or Layout Inspector), so Offsider cannot read its screen. Stop that client, then retry."
        )
    }

    static func helperBusy(_ serial: String, stalePid pid: Int32) -> AndroidError {
        AndroidError(
            .helperBusy,
            "An earlier Offsider helper (pid \(pid)) still holds UiAutomation on \(serial). It exits within 10 s of losing its command: run this again then. If it stays, `offsider session stop --device \(serial)` stops Offsider's sessions on the device.",
            hint: "offsider session stop --device \(serial)"
        )
    }

    static func helperBusyWarm(_ serial: String) -> AndroidError {
        AndroidError(
            .helperBusy,
            "Offsider's warm UiAutomation helper on \(serial) is serving another command, so this one cannot read the screen another way. Retry when that command finishes, or stop the helper now.",
            hint: "offsider session stop --device \(serial)"
        )
    }

    static func helperCrashed(_ serial: String, detail: String) -> AndroidError {
        AndroidError(
            .helperCrashed,
            "The UiAutomation helper on \(serial) stopped unexpectedly (\(detail)). Retry; \(whyHint(serial))"
        )
    }

    /// The helper went, and the one fresh start a command gives it did not bring the request back.
    static func helperNotRecovered(_ serial: String, detail: String, restart: String? = nil) -> AndroidError {
        AndroidError(
            .helperCrashed,
            "The UiAutomation helper on \(serial) stopped (\(detail)), and one fresh start did not bring it back\(restart.map { " (\($0))" } ?? ""). Run `offsider session stop --device \(serial)`, then retry.",
            hint: "offsider session stop --device \(serial)"
        )
    }

    static func helperLostInput(_ serial: String, detail: String) -> AndroidError {
        AndroidError(
            .helperCrashed,
            "The UiAutomation helper on \(serial) stopped while sending input (\(detail)). \(checkBeforeRetrying(serial))"
        )
    }

    private static func checkBeforeRetrying(_ serial: String) -> String {
        "The input may have reached the device, so Offsider did not send it again; check the screen with `offsider describe-ui --device \(serial)` before retrying."
    }

    /// `replaced`: a fresh helper already runs in its place, too late for this request to go again; `mayHaveLanded`: it was input or text.
    static func helperTimedOut(_ serial: String, op: String, seconds: Int, replaced: Bool = false, mayHaveLanded: Bool = false) -> AndroidError {
        let advice = if mayHaveLanded {
            ". \(checkBeforeRetrying(serial))"
        } else if replaced {
            ", so Offsider ended it and started a fresh one. Retry."
        } else {
            ". The emulator may be overloaded; retry when it responds."
        }
        return AndroidError(.helperTimedOut, "The UiAutomation helper on \(serial) did not answer `\(op)` within \(seconds) s\(advice)")
    }

    /// The second helper of one command to stop answering: Offsider replaces one, never two.
    static func helperTimedOutAgain(_ serial: String, op: String, seconds: Int, mayHaveLanded: Bool = false) -> AndroidError {
        let advice = mayHaveLanded
            ? "Run `offsider session stop --device \(serial)` first. \(checkBeforeRetrying(serial))"
            : "The device may be overloaded: run `offsider session stop --device \(serial)`, then retry when it responds."
        return AndroidError(
            .helperTimedOut,
            "The UiAutomation helper on \(serial) did not answer `\(op)` within \(seconds) s, after Offsider had already replaced one that stopped answering in this command. \(advice)",
            hint: "offsider session stop --device \(serial)"
        )
    }

    static func helperFailed(_ serial: String, message: String) -> AndroidError {
        AndroidError(
            .helperFailed,
            "The UiAutomation helper could not read the screen of \(serial) (\(message)). Retry; if it fails again, run `offsider doctor --device \(serial)`."
                + (ErrorAudience.current == .person ? " OFFSIDER_ANDROID_TREE=uiautomator in your shell reads it another way." : "")
        )
    }

    static func noWindow(_ serial: String) -> AndroidError {
        AndroidError(.noWindow, "Offsider found no window on \(serial). \(bringAppForward(serial))")
    }

    static func noFocusedField(_ serial: String) -> AndroidError {
        AndroidError(
            .noFocusedField,
            "type --replace needs a focused text field on \(serial), and nothing has input focus. Tap the field first, for example `offsider tap --id <field> --device \(serial)`."
        )
    }

    static func securePasteRefused(_ serial: String) -> AndroidError {
        AndroidError(
            .securePasteRefused,
            "Typing this text into the focused password field on \(serial) would paste it through the emulator's clipboard, so Offsider refused. Use `offsider type --replace <full text> --device \(serial)`, which sets the field without the clipboard."
        )
    }

    static func securePasteUnconfirmed(_ serial: String) -> AndroidError {
        AndroidError(
            .securePasteRefused,
            "Offsider could not confirm the focused field on \(serial) is not a password field, so it did not paste the text through the emulator's clipboard. Retry, or use `offsider type --replace <full text> --device \(serial)`."
        )
    }

    static func secretPasteRefused(_ serial: String) -> AndroidError {
        AndroidError(
            .securePasteRefused,
            "A password never goes through the emulator's clipboard, and the focused field on \(serial) did not take it from the UiAutomation helper, so nothing was typed."
        )
    }

    /// A password or unlock code is typed only through the helper's socket, never as an `input text` argument.
    static func secretNeedsHelper(_ serial: String, reason: String) -> AndroidError {
        AndroidError(
            .helperUnavailable,
            "Offsider types a password or unlock code on \(serial) only through the UiAutomation helper, never as a shell command, and the helper is unavailable (\(reason)). Nothing was typed. Unset OFFSIDER_ANDROID_TREE and OFFSIDER_ANDROID_INPUT if either is set, close any other UiAutomation client, then retry."
        )
    }

    static func appNotAllowed(_ serial: String, refusal: String) -> AndroidError {
        AndroidError(
            .appNotAllowed,
            "\(refusal) on a physical phone, so Offsider did nothing on \(serial). Name your own app with --app instead."
        )
    }

    static func otherAppRefused(_ serial: String, refusal: String) -> AndroidError {
        AndroidError(
            .otherAppInFront,
            "\(refusal) on a physical phone, so Offsider did nothing on \(serial). Bring your own app to the front, then retry."
        )
    }

    /// `app` is the one this command drives, when it names one; the dialog's words stay unread, so `asked` comes from the app's own permissions: what it requests and lacks.
    static func permissionDialogInFront(_ serial: String, app: String?, asked: [PermissionService] = []) -> AndroidError {
        let lead = "A permission dialog is in front on \(serial), and Offsider never answers one on a physical phone, so it did nothing."
        guard let app else {
            return AndroidError(.otherAppInFront, "\(lead) Name the app it is for with --app and retry, and the refusal names what that app lacks.")
        }
        let show = "offsider permission show --app \(app) --device \(serial)"
        let grants = asked.prefix(3).map { "offsider permission grant \($0.rawValue) --app \(app) --device \(serial)" }
        switch grants.count {
        case 0:
            return AndroidError(.otherAppInFront, "\(lead) Run `\(show)` to see what \(app) lacks, grant it with `offsider permission grant`, then open the app again.", hint: show)
        case 1:
            return AndroidError(.otherAppInFront, "\(lead) \(app) lacks \(asked[0].rawValue): run `\(grants[0])`, then open the app again.", hint: grants[0])
        default:
            let listed = grants.map { "`\($0)`" }.joined(separator: " or ")
            return AndroidError(.otherAppInFront, "\(lead) \(app) lacks \(asked.prefix(3).map(\.rawValue).joined(separator: ", ")): run \(listed), whichever the dialog asks for, then open the app again.", hint: show)
        }
    }

    /// The app a command names is outside this phone's allowance, whatever is in front.
    static func appNotPermitted(_ serial: String, package: String, byManagedPolicy: Bool, pinned: [String] = [], audience: ErrorAudience = .current) -> AndroidError {
        let pin = DeviceAddPlan.pinCommand(key: serial, keeping: pinned, adding: package)
        if byManagedPolicy {
            return AndroidError(
                .appNotAllowed,
                "\(ManagedRefusalText.sentence(ManagedRefusalText.appNotListed(package))) It is the app this command drives, so Offsider did nothing on \(serial). Name an app your organisation lists."
            )
        }
        return AndroidError(
            .appNotAllowed,
            "\(package), the app this command drives, is not among the apps allowed on \(serial), so Offsider did nothing. "
                + (audience == .person
                    ? "Name an allowed app, or pin this one."
                    : "Name an allowed app, or ask the user to run `\(pin)` in their own terminal; it pins \(package), with Touch ID or the password."),
            hint: pin
        )
    }

    static func otherAppNotPermitted(_ serial: String, package: String, byManagedPolicy: Bool, pinned: [String] = [], audience: ErrorAudience = .current) -> AndroidError {
        let pin = DeviceAddPlan.pinCommand(key: serial, keeping: pinned, adding: package)
        if byManagedPolicy {
            return AndroidError(
                .otherAppInFront,
                "\(package) is in front on \(serial), and \(ManagedRefusalText.appNotListed(package)), so Offsider did nothing. Bring an app your organisation lists to the front, then retry."
            )
        }
        return AndroidError(
            .otherAppInFront,
            "\(package) is in front on \(serial), and it is not among the apps allowed on this phone, so Offsider did nothing. "
                + (audience == .person
                    ? "Bring an allowed app to the front, or pin this one."
                    : "Bring an allowed app to the front, or ask the user to run `\(pin)` in their own terminal; it pins \(package), with Touch ID or the password."),
            hint: pin
        )
    }

    /// A system window over the app takes input that Offsider never sends it; a person closes it.
    static func systemWindowCovers(_ serial: String, title: String?) -> AndroidError {
        let name = title.flatMap(AndroidWindowFocus.shown).map { "(\(TerminalText.quoted($0))) " } ?? ""
        return AndroidError(
            .otherAppInFront,
            "A system window \(name)covers the app on \(serial), so Offsider did nothing. Only `describe-ui` and `screenshot` read over it, and nothing taps it. Can you close it on \(serial)?"
        )
    }

    /// System UI's notification shade or quick settings is open over the app: `wake` closes it on an emulator or a test device, a person on any other phone.
    static func shadeOpen(_ serial: String, wakeCloses: Bool) -> AndroidError {
        let lead = "The notification shade or quick settings is open on \(serial), over the app, so Offsider did nothing."
        guard wakeCloses else {
            return AndroidError(
                .otherAppInFront,
                "\(lead) Offsider never closes it on a phone in personal use.",
                ask: "Can you close the notification shade on \(PersonAsk.devicePlaceholder)?"
            )
        }
        let wake = "offsider wake --device \(serial)"
        return AndroidError(.otherAppInFront, "\(lead) Run `\(wake)`, which closes it, then retry.", hint: wake)
    }

    static func shadeStayedOpen(_ serial: String) -> AndroidError {
        AndroidError(
            .inputFailed,
            "The notification shade on \(serial) stayed open after `cmd statusbar collapse`. Check the device with `offsider screenshot --device \(serial)`, then retry.",
            hint: "offsider screenshot --device \(serial)"
        )
    }

    static func widgetNotShown(_ message: String, hint: String? = nil) -> AndroidError {
        AndroidError(.widgetNotShown, message, hint: hint)
    }

    static func foregroundUnknown(_ serial: String) -> AndroidError {
        AndroidError(
            .otherAppInFront,
            "Offsider could not tell which app is in front on \(serial), and on a physical phone it acts only once it knows, so it did nothing. Unlock the phone and bring your app to the front, then retry."
        )
    }

    static func textNotAccepted(_ serial: String, field: AndroidFieldInfo?, pasted: Bool) -> AndroidError {
        let element = field.map { " (\($0.description))" } ?? ""
        let outcome = pasted
            ? "does not hold exactly the text after Ctrl+A, Delete, typed keys and a paste"
            : "holds less than the text after Ctrl+A, Delete and typed keys"
        return AndroidError(
            .textNotAccepted,
            "The focused field on \(serial)\(element) \(outcome): the app filters what it accepts. Check it with describe-ui, and type what the field allows."
        )
    }

    static func keysNotTaken(_ serial: String, sent: Int, of total: Int) -> AndroidError {
        AndroidError(
            .textNotAccepted,
            "Typing on \(serial) stopped after \(sent) of \(total) characters: the app had not taken them after 10 s, and Android drops keys that wait that long. Check the field with `offsider describe-ui --device \(serial)`, then type what is missing."
        )
    }

    static func pressedKeysNotTaken(_ serial: String) -> AndroidError {
        AndroidError(
            .textNotAccepted,
            "Pressing the keys on \(serial) stopped part-way: the app had not taken them after 10 s, and Android drops keys that wait that long. Check the field with `offsider describe-ui --device \(serial)`, then press what is missing."
        )
    }

    static func pasteFocusMoved(_ serial: String, expected: AndroidFieldInfo, focused: AndroidFieldInfo) -> AndroidError {
        let now = focused.description.isEmpty ? "another field" : focused.description
        return AndroidError(
            .textNotAccepted,
            "Input focus on \(serial) moved from the field Offsider typed into (\(expected.description)) to \(now) before the text could be pasted, so nothing was pasted. Tap the field and run the command again."
        )
    }

    static func fieldNotEditable(_ serial: String, className: String?, resourceId: String?) -> AndroidError {
        let parts = [className.map { "`\($0)`" }, resourceId.map { "id `\($0)`" }].compactMap { $0 }
        let element = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
        return AndroidError(
            .fieldNotEditable,
            "The element with input focus on \(serial)\(element) is not a text field, so type --replace cannot set its text. Tap the text field first."
        )
    }

    static func unsupportedKey(_ usage: UInt32) -> AndroidError {
        AndroidError(
            .unsupportedKey,
            "Key \(usage) has no Android equivalent. Supported HID usages: 4 to 49, 51 to 57, 58 to 69 (F1 to F12), 73 to 82, 118 (Menu), 127 to 129 and 224 to 231."
        )
    }

    static func unsupportedControlCharacter(_ scalar: Unicode.Scalar) -> AndroidError {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        let code = String(repeating: "0", count: max(0, 4 - hex.count)) + hex
        return AndroidError(
            .unsupportedControlCharacter,
            "Cannot type the control character U+\(code) on Android. Use `key` for special keys."
        )
    }

    static func displayProbeUnparseable(_ serial: String, firstLine: String) -> AndroidError {
        AndroidError(
            .displayProbeUnparseable,
            "Could not read the display size and rotation of \(serial) (\(firstLine)). Check the device with `offsider doctor --device \(serial)`."
        )
    }

    static func displaysUnreadable(_ serial: String) -> AndroidError {
        AndroidError(
            .displaysUnreadable,
            "Could not find a built-in display in `dumpsys display` on \(serial). Check the device with `offsider doctor --device \(serial)`."
        )
    }

    static func unknownDisplay(_ serial: String, requested: String, available: [DisplayDescriptor]) -> AndroidError {
        let names = available.map { "\($0.role.rawValue) (\($0.platformId))" }.joined(separator: ", ")
        return AndroidError(.unknownDisplay, "Unknown display '\(requested)' on \(serial). Use one of: \(names).")
    }

    static func awakeStateUnreadable(_ serial: String, output: String) -> AndroidError {
        let firstLine = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "no output"
        return AndroidError.adbCommandFailed(
            serial: serial,
            command: "dumpsys power; dumpsys window policy",
            detail: "expected mWakefulness and the keyguard state but got \(firstLine)"
        )
    }

    static func codeFieldMissing(_ serial: String) -> AndroidError {
        AndroidError(.deviceLocked, "The lock screen of \(serial) showed no PIN or password field, so Offsider typed nothing. Unlock it on the device.")
    }

    static func displayOff(_ serial: String, display: DisplayDescriptor, posture: Posture?, phone: Bool = false) -> AndroidError {
        let state = "The \(display.role.rawValue) display (\(display.platformId)) of \(serial) is off (posture \(posture?.rawValue ?? "unknown")), so it has nothing to capture."
        switch display.role {
        case .cover where phone: return AndroidError(.displayOff, "\(state) Fold the phone, or run `offsider posture closed --device \(serial)`, then retry.")
        case .inner where phone: return AndroidError(.displayOff, "\(state) Unfold the phone, or run `offsider posture open --device \(serial)`, then retry.")
        case .cover: return AndroidError(.displayOff, "\(state) Fold the emulator with `offsider posture closed --device \(serial)`, then retry.")
        case .inner: return AndroidError(.displayOff, "\(state) Unfold the emulator with `offsider posture open --device \(serial)`, then retry.")
        case .main, .external: return AndroidError(.displayOff, "\(state) Turn it on, then retry.")
        }
    }

    static func notFoldable(_ serial: String) -> AndroidError {
        AndroidError(.postureUnavailable, "\(serial) is not a foldable device; `cmd device_state print-states` lists fewer than two states.")
    }

    static func postureUnavailable(_ serial: String, posture: Posture, states: [String], reason: AdbReason) -> AndroidError {
        AndroidError(
            .postureUnavailable,
            "Cannot set \(serial) to \(posture.rawValue): its gRPC endpoint \(reason.clause), and `cmd device_state print-states` lists no matching state (\(states.joined(separator: ", "))). \(DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice ? "Fold the phone by hand instead." : "Fold it in the emulator's extended controls instead.")"
        )
    }

    static func postureFailed(_ serial: String, path: String, detail: String) -> AndroidError {
        let trimmed = detail.hasSuffix(".") ? String(detail.dropLast()) : detail
        return AndroidError(.postureFailed, "Setting the posture of \(serial) over \(path) failed: \(trimmed). Check with `offsider posture --device \(serial)`.")
    }

    static func noAVDNamed(_ name: String, available: [String]) -> AndroidError {
        if let closest = SelectorText.nearMatches(for: name, among: available, limit: 1).first?.text {
            return AndroidError(.noAVDNamed, "No AVD named \(name); the closest is \(closest).", hint: "offsider boot \(closest)")
        }
        let list = available.isEmpty ? "This Mac has no AVDs." : "AVDs on this Mac: \(available.joined(separator: ", "))."
        return AndroidError(.noAVDNamed, "No AVD named \(name). \(list) Create one in Android Studio's Device Manager.")
    }

    static func emulatorMissing(sdkRoot: String) -> AndroidError {
        AndroidError(
            .emulatorMissing,
            "The Android Emulator is not installed in \(sdkRoot)/emulator.",
            hint: "\(sdkRoot)/cmdline-tools/latest/bin/sdkmanager emulator"
        )
    }

    static func emulatorLaunchFailed(path: String, detail: String) -> AndroidError {
        AndroidError(.emulatorLaunchFailed, "Could not start \(path): \(detail).")
    }

    /// Names the stale lock files boot removed before this launch, which the failure may be about.
    func namingStaleLocks(_ names: [String], in directory: String) -> AndroidError {
        guard !names.isEmpty else { return self }
        return AndroidError(kind, message + " Before this launch Offsider removed \(names.joined(separator: " and ")) from \(directory), left by an emulator that was no longer running.", hint: explicitHint)
    }

    static func emulatorExited(status: Int32, logPath: String, tail: String) -> AndroidError {
        let lines = tail.isEmpty ? " The log is empty." : " Last lines of \(logPath):\n\(tail)"
        return AndroidError(.emulatorExited, "The emulator exited during start-up (status \(status)).\(lines)")
    }

    static func bootTimeout(avd: String, serial: String?, seconds: Int, logPath: String?) -> AndroidError {
        let device = serial.map { "\(avd) (\($0))" } ?? avd
        let hint = logPath.map { "check its window or \($0)" } ?? "check its window"
        return AndroidError(
            .bootTimeout,
            "\(device) did not finish booting within \(seconds) s. It is still running; \(hint), then run `offsider boot \(avd)` again to keep waiting."
        )
    }

    static func notSupported(_ feature: String) -> AndroidError {
        AndroidError(.notSupported, "\(feature) is not supported on Android emulators in this build.")
    }

    /// `input` has no multi-finger form, so two fingers need gRPC or the helper.
    static let twoFingersOverInput = AndroidError(
        .notSupported,
        "Two-finger touches cannot go through `input`, which moves one finger: they need an emulator's gRPC input or the UiAutomation helper, which OFFSIDER_ANDROID_TRANSPORT=adb or OFFSIDER_ANDROID_INPUT=input in this shell turns off."
    )

    static func unsupportedButton(_ button: HardwareButton) -> AndroidError {
        AndroidError(.unsupportedButton, "The \(Self.buttonName(button)) button is iOS only. Android buttons: back, app-switch, home, lock, menu, volume-up, volume-down.")
    }

    static func inputFailed(serial: String, detail: String) -> AndroidError {
        AndroidError(.inputFailed, "Input on \(serial) failed: \(detail). Check that the device is still connected with `offsider devices`.")
    }

    private static func buttonName(_ button: HardwareButton) -> String {
        switch button {
        case .applePay: return "apple-pay"
        case .sideButton: return "side-button"
        case .appSwitch: return "app-switch"
        case .volumeUp: return "volume-up"
        case .volumeDown: return "volume-down"
        default: return button.rawValue
        }
    }
}

/// Android shows no window for a moment while an activity starts or restarts; polling callers retry it.
extension AndroidError: TransientFailure {
    public var isTransient: Bool { kind == .uiautomatorNoWindow || kind == .noWindow }
}

/// Another app in front clears when the app under test comes back, so a wait counts it as not yet met.
extension AndroidError: OtherAppFailure {
    public var isOtherAppInFront: Bool { kind == .otherAppInFront }
}

extension AndroidError: OffsiderFailure {
    public var reason: FailureReason {
        switch kind {
        case .sdkVariableWithoutAdb: return .androidSdkMissing
        case .nonLoopbackAdbServer, .invalidAdbServerSetting, .foreignAdbServer: return .adbServerMisconfigured
        case .adbServerNotRunning, .adbServerStartFailed, .adbServerNoAnswer: return .adbServerUnavailable
        case .adbProtocol: return .adbProtocolError
        case .adbCommandFailed: return .adbCommandFailed
        case .serialNotRunning, .noDeviceNamed: return .deviceNotFound
        case .avdNotRunning: return .deviceNotBooted
        case .deviceOffline, .stillBooting: return .deviceNotReady
        case .deviceUnauthorised: return .deviceUnauthorised
        case .deviceLocked: return .deviceLocked
        case .avdRunningTwice, .ambiguousDeviceName: return .deviceAmbiguous
        case .unsupportedDevice: return .notSupported
        case .appNotInstalled: return .appNotInstalled
        case .noAVDNamed: return .avdNotFound
        case .grpcRequired: return .emulatorGrpcRequired
        case .uiautomatorBusy, .helperBusy: return .uiautomationBusy
        case .uiautomatorIdle: return .screenNotIdle
        case .uiautomatorNoWindow, .noWindow: return .noWindow
        case .uiautomatorFailed: return .treeReadFailed
        case .helperUnavailable: return .helperUnavailable
        case .helperCrashed, .helperFailed: return .helperFailed
        case .helperTimedOut: return .helperTimedOut
        case .noFocusedField: return .noFocusedField
        case .fieldNotEditable: return .fieldNotEditable
        case .securePasteRefused: return .securePasteRefused
        case .appNotAllowed, .otherAppInFront: return .appNotAllowed
        case .widgetNotShown: return .widgetNotShown
        case .textNotAccepted: return .textNotAccepted
        case .unsupportedKey: return .unsupportedKey
        case .unsupportedButton: return .unsupportedButton
        case .unsupportedControlCharacter: return .unsupportedText
        case .displayProbeUnparseable, .displaysUnreadable: return .displayUnreadable
        case .unknownDisplay: return .unknownDisplay
        case .displayOff: return .displayOff
        case .postureUnavailable, .notSupported: return .notSupported
        case .postureFailed: return .postureFailed
        case .inputFailed: return .inputFailed
        case .invalidSetting: return .invalidSetting
        case .grpcNoCredentials, .grpcKeyNotActivated, .grpcUnauthenticated, .grpcPermissionDenied: return .emulatorGrpcAuthFailed
        case .grpcUnavailable: return .emulatorGrpcUnavailable
        case .grpcDeadlineExceeded: return .emulatorTimedOut
        case .grpcFailed: return .emulatorGrpcFailed
        case .screenshotFailed: return .screenshotFailed
        case .videoOutputFailed: return .videoFailed
        case .emulatorMissing: return .emulatorMissing
        case .emulatorLaunchFailed, .emulatorExited: return .emulatorLaunchFailed
        case .bootTimeout: return .bootTimedOut
        case .shutdownPhone, .emulatorUnconfirmed: return .deviceNotAllowed
        case .emulatorStillStarting: return .deviceNotReady
        case .emulatorStopRefused: return .shutdownFailed
        case .emulatorStopTimedOut: return .shutdownTimedOut
        }
    }

    public var failureMessage: String { message }

    public var ask: String? { explicitAsk ?? reason.personAsk }

    /// The message's first backticked Offsider or adb command; never the failed command itself, which can carry typed text.
    public var hint: String? {
        if let explicitHint { return explicitHint }
        switch reason.exitCode {
        case .deviceUnavailable where kind == .deviceLocked:
            return Self.firstCommand(in: message)
        case .deviceUnavailable where kind == .avdNotRunning || kind == .stillBooting || kind == .deviceOffline:
            return Self.firstCommand(in: message) ?? "offsider devices"
        case .deviceUnavailable:
            return "offsider devices"
        default:
            return kind == .adbCommandFailed ? nil : Self.firstCommand(in: message)
        }
    }

    private static func firstCommand(in message: String) -> String? {
        let parts = message.split(separator: "`", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let command = String(parts[1])
        return command.hasPrefix("offsider ") || command.hasPrefix("adb ") ? command : nil
    }
}

extension HelperDexError: OffsiderFailure {
    public var reason: FailureReason { .helperUnavailable }
    public var failureMessage: String { description }
}
