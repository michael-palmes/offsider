import Foundation

/// Pure verdicts for the Android checks, and the order and dependency skips they report in.
public enum AndroidDoctorRules {
    public typealias Verdict = DoctorRules.Verdict

    public static let supportedABI = "arm64-v8a"
    public static let metroPort = 8742

    // MARK: Host

    public static func sdk(_ fact: AndroidSDKFact, deviceNamed: Bool) -> Verdict {
        switch fact {
        case .found(let root, let source, _):
            return (.pass, "\(root) (\(source))", nil)
        case .variableWithoutAdb(let variable, let message):
            return (.fail, message, "Point \(variable) at an SDK with Platform-Tools installed, or unset it.")
        case .notFound where deviceNamed:
            return (.fail, "Android SDK not found", "Set ANDROID_HOME to your SDK (Android Studio installs it in ~/Library/Android/sdk), or put adb on PATH.")
        case .notFound:
            return (.skip, "not installed", nil)
        }
    }

    public static func adb(_ binary: AdbBinaryFact, server: AdbServerFact?) -> Verdict {
        switch binary {
        case .failed(let message):
            return (.fail, "adb could not run: \(message)", "Reinstall Platform-Tools with the Android SDK Manager.")
        case .version(let version, let binaryProtocol):
            guard case .answering(_, let serverProtocol)? = server else {
                return (.pass, "adb \(version)", nil)
            }
            if let binaryProtocol, binaryProtocol != serverProtocol {
                return (
                    .warn,
                    "adb \(version) speaks protocol \(binaryProtocol), but the running server speaks \(serverProtocol), so another SDK started it",
                    "Offsider never restarts a running server. Use one SDK: when nothing else needs it, stop the other server with that SDK's adb kill-server."
                )
            }
            return (.pass, "adb \(version), server protocol \(serverProtocol)", nil)
        }
    }

    /// An idle Mac without an adb server is normal, so it only warns when an Android device was named.
    public static func adbServer(_ fact: AdbServerFact, deviceNamed: Bool = true, owner: AdbServerOwnerFact? = nil) -> Verdict {
        switch fact {
        case .answering(let endpoint, _):
            if case .other(let executable, let pid, let sdkAdb)? = owner {
                return (
                    .warn,
                    "Answering on \(endpoint), but from \(executable) (pid \(pid)), not this SDK's \(sdkAdb)",
                    "Offsider never stops a running server. If you did not start that program, stop it; the next Offsider command starts the SDK's adb."
                )
            }
            return (.pass, "Answering on \(endpoint)", nil)
        case .notRunning(let endpoint) where !deviceNamed:
            return (.skip, "no adb server on \(endpoint); Android commands start one with ADB_MDNS=0", nil)
        case .notRunning(let endpoint):
            return (.warn, "No adb server on \(endpoint)", "Any Offsider Android command, or offsider doctor --fix, starts it with ADB_MDNS=0.")
        case .noAnswer(let endpoint, let detail):
            return (.fail, "\(endpoint) did not answer: \(detail)", "Check what holds that port; Offsider never kills it.")
        case .badSetting(let message):
            return (.fail, message, nil)
        }
    }

    public static func isAdbServerFixable(_ fact: AdbServerFact?) -> Bool {
        if case .notRunning? = fact { return true }
        return false
    }

    /// Anything other than a clear answer is a skip, since the wording differs between Platform-Tools releases.
    public static func mdnsFact(fromCheckReply reply: String) -> AdbMDNSFact {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("discovery disabled") {
            return .disabled(text)
        }
        if lower.hasPrefix("mdns daemon version") {
            return .active(text)
        }
        return .unknown(text.isEmpty ? "an empty reply" : text)
    }

    public static func mdns(_ fact: AdbMDNSFact) -> Verdict {
        switch fact {
        case .disabled:
            return (.pass, "mDNS discovery is off", nil)
        case .active(let reply):
            return (
                .warn,
                "mDNS discovery is on (\(reply)), so this server was started without ADB_MDNS=0 and sends multicast on the LAN",
                "When nothing else needs adb, run adb kill-server (it disconnects Android Studio and other adb users); the next Offsider command starts it again with ADB_MDNS=0."
            )
        case .unknown(let reply):
            return (.skip, "could not tell from host:mdns:check (\(reply))", nil)
        }
    }

