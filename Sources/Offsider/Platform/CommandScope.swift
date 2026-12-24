import Foundation
import OffsiderAndroid
import OffsiderCore

/// The backends one command built; each is closed once when the command ends, after success or failure.
@MainActor
final class CommandScope {
    nonisolated static let current = CommandScope()

    /// In adoption order; empty again once closed.
    private(set) var adopted: [any DeviceBackend] = []

    /// Released after every backend has closed, so an Android helper has quit before another command can claim the device.
    let claims: DeviceClaims

    /// The command path for the tree cache; nil leaves the cache alone (tests that only check closing).
    private(set) var command: String?

    /// The app the command line names, which routing checks against a phone's allowance.
    private(set) var namedApp: String?

    /// Nil uses the command path's.
    private(set) var effect: CommandEffect?

    /// Each device the router chose, for the screen check after a failure.
    private(set) var routes: [DeviceRouter.Route] = []

    /// Set by the first screen check, so a report written before the command ends and its final error share one probe.
    private var screenChecked = false

    /// The physical devices this command reached, for the audit trail; the watchdog finishes it from its own thread.
    nonisolated let audit = CommandAudit()

    nonisolated init(claims: DeviceClaims = .current) {
        self.claims = claims
    }

    func configure(command: String, namedApp: String? = nil, effect: CommandEffect? = nil) {
        self.command = command
        self.namedApp = namedApp
        self.effect = effect
    }

    /// Adopting the same backend twice keeps one entry, so it is closed once.
    @discardableResult
    func adopt<Backend: DeviceBackend>(_ backend: Backend) -> Backend {
        if !adopted.contains(where: { $0 === backend }) {
            adopted.append(backend)
        }
        return backend
    }

    /// Physical devices this process has announced, so the banner prints once per device.
    private var announced: Set<String> = []

    /// Takes the agent's banner line instead of stderr, for tests; nil writes it, in every mode, through the console.
    var bannerNote: ((String) -> Void)?

    /// `offsider describe-ui --summary` as a new process on this device can run it, naming the app where it would not otherwise know it.
    func describeHint(device: String) -> String {
        "offsider describe-ui --summary\(appArgument(device: device)) --device \(device)"
    }

    /// ` --app <id>` for a printed command on this device, as `DeviceRouter.Route.appArgument` decides; empty before routing.
    func appArgument(device: String) -> String {
        routes.last { $0.device.rawValue == device }?.appArgument ?? ""
    }

    /// Where `renewLeases` reads and writes; tests bind a scratch store.
    var leaseStore: DeviceLeaseStore?

    /// The label `--lease` or `OFFSIDER_LEASE` names; tests set it.
    var sessionLabel: () -> String? = { DeviceLeaseRules.sessionLabel(environment: ProcessInfo.processInfo.environment) }

    private var leasesRenewed = false

    /// `doctor` only reads, and `lease` sets or checks leases itself.
    static let leaseRenewalSkips: Set<String> = ["doctor", "lease"]

    /// Once per command: renews this session's label's leases that are near their end, with one note each, so a long run keeps its devices.
    func renewLeases(now: Date = Date()) {
        guard !leasesRenewed else { return }
        leasesRenewed = true
        if let command, let first = command.split(separator: " ").first, Self.leaseRenewalSkips.contains(String(first)) { return }
        guard let label = sessionLabel() else { return }
        for leased in (leaseStore ?? DeviceLeaseStore()).renew(label: label, now: now) {
            let until = DeviceLeaseRules.clock(leased.lease.expires)
            Console.current.notice(.note(
                "Renewed the lease on \(leased.key) until \(until)",
                agent: "Renewed the lease '\(leased.lease.label)' on \(leased.key) until \(until), since \(DeviceLeaseRules.sessionVariable) or --lease names it."
            ))
        }
    }

    func noteRoute(_ route: DeviceRouter.Route) {
        routes.append(route)
        renewLeases()
        guard let allowance = route.allowance, announced.insert("\(allowance.platform.rawValue) \(allowance.key)").inserted else { return }
        let policy = DevicePolicyGate.current.policy()
        let managed = policy.managed.present
        let whole = policy.drivesWhole(allowance)
        noteAllowed(allowance, policy: policy)
        printBanner(allowance, managed: managed, whole: whole)
        if !whole { noteHeldIdle(allowance) }
    }

