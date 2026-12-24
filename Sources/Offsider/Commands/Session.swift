import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore
import OffsiderIOSDevice

struct SessionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "Show or stop the background sessions that keep devices quick to drive.",
        discussion: """
        An iPhone or iPad can have two: the XCUITest runner that reads its screen, and the session broker that holds its screen stream \
        and HID input. Each stops by itself after 300 idle seconds (OFFSIDER_IOS_RUNNER_IDLE, OFFSIDER_IOS_SESSION_IDLE). \
        An Android emulator keeps its UiAutomation helper warm, which holds the device's UiAutomation slot until it stops \
        by itself after 60 idle seconds (OFFSIDER_ANDROID_SESSION_IDLE; OFFSIDER_ANDROID_SESSION=off keeps none). \
        A simulator keeps its input session warm, which stops by itself after 60 idle seconds \
        (OFFSIDER_SIMULATOR_SESSION_IDLE; OFFSIDER_SIMULATOR_SESSION=off opens one per command). \
        --session-idle <seconds> on any command sets the three session idle times in place of their variables; \
        a phone in personal use takes no more than the default, from the option or a variable. \
        A USB Android phone keeps each adb reverse rn open set for Metro until stop removes it; stop leaves every other reverse alone. \
        stop also resets a USB foldable phone's posture override that `posture` set, while it is still the one set, \
        and turns off airplane mode only where `offsider airplane on` turned it on; without --device, only on \
        phones still allowed. It turns off a screen reader (a simulator's VoiceOver setting, or TalkBack on Android) only where `offsider screen-reader on` turned it on. status lists what is recorded for these, sending the phone nothing, so a row can be out of date. \
        What stop leaves is named with the command that clears it, and a removal that fails exits non-zero.
        """,
        subcommands: [SessionStatus.self, SessionStop.self]
    )
}

struct SessionStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "List each device's runner and session broker, and what is recorded on a phone, without starting either."
    )

    @Option(name: .customLong("device"), help: ArgumentHelp("Only this device's sessions.", valueName: "id"))
    var device: String?

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout instead of text.")
    var json = false

    @MainActor
    func run() async throws {
        let console = Console.current
        let rows = await console.progress("Checking sessions") {
            let runners = RunnerSessions.records(device: device).map { RunnerSessionRow(record: $0, alive: XcodebuildProcesses().isRunning($0)) }
            let manager = DeviceSessions.manager()
            var brokers: [DeviceSessionStatus] = []
            for record in DeviceSessions.records(device: device) {
                brokers.append(await manager.status(of: record))
            }
            let helpers = await AndroidWarmHelpers.statuses(for: device)
            let inputs = await SimulatorInputSessions.statuses(device: device).map(\.status)
            let recorded = AndroidBackend.recordedPhoneState(host: .cli(), serial: device?.trimmingCharacters(in: .whitespaces))
            let readers = SimulatorScreenReaders.recorded(device: device)
            return DeviceSessionRow.rows(runners: runners, brokers: brokers, helpers: helpers, inputs: inputs, recorded: recorded, readers: readers)
        }
        if json {
            console.data(DeviceSessionRow.json(rows))
            return
        }
        console.show(Page([.person(DevicePersonView.sessions(rows)), .agent(DeviceSessionRow.text(rows))]))
    }
}

struct SessionStop: AsyncParsableCommand, DeclaresEffect {
    /// The named device's recording, stopped and saved; a person's recording on another device is never touched.
    @MainActor
    private static func stopRecording(device: String, serial: String?) async -> (key: DeviceLockKey, ended: Bool, pids: [Int32])? {
        let named = device.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = DeviceIDClassifier.classify(named)
        let id: String
        switch kind {
        case .iosSimulator(let udid), .iosDevice(let udid): id = udid
        default: id = serial ?? named
        }
        guard let platform = kind.platform else { return nil }
        var key = DeviceLockKey(platform: platform, id: id)
        // A marker is kept under the serial; an AVD's name goes to adb only while an Android recording runs, so this never starts an adb server for nothing.
        if case .androidName = kind, !RecordingMarker.isLive(key), RecordingMarker.anyLive(platform: .android) {
            let backend = AndroidBackend(host: .cli(), log: { _, _ in })
            if let resolved = try? await backend.resolveAndroidName(named) { key = DeviceLockKey(platform: platform, id: resolved) }
            await backend.close()
        }
        return await RecordingMarker.stopRecordings(key).map { (key, $0.ended, $0.pids) }
    }

    private static func recordingKept(_ key: DeviceLockKey, pids: [Int32]) -> Notice {
        let list = pids.map(String.init).joined(separator: " ")
        return .warning(pids.isEmpty ? "A recording on \(key.id) is still running, and Offsider could not find its pid." : "The recording on \(key.id) is still running. Stop it with `kill -INT \(list)`.")
    }