    public static func emulator(revision: String?) -> Verdict {
        guard let revision else {
            return (.warn, "The Android Emulator package is not installed; only offsider boot needs it", "Install it with the Android SDK Manager.")
        }
        return (.pass, "Emulator \(revision)", nil)
    }

    public static func helperBundle(_ fact: HelperBundleFact) -> Verdict {
        switch fact {
        case .ok(let version, let protocolVersion):
            return (.pass, "Helper \(version), protocol \(protocolVersion)", nil)
        case .problem(let message):
            return (.fail, message, "Reinstall Offsider.")
        }
    }

    public static func devices(_ rows: [AndroidDeviceRow]) -> Verdict {
        guard !rows.isEmpty else { return (.pass, "No devices connected", nil) }
        let emulators = rows.filter { $0.kind == "emulator" }
        let others = rows.count - emulators.count
        var parts: [String] = []
        if !emulators.isEmpty {
            let online = emulators.filter { $0.state != "Offline" && $0.state != "Unauthorised" }.count
            parts.append("\(DoctorRules.plural(emulators.count, "emulator")) (\(online) online)")
        }
        if others > 0 {
            parts.append(DoctorRules.plural(others, "other device"))
        }
        return (.pass, parts.joined(separator: ", "), nil)
    }

    // MARK: Device

    public static func deviceState(_ facts: AndroidDeviceFacts, audience: ErrorAudience = .current) -> Verdict {
        let serial = facts.serial ?? facts.id
        let label = facts.isPhysical ? DeviceName.label(maker: facts.awake?.maker, model: facts.model) : facts.avdName ?? facts.model
        let name = DeviceName.display(serial, label: label)
        if facts.isPhysical {
            switch facts.state {
            case .booted: return (.pass, "\(name), a phone connected over USB", nil)
            case .offline: return (.fail, "\(name) is offline", "Reconnect the cable and unlock the phone, then run doctor again.")
            case .unauthorised: return (.fail, "\(name) is unauthorised", "Unlock the phone and accept the \"Allow USB debugging?\" prompt.")
            default: break
            }
        }
        switch facts.state {
        case .booted:
            return (.pass, "\(name), booted", nil)
        case .booting:
            return (.warn, "\(name), still booting", "Wait for it to finish booting, then run doctor again.")
        case .bootPINPrompt:
            return (
                .fail,
                "\(name) is waiting for its boot PIN, so apps cannot be installed: its storage is a small temporary disk until the PIN is entered",
                BootPINPrompt.hint(name: label ?? serial, isPhysical: facts.isPhysical, audience: audience)
            )
        case .offline:
            return (.fail, "\(name) is offline", "Wait a moment; if it stays offline, restart the emulator.")
        case .unauthorised:
            return (.fail, "\(name) is unauthorised", "Accept the USB debugging prompt on the device.")
        case .other(let state):
            return (.fail, "adb reports \(name) as \(state)", nil)
        case .notFound(let message):
            return (.fail, message, "Check the ID with offsider devices.")
        }
    }

    /// A phone's system image cannot be swapped, so its warning names what to check rather than an image to use.
    public static func image(apiLevel: Int?, release: String?, abi: String?, isPhysical: Bool = false) -> Verdict {
        var parts: [String] = []
        if let release { parts.append("Android \(release)") }
        if let apiLevel { parts.append("API \(apiLevel)") }
        parts.append(abi ?? "unknown ABI")
        let detail = parts.joined(separator: ", ")
        guard abi == supportedABI else {
            guard isPhysical else {
                return (.warn, detail, "Offsider ships and tests \(supportedABI) images only; use an \(supportedABI) system image.")
            }
            return (
                .warn,
                detail + ", untested: Offsider tests \(supportedABI) phones only, though its helper and input do not depend on the ABI",
                "Check each command's first result on this phone with --verify or a screenshot."
            )
        }
        return (.pass, detail, nil)
    }

