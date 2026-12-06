import CoreGraphics
import Foundation
import OffsiderAndroid
import OffsiderCore
import OffsiderIOSDevice

/// `doctor --unattended`: whether this Mac and its allowed devices can run for the window with nobody at it. It reads, never changes, and ends with what a person runs before leaving.
extension Doctor {
    /// What the preflight reads from outside; tests bind fakes.
    struct UnattendedSources: Sendable {
        var console: @Sendable () -> UnattendedFacts.Console
        var power: @Sendable () async -> UnattendedFacts.Power?
        var keychainLocked: @Sendable () -> Bool?
        var seals: @Sendable () -> [UnattendedFacts.Seal]
        var logins: @Sendable () -> [(app: String, name: String, confirm: Bool, always: Bool, phones: Bool)]
        var guards: @Sendable () -> [UnattendedFacts.Guard]
        var settings: @Sendable () -> [UnattendedHarness.File]
        var device: @Sendable (DeviceAllowance, PhysicalDevicePolicy) async -> UnattendedFacts.Device
        var environment: [String: String]
        /// Checks another part of Offsider adds to the preflight; each must be listed in `DoctorCheckID.unattendedPreflight`.
        var extra: @Sendable () async -> [DoctorCheckResult] = { [] }

        static func live(host: AndroidHost) -> UnattendedSources {
            UnattendedSources(
                console: liveConsole,
                power: livePower,
                keychainLocked: { KeychainAccess.isLocked() },
                seals: liveSeals,
                logins: liveLogins,
                guards: liveGuards,
                settings: { liveSettings(home: Init.homeDirectoryPath()) },
                device: { await liveDevice($0, policy: $1, host: host) },
                environment: ProcessInfo.processInfo.environment
            )
        }
    }

    @TaskLocal static var unattendedSources: UnattendedSources?

    /// The host's own checks (simulators, Device Hub, the install rules), then the window's.
    func unattendedReport(host: AndroidHost, window: TimeInterval, now: Date = Date()) async -> DoctorReport {
        let base = await makeReport(host: host)
        let sources = Self.unattendedSources ?? .live(host: host)
        let facts = await Self.unattendedFacts(sources, window: window, now: now)
        let outcome = UnattendedRules.outcome(facts)
        let extra = await sources.extra().filter(\.id.isUnattendedPreflight)
        let report = DoctorReport(
            offsiderVersion: base.offsiderVersion, udid: base.udid, device: base.device, xcode: base.xcode, booted: base.booted, android: base.android,
            checks: base.checks + outcome.checks + extra, fixes: base.fixes, host: base.host, policy: base.policy,
            beforeYouLeave: UnattendedRules.beforeYouLeave(outcome.steps, hostChecks: base.checks)
        )
        return report
    }

    static func unattendedFacts(_ sources: UnattendedSources, window: TimeInterval, now: Date, policy: PhysicalDevicePolicy = DevicePolicyGate.current.policy()) async -> UnattendedFacts {
        let entries = policy.list.entries
        var devices: [UnattendedFacts.Device] = []
        for entry in entries {
            devices.append(await sources.device(entry, policy))
        }
        let phones = policy.list.entries.filter { $0.platform == .android && !policy.drivesWhole($0) }
        let logins = sources.logins().compactMap { login -> UnattendedFacts.LoginAsk? in
            if login.always { return UnattendedFacts.LoginAsk(app: login.app, name: login.name, always: true, phones: []) }
            guard login.confirm, login.phones else { return nil }
            let reached = phones.filter { $0.apps.isEmpty || $0.apps.contains(login.app) || $0.allowsWholeDevice }.map { AccessStatusScreen.name($0) }
            return reached.isEmpty ? nil : UnattendedFacts.LoginAsk(app: login.app, name: login.name, always: false, phones: reached)
        }
        return UnattendedFacts(
            window: window, now: now, console: sources.console(), power: await sources.power(), keychainLocked: sources.keychainLocked(), seals: sources.seals(),
            logins: logins, devices: devices, waitLock: sources.environment["OFFSIDER_WAIT_LOCK"], unattended: sources.environment[UnattendedMode.variable],
            guards: sources.guards(), harness: UnattendedHarness.read(sources.settings())
        )
    }

    /// `Before you leave`, then each command on its own line; nothing when there is nothing to run.
    static func unattendedSteps(_ steps: [String]) -> String {
        guard !steps.isEmpty else { return "Nothing to run before you leave.\n" }
        return "Before you leave, run or apply:\n" + steps.map { "  \($0)\n" }.joined()
    }

    // MARK: Live readers