    /// Everything `session stop` stops, on one device or all; `left` names what stayed, and `recordingKept` says a recording on it would not stop.
    @MainActor
    static func stopSessions(device: String?) async -> (stopped: [DeviceSessionRow.Stopped], left: [DeviceSessionRow.Left], recordingKept: Notice?) {
        let brokers = DeviceSessions.records(device: device)
        let manager = DeviceSessions.manager()
        // Work on a test device is over, so its screen sleeps here too rather than staying lit until someone remembers.
        for udid in Set(brokers.map(\.udid) + RunnerSessions.records(device: device).map(\.udid)) {
            await DeviceSessionServe.sleepTestDevice(udid: udid, key: udid.uppercased(), store: DeviceSessions.store, gate: DevicePolicyGate.current)
        }
        for record in brokers {
            await manager.stop(record)
        }
        let runners = RunnerSessions.records(device: device)
        let runnerManager = RunnerSessionManager(
            store: RunnerSessions.store,
            builder: UnusedRunnerBuilder(),
            environment: ProcessInfo.processInfo.environment,
            developerDirectory: nil,
            log: { _, _ in }
        )
        for record in runners {
            await runnerManager.stop(record)
            RunnerSessions.removeLog(udid: record.udid)
        }
        if let device, case .iosDevice(let udid) = DeviceIDClassifier.classify(device.trimmingCharacters(in: .whitespacesAndNewlines)) {
            RunnerSessions.removeLog(udid: udid)
        }
        let serial = await AndroidWarmHelpers.serial(for: device).serial
        let helpers = await AndroidBackend.stopWarmHelpers(host: .cli(), serial: serial)
        let reverses = await AndroidBackend.removeMetroReverses(host: .cli(), serial: serial)
        let postures = await AndroidBackend.resetRecordedPostures(host: .cli(), serial: serial, permits: mayReset(named: serial != nil, gate: DevicePolicyGate.current))
        let airplanes = await AndroidBackend.resetRecordedAirplaneModes(host: .cli(), serial: serial, permits: { phone in
            !DeviceID(rawValue: phone, platform: .android).isPhysicalAndroidDevice || mayReset(named: serial != nil, gate: DevicePolicyGate.current)(phone)
        })
        let readers = await SimulatorScreenReaders.resetRecorded(device: device)
        let talkBacks = await AndroidBackend.resetRecordedScreenReaders(host: .cli(), serial: serial, permits: { phone in
            !DeviceID(rawValue: phone, platform: .android).isPhysicalAndroidDevice || mayReset(named: serial != nil, gate: DevicePolicyGate.current)(phone)
        })
        let inputs = await SimulatorInputSessions.stop(device: device)
        var recording: (key: DeviceLockKey, ended: Bool, pids: [Int32])?
        if let device { recording = await stopRecording(device: device, serial: serial) }
        let stopped = DeviceSessionRow.stopped(
            runners: runners.map(\.udid), brokers: brokers.map(\.udid), helpers: helpers, inputs: inputs, reverses: reverses.removed, postures: postures.reset, airplanes: airplanes.reset,
            recordings: recording.flatMap { $0.ended ? [$0.key.id] : nil } ?? [], readers: readers.reset + talkBacks.reset
        )
        let left = DeviceSessionRow.left(reverses: reverses.failed, postures: postures, airplanes: airplanes, readers: readers.failed, talkBacks: talkBacks)
        return (stopped, left, recording.flatMap { $0.ended ? nil : recordingKept($0.key, pids: $0.pids) })
    }

    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop the runner, session broker, warm helper or input session on one device, remove the adb reverses rn open set and turn off the airplane mode and screen reader Offsider turned on, or on every device when --device is left out. With --device it also stops and saves a recording on that device.",
        discussion: """
        One call ends a check: `session stop --device <id> --shutdown --release-lease` also shuts down a simulator or \
        emulator this session booted with `offsider boot` (one it found running, or another session booted, stays \
        running, and a phone, iPhone or iPad is never shut down), releases this session's own lease on it (by session, \
        or the label --lease names; another session's stays), waits until the device has gone, then lists what is \
        still booted, as `devices --booted --json` would.
        """
    )

    @Option(name: .customLong("device"), help: ArgumentHelp("The device whose sessions to stop.", valueName: "id"))
    var device: String?

    @Flag(name: .customLong("clean"), help: "Also uninstall the runner from the device and delete its cached builds and logs; needs --device.")
    var clean = false

    @Flag(name: .customLong("shutdown"), help: "Also shut down the simulator or emulator when this session booted it with `offsider boot`, and wait until it has gone; needs --device.")
    var shutdown = false

    @Flag(name: .customLong("release-lease"), help: "Also release this session's own lease on the device; another session's stays. Needs --device.")
    var releaseLease = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout instead of text.")
    var json = false

    var effect: CommandEffect { shutdown ? .input : .none }

    func validate() throws {
        if clean, device == nil { throw ValidationError(RunnerSessions.cleanNeedsDevice) }
        if shutdown || releaseLease, device == nil { throw ValidationError("--shutdown and --release-lease need --device <id>.") }
    }

    /// Unnamed, only phones still allowed; a named one, or `devices remove`, undoes Offsider's own override regardless.
    static func mayReset(named: Bool, gate: DevicePolicyGate) -> (String) -> Bool {
        { phone in
            if named { return true }
            if case .allowed = gate.decision(platform: .android, key: phone) { return true }
            return false
        }
    }

    @MainActor
    func run() async throws {
        let cleanUDID = try clean ? RunnerSessions.cleanableUDID(device ?? "", command: "session stop --clean") : nil
        let console = Console.current
        let (stopped, left, cleaned, recordingRunning) = await console.progress("Stopping sessions") {
            let (stopped, left, recordingKept) = await Self.stopSessions(device: device)
            SessionAudit.noteStopped(stopped.map(\.device) + [cleanUDID].compactMap { $0 })
            if let recordingKept { console.notice(recordingKept) }
            var cleaned: RunnerCleanupReport?
            if let cleanUDID {
                console.relabel("Uninstalling the runner")
                cleaned = await RunnerSessions.clean(udid: cleanUDID)
            }
            return (stopped, left, cleaned, recordingKept != nil)
        }
        let failed = left.filter { $0.why == .failed }
        var cleanup: SessionCleanup?
        var booted: [DeviceSummary]?
        if let device, shutdown || releaseLease {
            cleanup = try await console.progress("Ending the check on \(device)") {
                try await Self.cleanUp(device, shutdown: shutdown, releaseLease: releaseLease)
            }
            if shutdown { booted = await Self.bootedDevices() }
            if shutdown, booted == nil { console.notice(.warning("Could not list the devices that are still booted.", try: "offsider devices --booted --json")) }
        }
        if json {
            let extra = cleanup?.jsonFields(booted: booted)
            console.data(DeviceSessionRow.stoppedJSON(stopped, clean: cleaned.map(RunnerSessions.cleanFields), left: left, recordingRunning: recordingRunning, extra: extra?.fields ?? [:], untrusted: extra?.untrusted ?? []) + "\n")
            if !failed.isEmpty { throw ExitCode(FailureReason.deviceControlFailed.exitCode.rawValue) }
            if let failure = Self.failure(cleanup) { throw ExitCode(failure.reason.exitCode.rawValue) }
            return
        }
        var text = stopped.isEmpty && !left.isEmpty ? "" : DeviceSessionRow.stoppedText(stopped, device: device)
        var person = stopped.isEmpty && !left.isEmpty ? [] : DevicePersonView.stopped(stopped, device: device)
        var notices: [Notice] = left.filter { $0.why != .failed }.map(\.notice)
        if let cleaned {
            text += RunnerSessions.cleanText(cleaned)
            let view = DevicePersonView.cleaned(cleaned)
            person += view.blocks
            notices = view.notices.map(\.forPersonOnly)
        }
        if let lines = cleanup?.lines(booted: booted).filter({ $0 != cleanup?.leftOwnBoot?.why }), !lines.isEmpty {
            text += lines.joined(separator: "\n") + "\n"
            person += lines.map { .prose($0) }
        }
        console.show(Page([.person(person), .agent(text)], notices: notices))
        if let first = failed.first {
            throw CLIError(errorDescription: failed.map(\.sentence).joined(separator: " "), reason: .deviceControlFailed, hint: first.retry)
        }
        if let failure = Self.failure(cleanup) { throw failure }
    }
}