    public static func grpc(_ fact: EmulatorGrpcFact) -> Verdict {
        let fallback = "commands use adb (slower screenshots, ASCII-only type)"
        let bootHint = "Start the emulator with offsider boot <AVD> so it has a gRPC endpoint."
        let forcedHint = "\(bootHint) Or unset OFFSIDER_ANDROID_TRANSPORT."
        switch fact {
        case .forcedAdb:
            return (.skip, "OFFSIDER_ANDROID_TRANSPORT is adb", nil)
        case .noDiscoveryFile(let forced):
            return forced
                ? (.fail, "OFFSIDER_ANDROID_TRANSPORT is grpc, but this emulator has no discovery file", forcedHint)
                : (.warn, "No discovery file for this emulator, so \(fallback)", bootHint)
        case .noGrpcPort(let forced):
            return forced
                ? (.fail, "OFFSIDER_ANDROID_TRANSPORT is grpc, but the discovery file lists no gRPC port", forcedHint)
                : (.warn, "Its discovery file lists no gRPC port, so \(fallback)", bootHint)
        case .connected(let endpoint, let auth, let milliseconds, let booted):
            let state = booted ? "" : "; the emulator reports it has not finished booting"
            return (.pass, "\(endpoint), \(auth) auth, getStatus \(milliseconds) ms; commands use gRPC\(state)", nil)
        case .failed(let message, let forced):
            let hint = "Restart the emulator with offsider boot <AVD>" + (ErrorAudience.current == .person ? ", or set OFFSIDER_ANDROID_GRPC_AUTH=jwt in your shell." : ".")
            return forced
                ? (.fail, "OFFSIDER_ANDROID_TRANSPORT is grpc, but gRPC failed: \(message)", hint)
                : (.warn, "gRPC failed (\(message)), so \(fallback)", hint)
        }
    }

    public static func uiAutomation(_ fact: UiAutomationFact) -> Verdict {
        if !fact.offsiderHelperPids.isEmpty, !fact.onlyWarmHelper {
            let pids = fact.offsiderHelperPids.map(String.init).joined(separator: ", ")
            return (.warn, "An Offsider helper is running (pid \(pids)): another command, or one exiting within 10 s", "Wait for the other command to finish, then run doctor again.")
        }
        if !fact.enabledServices.isEmpty {
            return (
                .warn,
                "Accessibility services are enabled (\(fact.enabledServices.joined(separator: ", "))); TalkBack and similar services change how taps work",
                "Turn them off in Settings > Accessibility while Offsider drives the device."
            )
        }
        if fact.onlyWarmHelper, let pid = fact.warmHelperPid {
            return (.pass, "Held by Offsider's warm helper (pid \(pid)) between commands; no other accessibility service enabled", nil)
        }
        return (.pass, "Free; no accessibility service enabled", nil)
    }

    public static func helper(_ fact: HelperProbeFact) -> Verdict {
        switch fact {
        case .ready(let launch, let pushed, let hello, let ping, let protocolVersion, let sdkInt):
            let pinged = ping.map { "ping \($0) ms" } ?? "ping skipped while it serves a command"
            return (.pass, "Ready in \(launch) ms (pushed: \(pushed ? "yes" : "no")), hello \(hello) ms, \(pinged), protocol \(protocolVersion), API \(sdkInt)", nil)
        case .busy(let detail):
            return (
                .fail,
                "Another UiAutomation client holds the slot: \(detail)",
                "Stop the other client (Appium, Maestro, uiautomator or Layout Inspector), then retry."
            )
        case .unavailable(let reason):
            return (.warn, "Unavailable: \(reason); screen reads fall back to uiautomator, about 2 s each", "Reinstall Offsider if its bundle is damaged.")
        case .forcedOff:
            return (.skip, "OFFSIDER_ANDROID_TREE is uiautomator", nil)
        }
    }

    /// Input reaches apps only while the screen is on and unlocked.
    public static func screen(_ reading: AwakeReading, deviceID: String) -> Verdict {
        let wake = "Run `offsider wake --device \(deviceID)`."
        switch (reading.screen, reading.lockScreen) {
        case (.on, .hidden):
            return (.pass, "On and unlocked", nil)
        case (.on, .secure):
            return (
                .warn,
                "On, \(reading.credentialName) lock screen showing; input and screen reads reach the lock screen",
                reading.credential == "pattern"
                    ? LockReport.patternHint
                    : "Unlock it on the device, or save its code with `offsider unlock-code set` and run `offsider wake --unlock --device \(deviceID)`."
            )
        case (.on, .swipe):
            return (.warn, "On, lock screen showing; input and screen reads reach the lock screen", wake)
        case (.dreaming, _):
            return (.warn, "Showing a screen saver; input and screen reads do not reach the app", wake)
        case (.off, _), (.dozing, _):
            return (.warn, "Off; input and screen reads do not reach the app", wake)
        }
    }

