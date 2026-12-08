import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore
import OffsiderIOSDevice

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check the host and, with --device, a simulator, Android emulator or USB phone for problems that stop Offsider input or screen reads."
    )

    @OptionGroup
    var deviceOption: OptionalDeviceOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    @Flag(name: .customLong("fix"), help: "Apply safe, repeatable fixes, then check again.")
    var fix = false

    @Flag(name: .customLong("unattended"), help: "Check that this Mac, every allowed device (or only each --device) and this session's leases can run with nobody at the Mac, then print what a person runs before leaving. Reads only.")
    var unattended = false

    @Option(name: .customLong("for"), help: ArgumentHelp("With --unattended, how long the run lasts: 30m, 8h or 2d (default 8h, at most 7d).", valueName: "duration"))
    var window: String?

    func validate() throws {
        if window != nil, !unattended { throw ValidationError("--for needs --unattended.") }
        if !unattended, deviceOption.explicitIDs.count > 1 { throw ValidationError("doctor checks one device at a time; pass --device once, or add --unattended to check several.") }
        if unattended, fix { throw ValidationError("--unattended only reads; leave out --fix.") }
        if let window, UnattendedWindow.parse(window) == nil { throw ValidationError("--for takes 10m to 7d, such as 30m, 8h or 2d.") }
    }

    func run() async throws {
        if unattended {
            let seconds = window.flatMap(UnattendedWindow.parse) ?? UnattendedWindow.defaultSeconds
            let report = await Console.current.progress("Checking for an unattended run") { await unattendedReport(host: .cli(), window: seconds) }
            try Self.write(report, json: json)
            if report.exitCode != .success { throw ExitCode(report.exitCode.rawValue) }
            return
        }
        let label = deviceOption.id.map { "Checking \($0)" } ?? "Checking this Mac"
        let report = await Console.current.progress(label) { await makeReport(host: .cli()) }
        try Self.write(report, json: json)
        if report.exitCode != .success {
            throw ExitCode(report.exitCode.rawValue)
        }
    }

    /// The policy gate runs before any probe, so a refused device gets no adb server and no device read.
    /// `--unattended` runs the host's checks, even with `OFFSIDER_DEVICE` set.
    var targetID: String? { unattended ? nil : deviceOption.id }

    func makeReport(host: AndroidHost) async -> DoctorReport {
        var report: DoctorReport
        var target: (platform: DevicePlatform, key: String)?
        if let id = targetID {
            target = await Self.physicalTarget(
                id,
                isListedPhone: { await AndroidPhoneListing.isListedPhone(serial: $0, host: host) },
                isDefinedAVD: { AndroidPhoneListing.isDefinedAVD(name: $0, host: host) }
            )
        }
        let policy = target.map { target in
            DoctorPolicy(
                platform: target.platform, key: target.key,
                decision: Self.decision(platform: target.platform, key: target.key, fromEnvironment: deviceOption.source == .environment),
                managed: DevicePolicyGate.current.policy().managed.present
            )
        }
        if let target, let policy { Self.noteAudit(policy, target: target, fromEnvironment: deviceOption.source == .environment) }
        if let target, let policy, !policy.allowed {
            report = Self.policyReport(policy, target: target, source: deviceOption.source)
        } else if let id = targetID, case .androidSerial(let port) = DeviceIDClassifier.classify(id),
                  let refused = await Self.emulatorSerialReport("emulator-\(port)", source: deviceOption.source, isUSBRow: { try await Self.liveUSBRow($0, host: host) }) {
            report = refused
        } else if let id = targetID, case .iosDevice(let udid) = DeviceIDClassifier.classify(id) {
            report = await iosDeviceReport(udid)
        } else if let id = targetID, DeviceIDClassifier.classify(id).platform == .android {
            report = await androidReport(id, host: host)
        } else {
            report = await hostAndSimulatorReport(host: host)
        }
        if let policy, policy.allowed {
            report = Self.withPolicy(report, policy)
        }
        return Self.withHost(report, HostProbe.live.facts())
    }

    /// Xcode, simulator and HID checks, then Android host checks (skipped when no SDK is installed).
    private func hostAndSimulatorReport(host: AndroidHost) async -> DoctorReport {
        let udid = targetID.map(Self.canonicalUDID)
        let runner = DoctorRunner(
            udid: udid,
            environment: ProcessInfo.processInfo.environment,
            logger: OffsiderLogger()
        )
        let android = AndroidDoctorProbe(host: host)
        async let screenReader = Self.screenReaderCheck(udid: udid)
        var result = await runner.run()
        var facts = await android.run(deviceID: nil).host
        var fixes: [DoctorFixResult] = []
        if fix {
            fixes = await DoctorFixes.apply(after: result, udid: udid)
            // A named simulator needs no adb server, so only a host-wide fix starts one.
            if udid == nil, case .found = facts.sdk {
                fixes.append(await android.startAdbServerIfAbsent())
            }
            result = await runner.run()
            facts = await android.run(deviceID: nil).host
        }
        let device = udid.map { udid in
            DoctorDevice(id: udid, platform: "ios", name: result.booted.first { $0.udid == udid }?.name, kind: "simulator", source: deviceOption.source?.rawValue)
        }
        var deviceChecks: [DoctorCheckResult] = []
        if let udid {
            deviceChecks = [Self.leaseCheck(platform: .ios, key: udid.uppercased(), lockID: udid)] + Self.recordingCheck(platform: .ios, lockID: udid) + (await screenReader)
        }
        return DoctorReport(
            offsiderVersion: VERSION,
            udid: udid,
            device: device,
            xcode: result.xcode,
            booted: result.booted,
            android: AndroidDoctorRules.summary(facts, device: nil),
            checks: result.checks + AndroidDoctorRules.hostChecks(facts, deviceNamed: false) + deviceChecks,
            fixes: fixes
        )
    }

    /// Android host and device checks only: Xcode and simulator state cannot affect an Android session.
    private func androidReport(_ id: String, host: AndroidHost) async -> DoctorReport {
        let probe = AndroidDoctorProbe(host: host)
        var facts = await probe.run(deviceID: id)
        var fixes: [DoctorFixResult] = []
        if fix {
            fixes = [await probe.startAdbServerIfAbsent()]
            facts = await probe.run(deviceID: id)
        }
        facts.device = facts.device.map { Self.withUnlockCode($0, store: KeychainUnlockCodeStore(), ledger: UnlockAttemptLedger()) }
        let serial = facts.device?.serial ?? id
        let readerNote = await AndroidBackend.screenReaderNote(host: host, serial: serial)
        let kind: String? = facts.device.flatMap { device in
            device.isPhysical ? "physical" : device.serial.map { DeviceIDClassifier.classify($0).platform == .android ? "emulator" : "other" }
        }
        return DoctorReport(
            offsiderVersion: VERSION,
            udid: nil,
            device: DoctorDevice(
                id: serial, platform: "android", name: facts.device?.avdName ?? facts.device?.model, kind: kind,
                source: deviceOption.source?.rawValue, lock: facts.device?.lockReport
            ),
            xcode: XcodeSummary(developerDir: nil, version: nil, build: nil, coreSimulator: nil),
            booted: [],
            android: AndroidDoctorRules.summary(facts.host, device: facts.device),
            checks: AndroidDoctorRules.hostChecks(facts.host, deviceNamed: true)
                + AndroidDoctorRules.deviceChecks(facts.device, hostBlocker: AndroidDoctorRules.hostBlocker(facts.host))
                + [Self.leaseCheck(platform: .android, key: Self.leaseKey(facts.device, id: id), lockID: serial)]
                + Self.recordingCheck(platform: .android, lockID: serial)
                + Self.talkBackCheck(serial: serial, enabledServices: facts.device?.uiAutomation?.enabledServices ?? [], note: readerNote),
            fixes: fixes
        )
    }

    /// Host checks for a physical iPhone or iPad; simulator and Android state cannot affect it.
    @MainActor
    private func iosDeviceReport(_ udid: String) async -> DoctorReport {
        var allowance: DeviceAllowance?
        if case .allowed(let entry) = DevicePolicyGate.current.decision(platform: .ios, key: udid.uppercased()) { allowance = entry }
        let probe = IOSDeviceDoctorProbe(host: .cli(), allowance: allowance)
        var result = await probe.run(udid: udid)
        var fixes: [DoctorFixResult] = []
        if fix {
            fixes = [await probe.mountDDI(udid: udid, facts: result.facts)]
            result = await probe.run(udid: udid)
        }
        return DoctorReport(
            offsiderVersion: VERSION,
            udid: nil,
            device: DoctorDevice(id: udid, platform: "ios", name: result.facts.row?.label, kind: "physical", source: deviceOption.source?.rawValue),
            xcode: XcodeSummary(developerDir: result.xcode?.developerDirectory, version: result.xcode?.version, build: result.xcode?.build, coreSimulator: nil),
            booted: [],
            android: nil,
            checks: IOSDeviceDoctorRules.checks(result.facts) + [Self.leaseCheck(platform: .ios, key: udid.uppercased(), lockID: udid)] + Self.recordingCheck(platform: .ios, lockID: udid),
            fixes: fixes
        )
    }

    /// `doctor --device` on a physical device reads it, or is refused, so it leaves an audit record like any other command.
    static func noteAudit(
        _ policy: DoctorPolicy, target: (platform: DevicePlatform, key: String), fromEnvironment: Bool = false, gate: DevicePolicyGate = .current,
        audit: CommandAudit = CommandScope.current.audit
    ) {
        let current = gate.policy()
        let whole = current.list.entry(platform: target.platform, key: target.key).map(current.drivesWhole) ?? false
        if let refusal = policy.refusal {
            var named = true
            if fromEnvironment, case .allowed = gate.decision(platform: target.platform, key: target.key) { named = false }
            audit.noteRefusal(platform: target.platform, key: target.key, code: named ? refusal : SessionAudit.notNamed, testDevice: whole, managed: policy.managed)
        } else {
            audit.note(platform: target.platform, key: target.key, testDevice: whole, managed: policy.managed)
        }
    }

    /// The trail `doctor` checks; tests point it at a temporary home.
    @TaskLocal static var auditTrail: @Sendable () -> AuditTrail = { .live }

    static func auditChecks() -> [DoctorCheckResult] {
        let trail = auditTrail()
        return AuditDoctorRules.checks(file: trail.fileState(), chain: trail.verify())
    }

    /// Host facts and checks join every report, after its own checks.
    static func withHost(_ report: DoctorReport, _ host: HostFacts) -> DoctorReport {
        DoctorReport(
            offsiderVersion: report.offsiderVersion, udid: report.udid, device: report.device, xcode: report.xcode, booted: report.booted,
            android: report.android, checks: report.checks + HostDoctorRules.checks(host) + auditChecks() + [BundleIntegrity.doctorCheck(), Init.doctorCheck(), DoctorCheckResult(id: .installRules, verdict: Init.rulesDoctorVerdict()), Init.hookDoctorCheck(), Init.denyRulesDoctorCheck()] + Self.managedChecks(), fixes: report.fixes, host: host, policy: report.policy
        )
    }

    /// `managed.policy` reads the forced keys alone, never the allow-list or the Keychain; `harness.managed` reads the agents' managed settings.
    static func managedChecks(harness: ManagedHarness.Probe = .live(home: Init.homeDirectoryPath())) -> [DoctorCheckResult] {
        [
            DoctorCheckResult(id: .managedPolicy, verdict: ManagedDevicePolicy.read(from: ManagedGate.source).doctorVerdict),
            DoctorCheckResult(id: .harnessManaged, verdict: ManagedHarness.read(harness).doctorVerdict),
        ]
    }

    /// A physical device's platform and stable key: any iPhone or iPad UDID, and any Android name that is not an AVD on this Mac, even when no adb server answers. Only the host-side device list and AVD folder are read.
    static func physicalTarget(
        _ id: String,
        isListedPhone: (String) async -> Bool,
        isDefinedAVD: (String) -> Bool
    ) async -> (platform: DevicePlatform, key: String)? {
        switch DeviceIDClassifier.classify(id) {
        case .iosDevice(let udid): return (.ios, udid.uppercased())
        case .androidName(let name):
            if await isListedPhone(name) { return (.android, name) }
            return isDefinedAVD(name) ? nil : (.android, name)
        default: return nil
        }
    }

    /// The router's check for an `emulator-N` serial: a USB row, or a device list that cannot be read, fails `device.policy` and no device check runs.
    static func emulatorSerialReport(_ serial: String, source: DeviceSource?, isUSBRow: (String) async throws -> Bool) async -> DoctorReport? {
        do {
            try await DeviceRouter.requireEmulator(serial, isUSBRow: isUSBRow)
            return nil
        } catch let setup where setup is PlatformUnavailable || setup is AndroidError {
            // No SDK or no usable adb server: the Android checks report it, and no device probe runs without one.
            return nil
        } catch {
            let payload = ErrorReporter.payload(for: error)
            return DoctorReport(
                offsiderVersion: VERSION,
                udid: nil,
                device: DoctorDevice(id: serial, platform: "android", name: nil, kind: nil, source: source?.rawValue),
                xcode: XcodeSummary(developerDir: nil, version: nil, build: nil, coreSimulator: nil),
                booted: [],
                checks: [DoctorCheckResult(id: .devicePolicy, status: .fail, detail: OffsiderCommand.message(for: error), hint: payload.hint)]
            )
        }
    }

    @MainActor
    private static func liveUSBRow(_ serial: String, host: AndroidHost) async throws -> Bool {
        let backend = AndroidBackend.make(logger: OffsiderLogger(), host: host)
        do {
            let usb = try await backend.isUSBRow(serial: serial)
            await backend.close()
            return usb
        } catch {
            await backend.close()
            throw error
        }
    }

    /// The gate's decision, with a device named only by `OFFSIDER_DEVICE` refused as the router refuses it.
    static func decision(platform: DevicePlatform, key: String, fromEnvironment: Bool) -> DeviceDecision {
        let decision = DevicePolicyGate.current.decision(platform: platform, key: key)
        guard fromEnvironment, case .allowed = decision else { return decision }
        return .refused(.notAllowed)
    }

    /// One failing `device.policy` check and nothing else: no device probe runs, and `--fix` touches nothing.
    static func policyReport(_ policy: DoctorPolicy, target: (platform: DevicePlatform, key: String), source: DeviceSource?) -> DoctorReport {
        var check = policy.check
        if source == .environment, policy.refusal == "not_allowed" {
            check = DoctorCheckResult(
                id: .devicePolicy, status: .fail,
                detail: "\(target.key) is a physical device named only by OFFSIDER_DEVICE; a physical device must be named with --device, and no device checks ran",
                hint: "offsider doctor --device \(target.key)"
            )
        }
        return DoctorReport(
            offsiderVersion: VERSION,
            udid: nil,
            device: DoctorDevice(id: target.key, platform: target.platform.rawValue, name: nil, kind: "physical", source: source?.rawValue),
            xcode: XcodeSummary(developerDir: nil, version: nil, build: nil, coreSimulator: nil),
            booted: [],
            checks: [check],
            policy: policy
        )
    }

    static func withPolicy(_ report: DoctorReport, _ policy: DoctorPolicy) -> DoctorReport {
        DoctorReport(
            offsiderVersion: report.offsiderVersion, udid: report.udid, device: report.device, xcode: report.xcode, booted: report.booted,
            android: report.android, checks: [policy.check] + report.checks, fixes: report.fixes, host: report.host, policy: policy
        )
    }

    /// An emulator's lease is kept under its AVD name, a phone's under its serial.
    static func leaseKey(_ facts: AndroidDeviceFacts?, id: String) -> String {
        guard let facts else { return StableDeviceKey.of(id: id)?.key ?? id }
        return facts.isPhysical ? (facts.serial ?? id) : (facts.avdName ?? facts.serial ?? id)
    }

    static func leaseCheck(
        platform: DevicePlatform, key: String, lockID: String,
        store: DeviceLeaseStore = DeviceLeaseStore(),
        sessionLabel: String? = DeviceLeaseRules.sessionLabel(environment: ProcessInfo.processInfo.environment),
        processes: ProcessTable = .live,
        selfPID: Int32 = getpid(),
        now: Date = Date(),
        holder: (DeviceLockKey) -> DeviceLockHolder? = { DeviceLock.currentHolder($0) }
    ) -> DoctorCheckResult {
        let verdict = DeviceLeaseRules.lease(
            store.lease(platform: platform, key: key, now: now), device: key, sessionLabel: sessionLabel,
            ancestors: ProcessAncestry.ancestors(of: selfPID, in: processes), processes: processes,
            holder: holder(DeviceLockKey(platform: platform, id: lockID))
        )
        return DoctorCheckResult(id: .deviceLease, verdict: verdict)
    }

    /// `device.recording`, only while one runs, as it holds back `login`, `wake --unlock` and `type --stdin` on a password screen.
    static func recordingCheck(
        platform: DevicePlatform, lockID: String, root: String = OffsiderPrivateDirectory.root,
        recorders: (DeviceLockKey, String) -> [Int32] = { RecordingMarker.pids($0, root: $1) }
    ) -> [DoctorCheckResult] {
        let key = DeviceLockKey(platform: platform, id: lockID)
        guard RecordingMarker.isLive(key, root: root) else { return [] }
        let pids = recorders(key, root).map(String.init).joined(separator: " and ")
        return [DoctorCheckResult(
            id: .deviceRecording, status: .warn,
            detail: "A recording is running\(pids.isEmpty ? "" : " (pid \(pids))"). Logins and typed passwords wait until it stops.",
            hint: "offsider session stop --device \(lockID)"
        )]
    }

    /// `device.screen-reader`, only while one is on for a simulator, as apps then show what they show a screen reader user; one that is off cannot be read, so its record speaks.
    static func screenReaderCheck(
        udid: String?,
        recorded: @Sendable (String) -> Bool = { ScreenReaderRecordStore.privateStore(create: false)?.load(udid: $0) != nil },
        read: @Sendable (String) async -> Bool? = { try? await SimulatorScreenReaders.live(udid: $0, timeout: 5).setting().enabled }
    ) async -> [DoctorCheckResult] {
        guard let udid else { return [] }
        let record = recorded(udid)
        let live = await read(udid)
        guard live ?? record else { return [] }
        let undo = "Offsider \(record ? "turned it on, so `session stop` turns it off" : "did not turn it on, so `session stop` leaves it")."
        return [DoctorCheckResult(
            id: .deviceScreenReader, status: .warn,
            detail: live == true ? "Apps are told VoiceOver is on. \(undo)" : "Offsider turned VoiceOver on for apps and has not turned it off. It could not be read now.",
            hint: live == true ? "offsider screen-reader off --device \(udid)" : "offsider session stop --device \(udid)"
        )]
    }

    /// `device.screen-reader` on Android, only while TalkBack is enabled, from the list doctor already read. `note` is nil when Offsider was never told of it, true when it turned it on, false when a person had.
    static func talkBackCheck(serial: String, enabledServices: [String], note: Bool?) -> [DoctorCheckResult] {
        guard enabledServices.contains(where: AndroidBackend.screenReaderComponents.contains) else { return [] }
        let detail: String
        switch note {
        case true?: detail = "TalkBack is on, so apps show what they show a screen reader user. Offsider turned it on, so `session stop` turns it off."
        case false?: detail = "TalkBack is on, so apps show what they show a screen reader user. Offsider did not turn it on, so `session stop` leaves it."
        case nil: detail = "TalkBack is on, and Offsider did not turn it on, so `session stop` leaves it and an emulator's taps only select. Run `offsider screen-reader on --device \(serial)` once and Offsider's input reaches the app as usual."
        }
        return [DoctorCheckResult(id: .deviceScreenReader, status: .warn, detail: detail, hint: "offsider screen-reader off --device \(serial)")]
    }

    /// The Keychain is read (attributes only) only for a device with a credential; an emulator's code is saved under its AVD name.
    static func withUnlockCode(_ facts: AndroidDeviceFacts, store: any UnlockCodeStoring, ledger: UnlockAttemptLedger) -> AndroidDeviceFacts {
        guard facts.awake?.hasCredential == true else { return facts }
        let key = facts.unlockCodeKey
        let attempt = ledger.lastAttempt(key)
        var facts = facts
        // A Keychain that cannot be read must not hide a code known to be wrong, nor pass for no code saved.
        do {
            facts.unlockCode = UnlockCodeFact(saved: try store.hasCode(for: key), lastAttempt: attempt)
        } catch {
            facts.unlockCode = UnlockCodeFact(saved: attempt != nil, lastAttempt: attempt, unreadable: (error as? KeychainFailure)?.detail ?? OffsiderCommand.message(for: error))
        }
        return facts
    }

    private static func canonicalUDID(_ raw: String) -> String {
        if case .iosSimulator(let udid) = DeviceIDClassifier.classify(raw) {
            return udid
        }
        return raw
    }

    /// `JSONEncoder` escapes C0 only, so every other hazard is escaped after; `untrusted` names the text a device or adb reported.
    static func jsonText(_ report: DoctorReport) throws -> String {
        var paths = ["checks[].detail"]
        if report.device?.name != nil { paths.append("device.name") }
        if !report.booted.isEmpty { paths.append("booted[].name") }
        let encoded = String(decoding: try report.jsonData(), as: UTF8.self)
        return UntrustedPaths.appending(report.checks.isEmpty ? Array(paths.dropFirst()) : paths, to: TerminalText.escapingJSONHazards(encoded))
    }

    /// An agent's text, also stderr's under --json; a person's checklist and next step otherwise.
    static func write(_ report: DoctorReport, json: Bool, console: Console = .current) throws {
        let agent = DoctorRenderer.render(report) + (report.nextStep.map { "\($0)\n" } ?? "") + (report.beforeYouLeave.map(unattendedSteps) ?? "")
        if json {
            console.data(agent, to: .err)
            console.data(try Self.jsonText(report) + "\n")
        } else if console.out.profile == .person {
            let next = console.err.profile == .person ? report.nextCommand : nil
            console.data(DoctorRenderer.person(report, canvas: console.out.canvas) + (next == nil ? "" : "\n") + (report.beforeYouLeave.map(unattendedSteps) ?? ""))
            if let next { console.notice(.next(next)) }
        } else {
            console.data(agent)
        }
    }
}