extension SessionStop {
    /// `--shutdown` and `--release-lease` on one device, after its sessions stopped: only what this session started or holds is undone.
    @MainActor
    static func cleanUp(
        _ device: String, shutdown: Bool, releaseLease: Bool, leases: DeviceLeaseStore = DeviceLeaseStore(), boots: BootRecordStore = BootRecordStore(),
        environment: [String: String] = ProcessInfo.processInfo.environment, processes: ProcessTable = .live
    ) async throws -> SessionCleanup {
        var cleanup = SessionCleanup(device: device)
        let ancestors = ProcessAncestry.ancestors(of: getpid(), in: processes)
        var leaseKey: (platform: DevicePlatform, key: String)?
        let neverShutDown = { cleanup.shutdown = .left(name: device, why: "Left \(device) running: Offsider never shuts down a phone, iPhone or iPad.") }
        if let phone = Self.phone(device, isDefinedAVD: { _ in true }) {
            if shutdown { neverShutDown() }
            leaseKey = phone
        } else if shutdown {
            let logger = OffsiderLogger()
            let stopper = EmulatorStopper(host: .cli(), log: AndroidBackend.logBridge(logger: logger))
            let booter = SimulatorBooter(logger: logger)
            do {
                let target = try await Shutdown.resolve(device, stopper: stopper, booter: booter)
                let step = target.step
                if case .off(.android, _, nil) = target, case .androidSerial = DeviceIDClassifier.classify(device) {
                    leaseKey = nil
                } else {
                    leaseKey = (step.platform, step.leaseKey)
                }
                cleanup.shutdown = try await Self.shutDown(target, step: step, boots: boots, leases: leases, ancestors: ancestors, environment: environment, stopper: stopper, booter: booter)
            } catch {
                if let phone = Self.phone(device) {
                    neverShutDown()
                    leaseKey = phone
                } else {
                    cleanup.shutdown = .left(name: device, why: "Left \(device) as it was: \(OffsiderCommand.message(for: error))")
                    leaseKey = try? await LeaseCommand.resolve(device)
                }
            }
        } else {
            leaseKey = try? await LeaseCommand.resolve(device)
        }
        if releaseLease, leaseKey == nil {
            cleanup.lease = .unread(why: "Offsider could not tell which device \(device) is, so no lease was released; release it by its AVD name or UDID")
        }
        if releaseLease, let leaseKey {
            let lease = leases.lease(platform: leaseKey.platform, key: leaseKey.key)
            if let kept = SessionCleanup.leaseDecision(lease, sessionLabel: DeviceLeaseRules.sessionLabel(environment: environment), ancestors: ancestors, processes: processes) {
                cleanup.lease = kept
            } else if let lease {
                if leases.remove(platform: leaseKey.platform, key: leaseKey.key, ifStill: lease) {
                    cleanup.lease = .released(label: lease.label)
                    SessionAudit.noteStopped([device])
                } else {
                    cleanup.lease = .left(label: lease.label, why: "another lease replaced it while it was being released")
                }
            }
        }
        return cleanup
    }