    /// A React Native debug build and Metro's bundle need about 2.75 GB; a phone's RAM is what it is.
    public static func memory(memTotalKB: Int, avdName: String?, isPhysical: Bool) -> Verdict {
        let detail = "\(BootReport.memorySummary(memTotalKB)) of RAM"
        guard !isPhysical, memTotalKB < BootReport.lowMemoryKB else { return (.pass, detail, nil) }
        return (
            .warn,
            detail + ", which is tight for a React Native debug build",
            "Close it, then run `offsider boot \(avdName ?? "<AVD>") --memory 4096`."
        )
    }

    static let keychainHint = "Unlock the login Keychain on this Mac, then run doctor again."

    /// A phone left running for hours: low and not charging, or hot. Nil when the battery was not read.
    public static func battery(_ facts: AndroidDeviceFacts) -> DoctorCheckResult? {
        guard let level = facts.batteryLevel else { return nil }
        let charging = !(facts.awake?.charging.isEmpty ?? true)
        let celsius = facts.batteryTenthsCelsius.map { Double($0) / 10 }
        let detail = "\(level)%\(charging ? ", charging" : ", not charging")" + (celsius.map { ", " + String(format: "%.1f", $0) + " °C" } ?? "")
        if let celsius, celsius >= 45 { return DoctorCheckResult(id: .androidDeviceBattery, status: .fail, detail: detail + ": too hot to run for long", hint: "Take it out of its case and away from heat.") }
        if !charging, level < 30 { return DoctorCheckResult(id: .androidDeviceBattery, status: .fail, detail: detail, hint: "Connect it to power.") }
        if let celsius, celsius >= 40 { return DoctorCheckResult(id: .androidDeviceBattery, status: .warn, detail: detail + ": warm", hint: "Keep it out of its case and away from heat.") }
        if !charging, level < 80 { return DoctorCheckResult(id: .androidDeviceBattery, status: .warn, detail: detail, hint: "Connect it to power.") }
        return DoctorCheckResult(id: .androidDeviceBattery, status: .pass, detail: detail)
    }

    /// Apps cannot start on a device set up with a credential until it is unlocked once after boot; a saved code Offsider will not type warns even when it is unlocked.
    public static func lock(_ reading: AwakeReading, unlockCode: UnlockCodeFact?, deviceID: String, codeKey: String, timeZone: TimeZone = .current) -> Verdict {
        guard reading.hasCredential else { return (.pass, "No PIN, pattern or password", nil) }
        let lock = LockReport(reading, savedCode: unlockCode?.saved ?? false, lastAttempt: unlockCode?.lastAttempt)
        let attempt = lock.blockingAttempt
        let unreadable = attempt == nil ? unlockCode?.unreadable : nil
        let saved = attempt.map { ". " + $0.problem(name: "the device", timeZone: timeZone) }
            ?? unreadable.map { "; code saved: unknown, as \($0)" }
            ?? "; code saved: \(lock.savedCode ? "yes" : "no")"
        let set = reading.credential == nil ? "\(reading.credentialName) set (Android does not say which here; unlock-code takes a PIN or password only)" : "\(reading.credentialName) set"
        let state: String
        switch reading.userUnlocked {
        case false?:
            return (.fail, "\(set); waiting for its first unlock since boot, so apps cannot start\(saved)", unreadable == nil ? lock.unlockHint(deviceID: deviceID, codeKey: codeKey) : keychainHint)
        case true?:
            state = "\(set); unlocked since boot\(saved)"
        case nil:
            state = "\(set)\(saved)"
        }
        if unreadable != nil { return (.warn, state, keychainHint) }
        guard attempt != nil else { return (.pass, state, nil) }
        return (.warn, state, lock.unlockHint(deviceID: deviceID, codeKey: codeKey))
    }