    private func printBanner(_ allowance: DeviceAllowance, managed: Bool, whole: Bool) {
        let line = Self.banner(for: allowance, managed: managed, wholeDevice: whole)
        if let bannerNote {
            bannerNote(line)
            return
        }
        JSONEnvelope.shared.attachOnce("physicalDevice", json: allowance.bannerJSON(managed: managed, wholeDevice: whole))
        let console = Console.current
        let err = console.err
        guard err.profile == .person || Self.bannerFirstTime(line, live: console.isLive) else { return }
        // Never a notice: a safety line is never capped, and an agent session reads it once per device.
        console.data(err.profile == .person ? Self.personBanner(for: allowance, managed: managed, wholeDevice: whole, now: Date(), timeZone: .current, canvas: err.canvas) : line + "\n", to: .err)
    }

    /// Where `noteHeldIdle` reads the idle variables; tests set it.
    var idleEnvironment: () -> [String: String] = { ProcessInfo.processInfo.environment }

    /// A longer idle variable is held to the limit on a phone in personal use; an agent session reads that once per device, as it does the banner.
    private func noteHeldIdle(_ allowance: DeviceAllowance) {
        guard let line = SessionIdleOption.heldNote(environment: idleEnvironment(), platform: allowance.platform, device: allowance.key) else { return }
        if let bannerNote {
            bannerNote(line)
            return
        }
        let console = Console.current
        guard console.err.profile == .person || Self.bannerFirstTime(line, live: console.isLive) else { return }
        console.notice(.note("Warm sessions here end after \(SessionIdleOption.limit(allowance.platform, testDevice: false)) seconds", agent: line))
    }

    /// False when this agent session has already read this exact banner; a person at a terminal reads it on every command.
    nonisolated static func bannerFirstTime(_ line: String, live: Bool = true, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let seen = BannerOnce.firstTime { return seen(line) }
        guard live, SessionNoticeAudience.once(environment: environment, stderrIsTerminal: isatty(STDERR_FILENO) != 0),
              let owner = ProcessAncestry.owner(from: getppid(), in: .live) else { return true }
        return SessionNoticeStore().firstTime(line, owner: owner)
    }

    /// Every physical device the gate lets this command reach gets one audit record when the command ends.
    func noteAllowed(_ allowance: DeviceAllowance, policy: PhysicalDevicePolicy) {
        let app = namedApp ?? (allowance.pinnedApps.count == 1 ? allowance.pinnedApps[0] : nil)
        audit.note(platform: allowance.platform, key: allowance.key, app: app, testDevice: policy.drivesWhole(allowance), managed: policy.managed.present)
    }

    /// A physical device the gate refused, so the failing command's record reads `refused` with the gate's code.
    func noteRefusal(platform: DevicePlatform, key: String, gate: DevicePolicyGate) {
        guard case .refused(let refusal) = gate.decision(platform: platform, key: key) else { return }
        let policy = gate.policy()
        let whole = policy.list.entry(platform: platform, key: key).map(policy.drivesWhole) ?? false
        audit.noteRefusal(platform: platform, key: key, code: refusal.code, testDevice: whole, managed: policy.managed.present)
    }

    /// Costs a simulator or emulator command one empty check: no file, no log line and no timing.
    private func finishAudit(exit: Int32, reason: String?) {
        guard !audit.isEmpty else { return }
        Timings.measure("audit") { audit.finish(exit: exit, reason: reason) }
    }

    /// A person's one dim line: `🔐  Driving Test iPhone · allowed until 18:00 · com.example.app only`, broken between parts when narrow.
    nonisolated static func personBanner(for allowance: DeviceAllowance, managed: Bool, wholeDevice: Bool = false, now: Date, timeZone: TimeZone, canvas: Canvas) -> String {
        let style = canvas.style
        let lead = style.mark(.lock) + (style.ascii ? " " : "  ")
        let indent = String(repeating: " ", count: TerminalText.width(lead))
        let parts = [
            "Driving \(AccessStatusScreen.name(allowance))", "allowed " + AllowScreen.until(allowance.expires, now: now, timeZone: timeZone), AllowScreen.apps(allowance.apps, testDevice: wholeDevice),
        ] + (managed ? ["managed policy applies"] : [])
        // Two columns short, for the separator `pack` leaves at the end of a broken line.
        let lines = PromptScreen.pack(parts, separator: " \(style.dot) ", width: max(canvas.usable - indent.count - 2, 10))
        return lines.enumerated().map { ($0 == 0 ? lead : indent) + style.dim($1) }.joined(separator: "\n") + "\n"
    }