    /// A phone, iPhone or iPad by its id's shape, or an Android name no AVD has.
    static func phone(_ device: String, isDefinedAVD: (String) -> Bool = { AndroidPhoneListing.isDefinedAVD(name: $0, host: .cli()) }) -> (platform: DevicePlatform, key: String)? {
        switch DeviceIDClassifier.classify(device.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .iosDevice(let udid): return (.ios, udid.uppercased())
        case .androidNetworkSerial(let serial): return (.android, serial)
        case .androidName(let name) where !isDefinedAVD(name): return (.android, name)
        default: return nil
        }
    }

    @MainActor
    private static func shutDown(
        _ target: Shutdown.Target, step: Shutdown.Step, boots: BootRecordStore, leases: DeviceLeaseStore, ancestors: [ProcessIdentity],
        environment: [String: String], stopper: EmulatorStopper, booter: SimulatorBooter
    ) async throws -> SessionCleanup.Shutdown {
        let instance: ProcessIdentity?
        let id: String
        switch target {
        case .off(let platform, let name, _):
            boots.remove(platform: platform, key: step.leaseKey)
            return .alreadyOff(name: name)
        case .emulator(let emulator):
            id = emulator.serial
            instance = BootRecords.instance(platform: .android, id: id)
        case .simulator(let simulator):
            id = simulator.udid
            instance = BootRecords.instance(platform: .ios, id: id)
        }
        let record = boots.record(platform: step.platform, key: step.leaseKey)
        if let kept = kept(BootOwnership.of(record, running: instance, ancestors: ancestors), record: record, ancestors: ancestors, name: step.name, id: id) { return kept }
        let limit = Duration.seconds(Shutdown.defaultTimeout)
        do {
            _ = try await Shutdown.stop(
                step, label: nil, timeout: limit, claims: .current, store: leases, environment: environment,
                stopSessions: { _ in ([], [], nil) },
                stopDevice: {
                    switch target {
                    case .emulator(let emulator): _ = try await stopper.stop(emulator, timeout: limit)
                    case .simulator(let simulator): _ = try await booter.shutdown(simulator, timeout: limit)
                    case .off: break
                    }
                }
            )
        } catch let error as CLIError where error.reason == .deviceLeased || error.reason == .deviceBusy {
            return leftOwnBoot(step.name, id: id, why: error.userFacingDescription)
        }
        boots.remove(platform: step.platform, key: step.leaseKey)
        return .done(name: step.name)
    }

    /// What `--shutdown` leaves running, by who booted it; nil when this session's own boot may be shut down.
    static func kept(_ ownership: BootOwnership, record: BootRecord?, ancestors: [ProcessIdentity], name: String, id: String) -> SessionCleanup.Shutdown? {
        guard let why = ownership.leftRunning(SessionCleanup.shown(name)) else { return nil }
        guard ownership == .bootedAgain, BootOwnership.bootedBy(record, ancestors: ancestors) else { return .left(name: name, why: why) }
        return leftOwnBoot(name, id: id, why: "it was started again after that boot, perhaps by another tool, so whose boot it is now cannot be told")
    }

    /// The `shutdown_failed` exit for a device this session booted and left running; nil when nothing it booted stays up.
    static func failure(_ cleanup: SessionCleanup?) -> CLIError? {
        cleanup?.leftOwnBoot.map { CLIError(errorDescription: $0.why, reason: .shutdownFailed, hint: $0.command) }
    }

    /// A device this session booted and is leaving running, which `session stop --shutdown` reports as a failure with the shutdown a person or agent can run once nothing else needs it.
    static func leftOwnBoot(_ name: String, id: String, why: String) -> SessionCleanup.Shutdown {
        let command = "offsider shutdown \(VerifyOutput.shellWord(id))"
        let shown = SessionCleanup.shown(name)
        let reason = why.hasSuffix(".") ? String(why.dropLast()) : why
        return .leftOwnBoot(name: name, why: "Left \(shown) running, though this session booted it: \(reason). If nothing else needs it, run `\(command)`.", command: command)
    }

    /// What is still booted, as `devices --booted --json` lists it.
    @MainActor
    static func bootedDevices() async -> [DeviceSummary]? {
        guard let listed = try? await ListDevices.listDevices(platform: nil, logger: OffsiderLogger()) else { return nil }
        let shown = ListDevices.applyPolicy(listed.devices, physicalOnly: false, gate: DevicePolicyGate.current).shown
        return ListDevices.withLeases(ListDevices.withHolders(DeviceListOrder.running(DeviceListOrder.sorted(shown))))
    }
}