    /// Off lets the screen time out, and a PIN, pattern or password lock screen return.
    public static func stayAwake(_ reading: AwakeReading, deviceID: String) -> Verdict {
        let fix = "Run `offsider stay-awake on --device \(deviceID)`."
        let timeout = reading.screenTimeoutSummary.map { "after \($0) without input" } ?? "when it times out"
        guard !reading.stayAwake.isEmpty else {
            if reading.screenTimeoutSummary == "never" { return (.pass, "Off: the screen never turns off on its own", nil) }
            let lock = !reading.hasCredential ? "" : ", then the \(reading.credentialName) lock screen returns"
            return (.warn, "Off: the screen turns off \(timeout)\(lock)", fix)
        }
        if reading.timeoutCappedByPolicy {
            return (.warn, "On, but a device policy caps the screen timeout, so Android ignores it", "Remove the work profile or device admin policy that limits the screen timeout.")
        }
        if !reading.staysAwake, reading.screenTimeoutSummary == "never" {
            return (.pass, "On; not charging, but the screen never turns off on its own", nil)
        }
        if reading.charging.isEmpty {
            return (.warn, "On, but the device is not charging, so the screen turns off \(timeout)", "Connect it to power.")
        }
        if !reading.staysAwake {
            return (.warn, "On while charging over \(reading.stayAwake.summary), but the device charges over \(reading.charging.summary)", fix)
        }
        return (.pass, "On; charging over \(reading.charging.summary)", nil)
    }

    /// `null` is the 7-day default; `0` is Developer options > Disable adb authorization timeout.
    public static func adbAuthorisation(_ setting: String) -> Verdict {
        let hint = "Turn on Developer options > Disable adb authorization timeout."
        if setting == "0" { return (.pass, "Never lapses", nil) }
        let days = setting == "null" ? 7 : Int(setting).map { max(1, $0 / 86_400_000) }
        guard let days else { return (.warn, "Unreadable setting \(setting)", hint) }
        return (.warn, "Lapses after \(days) day\(days == 1 ? "" : "s") without a connection from this Mac, and the phone then asks again", hint)
    }

    /// An automatic update restarts the phone, which then waits at its lock screen.
    public static func systemUpdates(_ setting: String) -> Verdict {
        guard setting == "1" else {
            return (.warn, "Automatic system updates are on, so the phone can restart to install one", "Turn off automatic system updates in Developer options.")
        }
        return (.pass, "Automatic system updates are off", nil)
    }

    /// WebView 80 brought the JavaScript that web widgets such as Cloudflare Turnstile now need; an older one fails to run them.
    static let oldestUsefulWebView = 80

    public static func webView(_ version: String) -> Verdict {
        guard let major = Int(version.prefix { $0.isNumber }), major < oldestUsefulWebView else {
            return (.pass, "version \(version)", nil)
        }
        return (
            .warn,
            "version \(version), too old to run web widgets such as Cloudflare Turnstile (needs \(oldestUsefulWebView) or later)",
            "Update Android System WebView on the device, or test web sign-in on a newer one."
        )
    }

    /// The version in `dumpsys webviewupdate`'s `Current WebView package (name, version): (com.android.webview, 70.0.3538.110)`.
    public static func webViewVersion(fromDump dump: String) -> String? {
        for line in dump.split(whereSeparator: \.isNewline) where line.contains("Current WebView package") {
            guard let comma = line.lastIndex(of: ","), line.hasSuffix(")") else { continue }
            let version = line[line.index(after: comma)...].dropLast().trimmingCharacters(in: .whitespaces)
            if !version.isEmpty, version != "version" { return version }
        }
        return nil
    }

    /// Information only: marks the reverses `rn open` set (`offsider`), which `session stop` removes; it never touches another.
    public static func metroReverse(_ lines: [String]?, offsider: [Int] = []) -> Verdict {
        guard let lines else { return (.pass, "Could not read the reverse list", nil) }
        let pairs = MetroReverse.mappings(lines.joined(separator: "\n")).map { remote, local in
            let set = offsider.contains { remote == "tcp:\($0)" && local == "tcp:\($0)" }
            let note = set ? " (set by Offsider until session stop)" : remote == "tcp:\(metroPort)" ? " (Metro)" : ""
            return "\(remote) to \(local)\(note)"
        }
        return (.pass, pairs.isEmpty ? "none" : pairs.joined(separator: ", "), nil)
    }

    // MARK: Composition