    private static func liveConsole() -> UnattendedFacts.Console {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .none }
        return (session[kCGSessionOnConsoleKey as String] as? Bool) == true ? .onConsole : .offConsole
    }

    private static func livePower() async -> UnattendedFacts.Power? {
        guard let settings = try? await ProcessCapture.run(executable: "/usr/bin/pmset", arguments: ["-g"], timeout: 5),
              let assertions = try? await ProcessCapture.run(executable: "/usr/bin/pmset", arguments: ["-g", "assertions"], timeout: 5) else { return nil }
        return UnattendedPower.parse(settings: settings.stdout, assertions: assertions.stdout)
    }

    /// Attribute reads only, which a locked Keychain still answers without a prompt.
    private static func liveSeals() -> [UnattendedFacts.Seal] {
        func problem(_ read: () throws -> Void) -> String? {
            do {
                try read()
                return nil
            } catch {
                return SealReading.detail(of: error)
            }
        }
        return [
            UnattendedFacts.Seal(name: "device allow-list", problem: problem { _ = try KeychainDeviceAllowListSeal().storedDigest() }),
            UnattendedFacts.Seal(name: "app guard", problem: problem { _ = try KeychainGuardSeal().stored() }),
        ]
    }

    /// From the items' attributes, so no password is decrypted.
    private static func liveLogins() -> [(app: String, name: String, confirm: Bool, always: Bool, phones: Bool)] {
        let store = KeychainLoginCredentialStore()
        guard let groups = try? store.groups() else { return [] }
        return groups.flatMap { group in
            ((try? store.entries(app: group.canonical)) ?? []).map { entry in
                let context = entry.context
                return (group.canonical, LoginCredential.displayKey(entry.key), context.confirm, context.confirmAlways, context.devices == .any)
            }
        }
    }

    private static func liveGuards() -> [UnattendedFacts.Guard] {
        let loaded = GuardSources.load(from: FileManager.default.currentDirectoryPath, store: GuardSources.store(), seal: KeychainGuardSeal())
        if let problem = loaded.problem { return [UnattendedFacts.Guard(app: problem, state: "broken")] }
        return loaded.apps.map { app in
            let state = loaded.set(for: app).state
            if state == .changed, loaded.sealUnreadable != nil { return UnattendedFacts.Guard(app: app, state: "unreadable") }
            switch state {
            case .ready: return UnattendedFacts.Guard(app: app, state: "ready")
            case .changed: return UnattendedFacts.Guard(app: app, state: "changed")
            default: return UnattendedFacts.Guard(app: app, state: "unapproved")
            }
        }.filter { $0.state != "unapproved" || loaded.file?.config.apps.contains($0.app) == true }
    }

    /// Claude Code's user and project settings, as `install.deny-rules` finds them, then its managed settings; only the keys `UnattendedHarness` reads are looked at.
    static func liveSettings(home: String, directory: String = FileManager.default.currentDirectoryPath, managed: String = ManagedHarness.claudeFile) -> [UnattendedHarness.File] {
        let claude = PlanBlockingRules.files(home: home, directory: directory, gitEntry: Init.gitEntry).filter { $0.source == .claudeSettings }.map(\.path)
        let user = ((home + "/.claude/settings.json") as NSString).standardizingPath
        var seen = Set<String>()
        return (claude + [managed]).compactMap { path in
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard seen.insert(resolved).inserted, let data = UntrustedRead.contents(atPath: resolved, maxBytes: AgentPermissionRules.maxFileBytes) else { return nil }
            let scope: UnattendedHarness.Scope = path == managed ? .managed : path == user ? .user : .project
            return UnattendedHarness.File(shown: TerminalText.homePath(path, home: home), data: data, scope: scope)
        }
    }

    /// The allowance from the list, the link from adb's or devicectl's device list, and the device's own probe when it is connected and allowed.
    @MainActor
    private static func liveDevice(_ entry: DeviceAllowance, policy: PhysicalDevicePolicy, host: AndroidHost) async -> UnattendedFacts.Device {
        var device = UnattendedFacts.Device(
            name: AccessStatusScreen.name(entry), key: entry.key, platform: entry.platform, testDevice: policy.drivesWhole(entry), expires: entry.expires, link: .unknown
        )
        if case .refused(let refusal) = policy.decision(platform: entry.platform, key: entry.key) {
            device.refusal = refusal.code
            return device
        }
        let audit = DoctorPolicy(platform: entry.platform, key: entry.key, decision: .allowed(entry), managed: policy.managed.present)
        switch entry.platform {
        case .android:
            // With no usable adb server nothing is listed, which is not the same as unplugged.
            guard AndroidDoctorRules.hostBlocker(await AndroidDoctorProbe(host: host).run(deviceID: nil).host) == nil else { return device }
            guard await AndroidPhoneListing.isListedPhone(serial: entry.key, host: host) else {
                device.link = .absent
                return device
            }
            device.link = .usb
            noteAudit(audit, target: (.android, entry.key), audit: CommandScope.current.audit)
            let facts = await AndroidDoctorProbe(host: host).run(deviceID: entry.key)
            let phone = facts.device.map { withUnlockCode($0, store: KeychainUnlockCodeStore(), ledger: UnlockAttemptLedger()) }
            let wanted: Set<DoctorCheckID> = [.androidDeviceState, .androidDeviceScreen, .androidDeviceLock, .androidDeviceStayAwake, .androidDeviceAdbExpiry, .androidDeviceSystemUpdates]
            device.live = AndroidDoctorRules.deviceChecks(phone, hostBlocker: AndroidDoctorRules.hostBlocker(facts.host)).filter { wanted.contains($0.id) }
                + (phone.flatMap(AndroidDoctorRules.battery).map { [$0] } ?? [])
        case .ios:
            noteAudit(audit, target: (.ios, entry.key), audit: CommandScope.current.audit)
            let result = await IOSDeviceDoctorProbe(host: .cli(), allowance: entry).run(udid: entry.key)
            guard let row = result.facts.row else {
                device.link = .absent
                return device
            }
            device.link = row.isWired ? .usb : .wifi
            device.profileExpiry = result.facts.runnerProfileExpiry
            let wanted: Set<DoctorCheckID> = [.iosDeviceLockState, .iosDeviceDeveloperMode, .iosDevicePairing, .iosDeviceRunnerTrust]
            device.live = IOSDeviceDoctorRules.checks(result.facts).filter { wanted.contains($0.id) }
        }
        return device
    }
}