/// What `session stop` and `runner stop` leave in the audit trail.
enum SessionAudit {
    /// One `session_stopped` record for each iPhone, iPad or USB phone whose runner, broker, helper or recorded state was stopped; simulators and emulators leave none.
    @MainActor
    static func noteStopped(
        _ devices: [String], gate: DevicePolicyGate = .current, audit: CommandAudit = CommandScope.current.audit,
        isDefinedAVD: (String) -> Bool = { AndroidPhoneListing.isDefinedAVD(name: $0, host: .cli()) }
    ) {
        for device in Set(devices).sorted() {
            guard let target = physical(device), target.platform == .ios || !isDefinedAVD(target.key) else { continue }
            let policy = gate.policy()
            let whole = policy.list.entry(platform: target.platform, key: target.key).map(policy.drivesWhole) ?? false
            audit.note(platform: target.platform, key: target.key, testDevice: whole, managed: policy.managed.present)
            audit.mark(.sessionStopped, platform: target.platform, key: target.key)
        }
    }

    static func physical(_ device: String) -> (platform: DevicePlatform, key: String)? {
        switch DeviceIDClassifier.classify(device.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .iosDevice(let udid): return (.ios, udid.uppercased())
        case .androidName(let serial): return (.android, serial)
        default: return nil
        }
    }

    /// `session_started` now, and `session_stopped` when this broker's command ends, however it ends.
    static func noteBroker(_ allowance: DeviceAllowance, policy: PhysicalDevicePolicy, audit: CommandAudit) {
        let app = allowance.pinnedApps.count == 1 ? allowance.pinnedApps[0] : nil
        let whole = policy.drivesWhole(allowance)
        audit.note(platform: allowance.platform, key: allowance.key, app: app, testDevice: whole, managed: policy.managed.present)
        audit.write(AuditEvent(.sessionStarted, platform: allowance.platform, key: allowance.key, app: app, testDevice: whole, managed: policy.managed.present))
        audit.mark(.sessionStopped, platform: allowance.platform, key: allowance.key)
    }

    /// The gate's refusal for a device a broker serves, read afresh; noted so the broker's last record says why it stopped.
    @discardableResult
    static func noteLapse(platform: DevicePlatform, key: String, gate: DevicePolicyGate, audit: CommandAudit) -> DeviceRefusal? {
        guard case .refused(let refusal) = gate.decision(platform: platform, key: key) else { return nil }
        audit.noteRefusal(platform: platform, key: key, code: refusal.code, managed: gate.policy().managed.present)
        return refusal
    }

    /// The code a broker's last record carries when its device left USB.
    static let notWired = "not_wired"
    /// The code for a physical device named only by `OFFSIDER_DEVICE`.
    static let notNamed = "device_not_named"
}

enum DeviceSessions {
    static var store: DeviceSessionStore { DeviceSessionStore(root: OffsiderPrivateDirectory.root) }

    @MainActor
    static func manager() -> DeviceSessionManager {
        DeviceSessionManager(
            store: store,
            processes: OffsiderSelfProcesses(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])),
            environment: ProcessInfo.processInfo.environment,
            log: { _, _ in }
        )
    }

    static func records(device: String?) -> [DeviceSessionRecord] {
        let all = store.all()
        guard let device else { return all }
        return all.filter { $0.udid.caseInsensitiveCompare(device.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }
}

/// `--device` as a warm helper's serial; an AVD name goes to adb only while a warm helper runs, so a status read never starts an adb server.
enum AndroidWarmHelpers {
    /// The serial, with every warm helper's status when an AVD name needed them read.
    @MainActor
    static func serial(for device: String?) async -> (serial: String?, running: [WarmHelperStatus]?) {
        guard let device = device?.trimmingCharacters(in: .whitespaces), !device.isEmpty else { return (nil, nil) }
        guard case .androidName = DeviceIDClassifier.classify(device) else { return (device, nil) }
        let running = await AndroidBackend.warmHelpers(host: .cli())
        guard !running.isEmpty, !running.contains(where: { $0.serial == device }) else { return (device, running) }
        let backend = AndroidBackend(host: .cli(), log: { _, _ in })
        let serial = try? await backend.resolveAndroidName(device)
        await backend.close()
        return (serial ?? device, running)
    }

    /// `--device`'s warm helper, or every one without it, reading each broker's status once.
    @MainActor
    static func statuses(for device: String?) async -> [WarmHelperStatus] {
        let (serial, running) = await serial(for: device)
        if let running { return running.filter { $0.serial == serial } }
        return await AndroidBackend.warmHelpers(host: .cli(), serial: serial)
    }
}

/// Each simulator's warm input session, read through its broker without counting as use.
enum SimulatorInputSessions {
    static let stopWait: Duration = .seconds(5)
    /// A broker starting when `session stop` runs answers once its session is open, which takes about as long as a command's own.
    static let startWait: Duration = .seconds(10)

    /// `waitForStarting` waits for a broker that is still opening its session, as `stop` does.
    static func statuses(device: String?, waitForStarting: Bool = false) async -> [(socket: String, status: HIDBrokerStatus)] {
        let udid = device?.trimmingCharacters(in: .whitespaces)
        var found: [(socket: String, status: HIDBrokerStatus)] = []
        for socket in HIDBroker.liveEndpoints(simulatorUDID: udid) {
            let deadline = ContinuousClock.now + startWait
            var status = await HIDBroker.offMain { HIDBroker.control(.status, at: socket)?.status }
            while status == nil, waitForStarting, HIDBroker.liveness(endpoint: socket) == .alive, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
                status = await HIDBroker.offMain { HIDBroker.control(.status, at: socket)?.status }
            }
            guard let status, udid.map({ status.udid.caseInsensitiveCompare($0) == .orderedSame }) ?? true else { continue }
            found.append((socket, status))
        }
        return found
    }

    /// Asks each broker to stop and waits until it has lifted what its commands left down and exited; returns the simulators stopped.
    static func stop(device: String?) async -> [String] {
        var stopped: [String] = []
        for (socket, status) in await statuses(device: device, waitForStarting: true) {
            guard await HIDBroker.offMain({ HIDBroker.control(.stop, at: socket) }) != nil else { continue }
            let deadline = ContinuousClock.now + stopWait
            while HIDBroker.liveness(endpoint: socket) == .alive, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            stopped.append(status.udid)
        }
        return stopped
    }
}