    public static func hostChecks(_ facts: AndroidHostFacts, deviceNamed: Bool) -> [DoctorCheckResult] {
        var checks = [DoctorCheckResult(id: .androidSDK, verdict: sdk(facts.sdk, deviceNamed: deviceNamed))]
        guard case .found = facts.sdk else {
            let dependents: [DoctorCheckID] = [.androidAdb, .androidAdbServer, .androidAdbMDNS, .androidEmulator]
            checks += dependents.map { .skipped($0, "requires android.sdk") }
            checks.append(DoctorCheckResult(id: .androidHelperBundle, verdict: helperBundle(facts.helperBundle)))
            checks.append(.skipped(.androidDevices, "requires android.sdk"))
            return checks
        }
        if let binary = facts.adb {
            checks.append(DoctorCheckResult(id: .androidAdb, verdict: adb(binary, server: facts.server)))
        } else {
            checks.append(.skipped(.androidAdb, "requires android.sdk"))
        }
        if let server = facts.server {
            let verdict = adbServer(server, deviceNamed: deviceNamed, owner: facts.serverOwner)
            checks.append(DoctorCheckResult(id: .androidAdbServer, verdict: verdict, fixable: verdict.status == .warn && isAdbServerFixable(server)))
        } else {
            checks.append(.skipped(.androidAdbServer, "requires android.sdk"))
        }
        if let mdns = facts.mdns {
            checks.append(DoctorCheckResult(id: .androidAdbMDNS, verdict: self.mdns(mdns)))
        } else {
            checks.append(.skipped(.androidAdbMDNS, "requires android.adb-server"))
        }
        checks.append(DoctorCheckResult(id: .androidEmulator, verdict: emulator(revision: facts.emulatorRevision)))
        checks.append(DoctorCheckResult(id: .androidHelperBundle, verdict: helperBundle(facts.helperBundle)))
        if let rows = facts.devices {
            checks.append(DoctorCheckResult(id: .androidDevices, verdict: devices(rows)))
        } else {
            checks.append(.skipped(.androidDevices, "requires android.adb-server"))
        }
        return checks
    }

    static let deviceDependents: [DoctorCheckID] = [
        .androidDeviceImage, .androidDeviceMemory, .androidDeviceHostMemory, .androidDeviceScreen, .androidDeviceLock, .androidDeviceStayAwake, .androidDeviceGrpc, .androidDeviceUiAutomation,
        .androidDeviceHelper, .androidDeviceMetroReverse, .androidDeviceWebView, .androidDeviceAdbExpiry, .androidDeviceSystemUpdates,
    ]