    /// The one line a command prints before it drives a physical device.
    nonisolated static func banner(for allowance: DeviceAllowance, managed: Bool, wholeDevice: Bool = false) -> String {
        let kind = allowance.platform == .ios ? "iPhone or iPad" : "Android phone"
        let until = allowance.expires.map { "allowed until \(ProcessStamp.timestamp($0))" } ?? "allowed until removed"
        let named = allowance.apps.map { $0 == DeviceAllowance.wholeDevicePin ? "any app and all logs" : $0 }
        let apps = wholeDevice ? " as a \(AllowScreen.wholeDevice)" : named.isEmpty ? "" : " for \(named.joined(separator: ", "))"
        return "Offsider: driving physical \(kind) \"\(allowance.name)\" (\(allowance.key)), \(until)\(apps) (managed policy: \(managed ? "applies" : "none")). "
            + "offsider devices remove --device \(allowance.key) withdraws it."
    }

    /// The screen check for a failure, once per command; later calls return `error` unchanged.
    func screenHint(for error: any Error, note: (String) -> Void = ScreenStateHint.writeNote) async -> any Error {
        guard !screenChecked else { return error }
        screenChecked = true
        return await ScreenStateHint.annotate(error, routes: routes, note: note)
    }

    /// Runs `body`, writes the audit trail and the tree cache, then closes every adopted backend in reverse adoption order, also when `body` throws.
    func run(_ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch {
            let status = ErrorReporter.status(for: error)
            let ask = ErrorReporter.payload(for: error).ask.map { LogRedactor.redact($0).text }
            let recorded = EvidenceRecorder.current.finishAll(exit: status.exit, reason: status.reason, ask: ask)
            let queues = (((error as? ReportedFailure)?.underlying ?? error) as? CLIError)?.queuesPersonStep ?? true
            if let ask, !recorded, queues { PersonStepQueue.current.record(ask: ask, exit: status.exit, reason: status.reason, device: routes.last?.device) }
            if let gone = goneDevice(after: error, reason: status.reason) { PersonStepQueue.current.recordDeviceLeft(gone, reason: status.reason) }
            finishAudit(exit: status.exit, reason: status.reason)
            let error = await screenHint(for: error)
            await commitTreeCache(failed: true)
            await closeAll()
            claims.releaseAll()
            throw error
        }
        EvidenceRecorder.current.finishAll(exit: 0, reason: nil)
        PersonStepQueue.current.recordDevicesBack(routes.reduce(into: []) { if !$0.contains(RunDevice($1.device)) { $0.append(RunDevice($1.device)) } })
        finishAudit(exit: 0, reason: nil)
        await commitTreeCache()
        await closeAll()
        claims.releaseAll()
    }

    /// The device a failure says has gone (not listed, not wired, or offline in adb): the routed one, else the one the command named; nil for any other failure.
    func goneDevice(after error: any Error, reason: String?, named: String? = ErrorReporter.context.device) -> RunDevice? {
        var cause = error
        while let wrapped = cause as? any WrappedFailure { cause = wrapped.underlying }
        guard RunDeviceDrop.isDrop(reason: reason, offline: (cause as? AndroidError)?.kind == .deviceOffline) else { return nil }
        return routes.last.map { RunDevice($0.device) } ?? named.flatMap(RunDeviceArgument.parsed)
    }

    /// Also after a failure: a failed input command may still have dispatched, unless the tracker saw nothing sent.
    func commitTreeCache(failed: Bool = false) async {
        guard let command else { return }
        let sentNothing = failed && DispatchTracker.current.state == .no
        await TreeCache.commit(command: command, effect: effect ?? CommandEffect.of(command), claimed: claims.heldKeys, backends: adopted, sentNothing: sentNothing)
    }

    /// Idempotent: each backend leaves the list before its close starts, so a slow close never skips or repeats another.
    func closeAll() async {
        while let backend = adopted.popLast() {
            await backend.close()
        }
    }
}

/// Tests decide whether the banner is new to the session; nil reads the private store.
enum BannerOnce {
    @TaskLocal static var firstTime: (@Sendable (String) -> Bool)?
}