/// One device's runner and broker, its warm Android helper, or a simulator's input session, as `session status` prints them.
struct DeviceSessionRow: Equatable {
    let device: String
    let runner: RunnerSessionRow?
    let broker: DeviceSessionStatus?
    var helper: WarmHelperStatus? = nil
    var input: HIDBrokerStatus? = nil
    /// What Offsider recorded on this phone, which `session stop` takes off; not checked on the phone.
    var recorded: RecordedPhoneState? = nil
    /// A screen reader Offsider recorded turning on for this simulator; not checked on it.
    var screenReader = false

    /// `adb reverse tcp:8081`, `posture override`, `airplane mode` and `screen reader`, those recorded.
    var recordedParts: [String] { (recorded?.parts ?? []) + (screenReader && recorded?.screenReader != true ? ["screen reader"] : []) }

    static func rows(
        runners: [RunnerSessionRow], brokers: [DeviceSessionStatus], helpers: [WarmHelperStatus] = [], inputs: [HIDBrokerStatus] = [], recorded: [RecordedPhoneState] = [], readers: [String] = []
    ) -> [DeviceSessionRow] {
        let devices = Set(runners.map(\.record.udid) + brokers.map(\.record.udid)).sorted()
        let ios = devices.map { udid in
            DeviceSessionRow(device: udid, runner: runners.first { $0.record.udid == udid }, broker: brokers.first { $0.record.udid == udid })
        }
        let simulators = inputs.sorted { $0.udid < $1.udid }.map { DeviceSessionRow(device: $0.udid, runner: nil, broker: nil, input: $0) }
        var rows = ios + simulators + helpers.sorted { $0.serial < $1.serial }.map { DeviceSessionRow(device: $0.serial, runner: nil, broker: nil, helper: $0) }
        for state in recorded.sorted(by: { $0.serial < $1.serial }) {
            if let index = rows.firstIndex(where: { $0.device == state.serial }) {
                rows[index].recorded = state
            } else {
                rows.append(DeviceSessionRow(device: state.serial, runner: nil, broker: nil, recorded: state))
            }
        }
        for udid in readers.sorted() {
            if let index = rows.firstIndex(where: { $0.device.caseInsensitiveCompare(udid) == .orderedSame }) {
                rows[index].screenReader = true
            } else {
                rows.append(DeviceSessionRow(device: udid, runner: nil, broker: nil, screenReader: true))
            }
        }
        return rows
    }

    static func text(_ rows: [DeviceSessionRow]) -> String {
        guard !rows.isEmpty else { return "No sessions.\n" }
        let formatter = ISO8601DateFormatter()
        return rows.map { row in
            var lines = ["\(row.device)"]
            if let input = row.input {
                let started = formatter.string(from: Date(timeIntervalSince1970: input.startedAt))
                lines.append("  input  \(input.state ?? "ready")  pid \(input.pid)  started \(started)  idle \(input.idleFor) s of \(input.idleSeconds) s\(input.accessibilityHeld == true ? "  reads warm" : "")")
            } else if let helper = row.helper {
                let pid = helper.helperPid.map { "  device pid \($0)" } ?? ""
                lines.append("  helper  \(helper.state)  pid \(helper.brokerPid)\(pid)  started \(formatter.string(from: helper.startedAt))  idle \(helper.idleFor) s of \(helper.idleSeconds) s")
            } else if row.runner != nil || row.broker != nil {
                if let runner = row.runner {
                    let state = !runner.alive ? "stopped" : runner.record.state == .starting ? "starting" : "running"
                    lines.append("  runner  \(state)  pid \(runner.record.pid)  started \(formatter.string(from: runner.record.startedAt))  last used \(formatter.string(from: runner.record.lastUsed))")
                } else {
                    lines.append("  runner  not running")
                }
                if let broker = row.broker {
                    lines.append("  broker  \(brokerState(broker))  pid \(broker.record.pid)  started \(formatter.string(from: broker.record.startedAt))  stream \(streamText(broker.reply?.stream))")
                } else {
                    lines.append("  broker  not running")
                }
            }
            for part in row.recordedParts {
                lines.append("  \(part)  recorded, may be gone")
            }
            return lines.joined(separator: "\n") + "\n"
        }.joined()
    }