    /// `hostBlocker` names the failed host check the device checks need, such as `android.sdk`.
    public static func deviceChecks(_ facts: AndroidDeviceFacts?, hostBlocker: DoctorCheckID?) -> [DoctorCheckResult] {
        guard let facts, hostBlocker == nil else {
            let reason = "requires \((hostBlocker ?? .androidAdbServer).rawValue)"
            return ([.androidDeviceState] + deviceDependents).map { .skipped($0, reason) }
        }
        var checks = [DoctorCheckResult(id: .androidDeviceState, verdict: deviceState(facts))]
        guard facts.state == .booted else {
            return checks + deviceDependents.map { .skipped($0, "requires android-device.state") }
        }
        checks.append(DoctorCheckResult(id: .androidDeviceImage, verdict: image(apiLevel: facts.apiLevel, release: facts.release, abi: facts.abi, isPhysical: facts.isPhysical)))
        if let kilobytes = facts.awake?.memTotalKB {
            checks.append(DoctorCheckResult(id: .androidDeviceMemory, verdict: memory(memTotalKB: kilobytes, avdName: facts.avdName, isPhysical: facts.isPhysical)))
        } else {
            checks.append(.skipped(.androidDeviceMemory, "could not read MemTotal"))
        }
        checks.append(DoctorCheckResult(id: .androidDeviceHostMemory, verdict: DeviceSlowdownRules.emulator(
            footprintBytes: facts.emulatorFootprintBytes, memTotalKB: facts.awake?.memTotalKB,
            deviceID: facts.avdName ?? facts.serial ?? facts.id, isPhysical: facts.isPhysical
        )))
        if let awake = facts.awake {
            checks.append(DoctorCheckResult(id: .androidDeviceScreen, verdict: screen(awake, deviceID: facts.id)))
            if awake.credential == nil, awake.keyguardSecure == nil {
                checks.append(.skipped(.androidDeviceLock, "could not read the lock settings"))
            } else {
                checks.append(DoctorCheckResult(id: .androidDeviceLock, verdict: lock(awake, unlockCode: facts.unlockCode, deviceID: facts.id, codeKey: facts.unlockCodeKey)))
            }
            checks.append(DoctorCheckResult(id: .androidDeviceStayAwake, verdict: stayAwake(awake, deviceID: facts.id)))
        } else {
            checks += [
                .skipped(.androidDeviceScreen, "could not read the power state"),
                .skipped(.androidDeviceLock, "could not read the power state"),
                .skipped(.androidDeviceStayAwake, "could not read the power state"),
            ]
        }
        if let grpc = facts.grpc {
            checks.append(DoctorCheckResult(id: .androidDeviceGrpc, verdict: self.grpc(grpc)))
        } else {
            checks.append(.skipped(.androidDeviceGrpc, facts.isPhysical ? "a physical device has no emulator gRPC endpoint" : "not an emulator"))
        }
        if let uiAutomation = facts.uiAutomation {
            checks.append(DoctorCheckResult(id: .androidDeviceUiAutomation, verdict: self.uiAutomation(uiAutomation)))
        } else {
            checks.append(.skipped(.androidDeviceUiAutomation, "could not read the accessibility settings"))
        }
        if let helper = facts.helper {
            checks.append(DoctorCheckResult(id: .androidDeviceHelper, verdict: self.helper(helper)))
        } else if facts.uiAutomation?.offsiderHelperPids.isEmpty == false {
            checks.append(.skipped(.androidDeviceHelper, "an Offsider helper is already running"))
        } else {
            checks.append(.skipped(.androidDeviceHelper, "requires android-device.uiautomation"))
        }
        checks.append(DoctorCheckResult(id: .androidDeviceMetroReverse, verdict: metroReverse(facts.reverses, offsider: facts.offsiderReverses)))
        if let webView = facts.webViewVersion {
            checks.append(DoctorCheckResult(id: .androidDeviceWebView, verdict: self.webView(webView)))
        } else {
            checks.append(.skipped(.androidDeviceWebView, "could not read the WebView version"))
        }
        let phoneChecks: [(DoctorCheckID, String?, (String) -> Verdict)] = [
            (.androidDeviceAdbExpiry, facts.adbAuthorisationTimeout, adbAuthorisation),
            (.androidDeviceSystemUpdates, facts.automaticUpdatesDisabled, systemUpdates),
        ]
        for (id, setting, rule) in phoneChecks {
            if !facts.isPhysical {
                checks.append(.skipped(id, "applies to phones only"))
            } else if let setting {
                checks.append(DoctorCheckResult(id: id, verdict: rule(setting)))
            } else {
                checks.append(.skipped(id, "could not read the setting"))
            }
        }
        return checks
    }

    /// The host check that stops device checks, if any.
    public static func hostBlocker(_ facts: AndroidHostFacts) -> DoctorCheckID? {
        guard case .found = facts.sdk else { return .androidSDK }
        guard case .answering? = facts.server else { return .androidAdbServer }
        return nil
    }

    public static func summary(_ facts: AndroidHostFacts, device: AndroidDeviceFacts?) -> AndroidSummary? {
        guard case .found(let root, let source, let adbPath) = facts.sdk else { return nil }
        var adbVersion: String?
        if case .version(let version, _)? = facts.adb { adbVersion = version }
        var endpoint: String?
        var serverVersion: Int?
        switch facts.server {
        case .answering(let answering, let version)?:
            endpoint = answering
            serverVersion = version
        case .notRunning(let address)?, .noAnswer(let address, _)?:
            endpoint = address
        case .badSetting?, nil:
            break
        }
        let rows = (facts.devices ?? []).map { row -> AndroidDeviceRow in
            guard let device, row.serial == device.serial else { return row }
            let state: String
            switch device.state {
            case .booted: state = "Booted"
            case .booting: state = "Booting"
            case .bootPINPrompt: state = "Waiting for PIN"
            default: state = row.state
            }
            return AndroidDeviceRow(serial: row.serial, kind: row.kind, state: state, avd: device.avdName ?? row.avd, apiLevel: device.apiLevel ?? row.apiLevel)
        }
        return AndroidSummary(
            sdkRoot: root,
            sdkSource: source,
            adbPath: adbPath,
            adbVersion: adbVersion,
            adbServer: endpoint,
            adbServerVersion: serverVersion,
            emulatorRevision: facts.emulatorRevision,
            devices: rows
        )
    }
}