    static func brokerState(_ status: DeviceSessionStatus) -> String {
        if !status.alive { return "stopped" }
        return status.reply == nil ? "not answering" : "running"
    }

    static func streamText(_ stream: DeviceSessionStreamStatus?) -> String {
        guard let stream else { return "unknown" }
        switch stream.state {
        case .live: return "live \(stream.width ?? 0) x \(stream.height ?? 0), \(stream.framesReceived ?? 0) frames"
        case .failed: return "failed: \(stream.detail ?? "unknown")"
        case .opening, .closed: return stream.state.rawValue
        }
    }

    /// `{"sessions": [{"device", "runner": {...} | null, "broker": {...} | null, "helper": {...} | null}]}`; the runner's token is never printed.
    static func json(_ rows: [DeviceSessionRow]) -> String {
        let formatter = ISO8601DateFormatter()
        let sessions: [[String: Any]] = rows.map { row in
            [
                "device": row.device,
                "runner": row.runner.map { $0.fields(formatter) as Any } ?? NSNull(),
                "broker": row.broker.map { brokerFields($0, formatter) as Any } ?? NSNull(),
                "helper": row.helper.map { helperFields($0, formatter) as Any } ?? NSNull(),
                "input": row.input.map { inputFields($0, formatter) as Any } ?? NSNull(),
                "recorded": row.recordedParts.isEmpty ? NSNull() : ["reverses": row.recorded?.reverses ?? [], "posture": row.recorded?.posture ?? false, "airplane": row.recorded?.airplane ?? false, "screenReader": row.screenReader || row.recorded?.screenReader == true] as Any,
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["sessions": sessions], options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    static func brokerFields(_ status: DeviceSessionStatus, _ formatter: ISO8601DateFormatter) -> [String: Any] {
        var fields: [String: Any] = [
            "running": status.alive,
            "answering": status.reply != nil,
            "pid": Int(status.record.pid),
            "startedAt": formatter.string(from: status.record.startedAt),
            "version": status.record.version,
        ]
        if let stream = status.reply?.stream {
            var streamFields: [String: Any] = ["state": stream.state.rawValue]
            streamFields["width"] = stream.width
            streamFields["height"] = stream.height
            streamFields["framesReceived"] = stream.framesReceived
            streamFields["detail"] = stream.detail
            fields["stream"] = streamFields
        } else {
            fields["stream"] = NSNull()
        }
        if let touch = status.reply?.touch { fields["touch"] = touch }
        return fields
    }

    static func helperFields(_ helper: WarmHelperStatus, _ formatter: ISO8601DateFormatter) -> [String: Any] {
        var fields: [String: Any] = [
            "state": helper.state,
            "pid": Int(helper.brokerPid),
            "startedAt": formatter.string(from: helper.startedAt),
            "idleSeconds": helper.idleSeconds,
            "idleFor": helper.idleFor,
        ]
        fields["devicePid"] = helper.helperPid.map { Int($0) as Any } ?? NSNull()
        return fields
    }

    static func inputFields(_ input: HIDBrokerStatus, _ formatter: ISO8601DateFormatter) -> [String: Any] {
        [
            "state": input.state ?? "ready",
            "pid": Int(input.pid),
            "startedAt": formatter.string(from: Date(timeIntervalSince1970: input.startedAt)),
            "idleSeconds": input.idleSeconds,
            "idleFor": input.idleFor,
            "attached": input.attached,
            "accessibilityHeld": input.accessibilityHeld ?? false,
        ]
    }

    struct Stopped: Equatable {
        let device: String
        let runner: Bool
        let broker: Bool
        var helper = false
        var input = false
        /// The phone ports whose adb reverse Offsider set and removed.
        var reverses: [Int] = []
        /// A posture override Offsider set on a phone, now reset.
        var posture = false
        /// Airplane mode Offsider turned on, now off.
        var airplane = false
        /// A recording that has stopped and saved.
        var recording = false
        /// A screen reader Offsider turned on, now off.
        var screenReader = false

        /// `runner`, `session broker`, `warm helper`, `input session`, `adb reverse tcp:8081`, `posture override`, `airplane mode`, `screen reader` and `recording`, those that stopped.
        var parts: [String] {
            [runner ? "runner" : nil, broker ? "session broker" : nil, helper ? "warm helper" : nil, input ? "input session" : nil].compactMap { $0 }
                + reverses.map(MetroReverse.label) + (posture ? ["posture override"] : []) + (airplane ? ["airplane mode"] : []) + (screenReader ? ["screen reader"] : []) + (recording ? ["recording"] : [])
        }
    }

    /// `Stopped the runner and session broker on <udid>.` per device, or that none was running.
    static func stoppedText(_ stopped: [Stopped], device: String?) -> String {
        guard !stopped.isEmpty else { return (device.map { "No session is running for \($0)." } ?? "No session is running.") + "\n" }
        return stopped.map { "Stopped the \($0.parts.joined(separator: " and ")) on \($0.device).\n" }.joined()
    }

    static func stopped(
        runners: [String], brokers: [String], helpers: [String] = [], inputs: [String] = [], reverses: [MetroReverseRemoval] = [], postures: [String] = [], airplanes: [String] = [], recordings: [String] = [], readers: [String] = []
    ) -> [Stopped] {
        Set(runners + brokers + helpers + inputs + reverses.map(\.serial) + postures + airplanes + recordings + readers).sorted().map { device in
            Stopped(
                device: device, runner: runners.contains(device), broker: brokers.contains(device), helper: helpers.contains(device), input: inputs.contains(device),
                reverses: reverses.filter { $0.serial == device }.flatMap(\.ports), posture: postures.contains(device), airplane: airplanes.contains(device), recording: recordings.contains(device), screenReader: readers.contains(device)
            )
        }
    }

    /// State `session stop` left on a phone, with the command that clears it.
    struct Left: Equatable {
        enum Why: String, Equatable {
            /// The phone is connected, and adb failed or refused.
            case failed
            case notConnected
            case notAllowed
        }

        let device: String
        var reverses: [Int] = []
        var posture = false
        var airplane = false
        var screenReader = false
        let why: Why

        var parts: [String] {
            reverses.map(MetroReverse.label) + (posture ? ["posture override"] : []) + (airplane ? ["airplane mode"] : []) + (screenReader ? ["screen reader"] : [])
        }

        var retry: String { "offsider session stop --device \(device)" }

        var sentence: String {
            let what = parts.joined(separator: " and ")
            switch why {
            case .failed: return "Offsider could not remove the \(what) on \(device). Run `\(retry)` to try again."
            case .notConnected: return "The \(what) on \(device) stays until it is connected and you run `\(retry)`."
            case .notAllowed: return "The \(what) on \(device) stays, as it is no longer allowed. `\(retry)` removes it."
            }
        }

        var notice: Notice {
            let what = parts.joined(separator: " and ")
            let person: String
            switch why {
            case .failed: person = "Did not remove \(what) on \(device)"
            case .notConnected: person = "\(what.prefix(1).uppercased() + what.dropFirst()) stays on \(device): not connected"
            case .notAllowed: person = "\(what.prefix(1).uppercased() + what.dropFirst()) stays on \(device): no longer allowed"
            }
            return .warning(person, agent: sentence, try: retry, label: "Remove")
        }
    }

    /// `readers` are the simulators whose screen reader stayed on; `talkBacks` is the same for Android, where a device may also be away or no longer allowed.
    static func left(
        reverses: [MetroReverseRemoval], postures: RecordResetOutcome, airplanes: RecordResetOutcome = RecordResetOutcome(), readers: [String] = [], talkBacks: RecordResetOutcome = RecordResetOutcome()
    ) -> [Left] {
        let failedReaders = readers + talkBacks.failed
        let failing = Set(reverses.map(\.serial) + postures.failed + airplanes.failed + failedReaders).sorted().map { serial in
            Left(
                device: serial, reverses: reverses.filter { $0.serial == serial }.flatMap(\.ports), posture: postures.failed.contains(serial), airplane: airplanes.failed.contains(serial),
                screenReader: failedReaders.contains(serial), why: .failed
            )
        }
        func staying(_ posture: [String], _ airplane: [String], _ reader: [String], _ why: Left.Why) -> [Left] {
            Set(posture + airplane + reader).sorted().map { Left(device: $0, posture: posture.contains($0), airplane: airplane.contains($0), screenReader: reader.contains($0), why: why) }
        }
        return failing + staying(postures.notConnected, airplanes.notConnected, talkBacks.notConnected, .notConnected) + staying(postures.skipped, airplanes.skipped, talkBacks.skipped, .notAllowed)
    }

    static func stoppedJSON(_ stopped: [Stopped], clean: [String: Any]? = nil, left: [Left] = [], recordingRunning: Bool = false, extra: [String: Any] = [:], untrusted: [String] = []) -> String {
        let entries: [[String: Any]] = stopped.map {
            ["device": $0.device, "runner": $0.runner, "broker": $0.broker, "helper": $0.helper, "input": $0.input, "reverses": $0.reverses, "posture": $0.posture, "airplane": $0.airplane, "screenReader": $0.screenReader, "recording": $0.recording]
        }
        let notRemoved: [[String: Any]] = left.map {
            ["device": $0.device, "reverses": $0.reverses, "posture": $0.posture, "airplane": $0.airplane, "screenReader": $0.screenReader, "why": $0.why.rawValue, "retry": $0.retry]
        }
        var object: [String: Any] = ["stopped": entries, "notRemoved": notRemoved]
        if let clean { object["clean"] = clean }
        if recordingRunning { object["recordingRunning"] = true }
        object.merge(extra) { current, _ in current }
        if !untrusted.isEmpty { object[UntrustedPaths.key] = untrusted }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return TerminalText.escapingJSONHazards(String(decoding: data, as: UTF8.self))
    }
}

extension RecordedPhoneState {
    /// `adb reverse tcp:8081`, `posture override` and `airplane mode`, as `session status` lists them.
    var parts: [String] {
        reverses.map(MetroReverse.label) + (posture ? ["posture override"] : []) + (airplane ? ["airplane mode"] : []) + (screenReader ? ["screen reader"] : [])
    }
}
