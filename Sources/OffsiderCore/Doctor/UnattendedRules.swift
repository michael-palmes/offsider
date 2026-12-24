import Foundation

/// How long `doctor --unattended --for` checks ahead: `30m`, `8h` or `2d`, from 10 minutes to 7 days.
public enum UnattendedWindow {
    public static let defaultSeconds: TimeInterval = 8 * 3_600
    public static let minimumSeconds: TimeInterval = 10 * 60
    public static let maximumSeconds: TimeInterval = 7 * 86_400

    public static func parse(_ text: String) -> TimeInterval? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let unit = text.last, let count = Int(text.dropLast()), count > 0 else { return nil }
        let scale: TimeInterval
        switch unit {
        case "m": scale = 60
        case "h": scale = 3_600
        case "d": scale = 86_400
        default: return nil
        }
        let seconds = TimeInterval(count) * scale
        return (minimumSeconds...maximumSeconds).contains(seconds) ? seconds : nil
    }

    /// `8h`, `90m`, `2d`, as `--for` takes it.
    public static func text(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes % 1_440 == 0 { return "\(minutes / 1_440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }
}

/// What `doctor --unattended` read, from this Mac and the allowed devices; nothing here is a secret.
public struct UnattendedFacts: Equatable, Sendable {
    public enum Console: Equatable, Sendable {
        /// Logged in at the Mac's own screen, locked or not.
        case onConsole
        /// A GUI session that is not the one on the screen, as after fast user switching.
        case offConsole
        /// No GUI session: ssh or a launch daemon.
        case none
    }

    /// `pmset -g`: minutes before the Mac and its display sleep (0 is never), and the assertions holding either off.
    public struct Power: Equatable, Sendable {
        public var systemSleep: Int?
        public var displaySleep: Int?
        public var preventsSystemSleep: Bool
        public var preventsDisplaySleep: Bool

        public init(systemSleep: Int?, displaySleep: Int?, preventsSystemSleep: Bool, preventsDisplaySleep: Bool) {
            self.systemSleep = systemSleep
            self.displaySleep = displaySleep
            self.preventsSystemSleep = preventsSystemSleep
            self.preventsDisplaySleep = preventsDisplaySleep
        }
    }

    /// A Keychain seal, read for its attributes only; `problem` says why it could not be read.
    public struct Seal: Equatable, Sendable {
        public var name: String
        public var problem: String?

        public init(name: String, problem: String?) {
            self.name = name
            self.problem = problem
        }
    }

    /// A saved login that asks a person before it types: `always` for `--confirm-always`, else on each listed phone that is not a test device.
    public struct LoginAsk: Equatable, Sendable {
        public var app: String
        public var name: String
        public var always: Bool
        public var phones: [String]

        public init(app: String, name: String, always: Bool, phones: [String]) {
            self.app = app
            self.name = name
            self.always = always
            self.phones = phones
        }
    }

    public enum Link: Equatable, Sendable {
        case usb
        case wifi
        /// Not listed by adb or devicectl now.
        case absent
        case unknown
    }

    /// A phone's PIN, pattern or password with no code saved, so once it locks only a person opens it again; or a lock Offsider could not read, which may be one.
    public struct UncodedLock: Equatable, Sendable {
        /// `PIN`, `password`, `pattern`, or all three when Android does not say; nil when the lock could not be read at all.
        public var name: String?
        /// False for a pattern, which `unlock-code` never takes.
        public var takesCode: Bool
        public var stayAwakeOn: Bool

        public init(name: String?, takesCode: Bool, stayAwakeOn: Bool) {
            self.name = name
            self.takesCode = takesCode
            self.stayAwakeOn = stayAwakeOn
        }

        /// Nil on a phone not running, without a lock, with a code saved, or when the Keychain could not say, which the lock check reports itself.
        public init?(_ facts: AndroidDeviceFacts) {
            guard facts.state == .booted else { return nil }
            guard let reading = facts.awake, !reading.lockUnread else {
                self.init(name: nil, takesCode: false, stayAwakeOn: facts.awake?.stayAwake.isEmpty == false)
                return
            }
            guard reading.hasCredential, let code = facts.unlockCode, !code.saved, code.unreadable == nil else { return nil }
            self.init(name: reading.credentialName, takesCode: reading.credential != "pattern", stayAwakeOn: !reading.stayAwake.isEmpty)
        }
    }

    /// One allowed physical device, with what its own probe read when it is connected.
    public struct Device: Equatable, Sendable {
        public var name: String
        public var key: String
        public var platform: DevicePlatform
        public var testDevice: Bool
        public var expires: Date?
        /// The gate's refusal, when it refuses the device now.
        public var refusal: String?
        public var link: Link
        /// The earliest provisioning profile in the runner build for an iPhone or iPad.
        public var profileExpiry: Date?
        /// Checks the device's own probe gave, such as its lock and stay awake.
        public var live: [DoctorCheckResult]
        /// An Android phone's lock that Offsider holds no code for, or could not read.
        public var uncodedLock: UncodedLock?

        public init(
            name: String, key: String, platform: DevicePlatform, testDevice: Bool, expires: Date?, refusal: String? = nil, link: Link, profileExpiry: Date? = nil,
            live: [DoctorCheckResult] = [], uncodedLock: UncodedLock? = nil
        ) {
            self.name = name
            self.key = key
            self.platform = platform
            self.testDevice = testDevice
            self.expires = expires
            self.refusal = refusal
            self.link = link
            self.profileExpiry = profileExpiry
            self.live = live
            self.uncodedLock = uncodedLock
        }
    }

    /// One app's approved guard rules: `ready`, `unapproved`, `changed` or `unreadable`.
    public struct Guard: Equatable, Sendable {
        public var app: String
        public var state: String

        public init(app: String, state: String) {
            self.app = app
            self.state = state
        }
    }

    /// An ask rule and the allow rules it hides: Claude Code checks ask before allow, so those lines still prompt.
    public struct Shadow: Equatable, Sendable {
        public var ask: PlanBlockingRules.Finding
        public var allows: [PlanBlockingRules.Finding]

        public init(ask: PlanBlockingRules.Finding, allows: [PlanBlockingRules.Finding]) {
            self.ask = ask
            self.allows = allows
        }
    }

    /// Claude Code's settings, read for four keys only, never an env block.
    public struct Harness: Equatable, Sendable {
        /// Nil when no settings file was found; true only from user or managed settings.
        public var denyInsteadOfPrompting: Bool?
        /// Project files that set `denyInsteadOfPrompting`, which Claude Code ignores there.
        public var denyIgnoredIn: [String]
        /// Ask rules that match a command an unattended run uses, with the file each is in.
        public var asks: [PlanBlockingRules.Finding]
        /// Ask rules on raw `adb`, `devicectl` or `simctl`, which a lane should not need.
        public var rawAsks: [PlanBlockingRules.Finding]
        public var shadowed: [Shadow]
        public var autoModeNamesOffsider: Bool?
        public var filesRead: Int

        public init(
            denyInsteadOfPrompting: Bool?, denyIgnoredIn: [String] = [], asks: [PlanBlockingRules.Finding], rawAsks: [PlanBlockingRules.Finding] = [], shadowed: [Shadow] = [],
            autoModeNamesOffsider: Bool?, filesRead: Int
        ) {
            self.denyInsteadOfPrompting = denyInsteadOfPrompting
            self.denyIgnoredIn = denyIgnoredIn
            self.asks = asks
            self.rawAsks = rawAsks
            self.shadowed = shadowed
            self.autoModeNamesOffsider = autoModeNamesOffsider
            self.filesRead = filesRead
        }
    }

    /// A lease the run depends on: one this session holds, or the one on a device `--device` names (nil when it is not leased).
    public struct Lease: Equatable, Sendable {
        public var platform: DevicePlatform
        public var key: String
        public var lease: DeviceLease?
        public var mine: Bool

        public init(platform: DevicePlatform, key: String, lease: DeviceLease?, mine: Bool) {
            self.platform = platform
            self.key = key
            self.lease = lease
            self.mine = mine
        }
    }

    public var window: TimeInterval
    public var now: Date
    public var console: Console
    public var power: Power?
    public var keychainLocked: Bool?
    public var seals: [Seal]
    public var logins: [LoginAsk]
    public var devices: [Device]
    public var waitLock: String?
    public var unattended: String?
    public var guards: [Guard]
    public var harness: Harness
    public var leases: [Lease]
    /// `--lease` or `OFFSIDER_LEASE`, whose leases the run's commands renew.
    public var sessionLabel: String?
    /// Whether an evidence run records this session's captures, so a person step has somewhere to be queued.
    public var runActive: Bool

    public init(
        window: TimeInterval, now: Date, console: Console, power: Power?, keychainLocked: Bool?, seals: [Seal], logins: [LoginAsk], devices: [Device],
        waitLock: String?, unattended: String?, guards: [Guard], harness: Harness, leases: [Lease] = [], sessionLabel: String? = nil, runActive: Bool = true
    ) {
        self.leases = leases
        self.sessionLabel = sessionLabel
        self.runActive = runActive
        self.window = window
        self.now = now
        self.console = console
        self.power = power
        self.keychainLocked = keychainLocked
        self.seals = seals
        self.logins = logins
        self.devices = devices
        self.waitLock = waitLock
        self.unattended = unattended
        self.guards = guards
        self.harness = harness
    }

    public var windowEnd: Date { now.addingTimeInterval(window) }
}

/// The verdicts of `doctor --unattended`, and the commands a person runs before leaving, never run by Offsider.
public enum UnattendedRules {
    public struct Outcome: Equatable, Sendable {
        public var checks: [DoctorCheckResult]
        /// Filled in, one per line, in the order the checks found them.
        public var steps: [String]
    }

    /// The commands an unattended run sends, each as an agent types it, for matching against ask rules.
    public static let runCommands = [
        "offsider screenshot --device <DEVICE_ID>", "offsider describe-ui --device <DEVICE_ID>", "offsider tap --label OK --device <DEVICE_ID>",
        "offsider type hello --device <DEVICE_ID>", "offsider swipe --direction up --device <DEVICE_ID>", "offsider batch --device <DEVICE_ID>",
        "offsider wait --label OK --device <DEVICE_ID>", "offsider assert --label OK --device <DEVICE_ID>", "offsider logs --last 1m --device <DEVICE_ID>",
        "offsider login --device <DEVICE_ID>", "offsider app launch --app <APP_ID> --device <DEVICE_ID>", "offsider permission grant camera --app <APP_ID> --device <DEVICE_ID>",
        "offsider credential signed-out --app <APP_ID> --device <DEVICE_ID>", "offsider wake --device <DEVICE_ID>", "offsider run start <DIR>",
        "offsider session stop --device <DEVICE_ID>", "offsider doctor --device <DEVICE_ID>",
    ]

    /// Raw tools a lane may reach for instead of Offsider; their ask rules stay, since they skip the allowance, so a lane must use Offsider's read instead.
    public static let rawCommands = [
        "adb devices", "adb shell dumpsys battery", "xcrun devicectl list devices", "xcrun simctl list devices booted",
    ]

    /// The line `autoMode.environment` gains, describing Offsider to Claude Code's auto mode.
    public static let autoModeLine = "Offsider (the offsider CLI) drives iOS simulators, Android emulators and allowed USB test devices on this Mac for app testing; it refuses steps that need a person by itself."

    public static let initRulesOnly = "offsider init --rules-only"

    /// `steps`, led by the one `init` command that repairs the host's `install.rules` or `install.hook` when either warns: it rewrites the rules and the hook itself.
    public static func beforeYouLeave(_ steps: [String], hostChecks: [DoctorCheckResult]) -> [String] {
        let stale = hostChecks.filter { ($0.id == .installRules || $0.id == .installHook) && ($0.status == .warn || $0.status == .fail) }
        guard !stale.isEmpty else { return steps }
        let retires = stale.contains { $0.hint == AgentPermissionRules.retireHint }
        let first = retires ? AgentPermissionRules.retireCommand : initRulesOnly
        return [first] + steps.filter { $0 != initRulesOnly && $0 != AgentPermissionRules.retireCommand }
    }

    public static func outcome(_ facts: UnattendedFacts, timeZone: TimeZone = .current) -> Outcome {
        var checks: [DoctorCheckResult] = []
        var steps: [String] = []
        func add(_ id: DoctorCheckID, _ status: CheckStatus, _ detail: String, hint: String? = nil, step: String? = nil) {
            checks.append(DoctorCheckResult(id: id, status: status, detail: detail, hint: hint))
            if let step, !steps.contains(step) { steps.append(step) }
        }
        let end = ProcessStamp.timestamp(facts.windowEnd)
        let window = UnattendedWindow.text(facts.window)

        switch facts.console {
        case .onConsole: add(.unattendedSession, .pass, "Logged in at this Mac's screen; lock it, do not log out")
        case .offConsole:
            add(.unattendedSession, .fail, "This session is not the one on the Mac's screen, so Touch ID, the display and the iPhone screen stream are not its own", hint: "Switch back to this user at the Mac, then lock the screen.")
        case .none:
            add(.unattendedSession, .fail, "No GUI login session (ssh or a daemon): simulators, the iPhone screen stream and the Keychain need one", hint: "Log in at the Mac, then lock the screen; never log out.")
        }

        if let power = facts.power {
            let sleeps = (power.systemSleep ?? 0) != 0 && !power.preventsSystemSleep
            let phones = facts.devices.contains { $0.platform == .ios }
            let dark = (power.displaySleep ?? 0) != 0 && !power.preventsDisplaySleep
            if sleeps {
                add(.unattendedSleep, .fail, "The Mac sleeps after \(power.systemSleep ?? 0) min idle, which stops every device session", hint: "Keep it awake on power for the window.", step: "sudo pmset -c sleep 0")
            } else if dark, phones {
                add(.unattendedSleep, .warn, "The display sleeps after \(power.displaySleep ?? 0) min, and an iPhone's screen stream stops with it, so screenshots fall back to about 2 s each", step: "nohup caffeinate -d -t \(Int(facts.window)) >/dev/null 2>&1 &")
            } else {
                add(.unattendedSleep, .pass, "The Mac stays awake\(dark ? "; the display may sleep" : "")")
            }
        } else {
            add(.unattendedSleep, .skip, "Sleep settings could not be read")
        }

        let broken = facts.seals.filter { $0.problem != nil }
        if facts.keychainLocked == true {
            add(.unattendedKeychain, .fail, "The login Keychain is locked, so saved logins and unlock codes cannot be read", hint: "Unlock it: log in at the Mac, then lock the screen.")
        } else if let seal = broken.first {
            add(.unattendedKeychain, .fail, "The \(seal.name) seal could not be read (\(seal.problem ?? "")), so every phone is refused", hint: "Unlock the login Keychain, then run doctor again.")
        } else {
            add(.unattendedKeychain, .pass, "The login Keychain is unlocked and its seals read without a prompt")
        }

        if facts.logins.isEmpty {
            add(.unattendedLogins, .pass, "No saved login asks a person before it types")
        }
        for login in facts.logins {
            let who = "\(login.name) for \(login.app)"
            if login.always {
                add(.unattendedLogins, .warn, "\(who) is saved with --confirm-always, so it asks a person on every device", hint: "Save it again without --confirm-always if no person needs to approve it.")
            } else {
                add(.unattendedLogins, .warn, "\(who) asks a person on \(login.phones.joined(separator: ", ")), which \(login.phones.count == 1 ? "is not a test device" : "are not test devices")")
            }
        }

        for device in facts.devices {
            deviceChecks(device, now: facts.now, end: facts.windowEnd, endText: end, window: window, add: add)
        }
        for lease in facts.leases {
            leaseCheck(lease, facts: facts, endText: end, add: add)
        }

        if let wait = facts.waitLock, let seconds = Int(wait), seconds > 0 {
            add(.unattendedWaitLock, .pass, "OFFSIDER_WAIT_LOCK=\(seconds): a busy device is waited for")
        } else {
            add(.unattendedWaitLock, .warn, "OFFSIDER_WAIT_LOCK is not set, so a device another session holds fails at once with device_busy", hint: "Set OFFSIDER_WAIT_LOCK=120 in the run's environment.")
        }
        if UnattendedMode.isOn(facts.unattended), facts.runActive {
            add(.unattendedVariable, .pass, "OFFSIDER_UNATTENDED is on: person gates refuse at once and are queued in the run")
        } else if UnattendedMode.isOn(facts.unattended) {
            add(
                .unattendedVariable, .warn, "OFFSIDER_UNATTENDED is on, but no run is recording, so a person gate refuses and nothing keeps the step for the morning",
                hint: "From the agent's own session, run `offsider run start offsider-run` before the run begins; each refused step is kept in its manifest."
            )
        } else {
            add(.unattendedVariable, .warn, "OFFSIDER_UNATTENDED is off, so a Touch ID sheet or guard ask waits up to 5 minutes for nobody", hint: "Set OFFSIDER_UNATTENDED=1 in the run's environment.")
        }

        if facts.guards.isEmpty { add(.unattendedGuard, .pass, "No app guard rules") }
        for rules in facts.guards {
            switch rules.state {
            case "ready": add(.unattendedGuard, .pass, "\(rules.app): approved rules in force")
            case "broken": add(.unattendedGuard, .fail, "\(rules.app) Input to every guarded app stops until it is fixed", hint: "Fix the file, or move it aside.")
            case "unreadable": add(.unattendedGuard, .fail, "\(rules.app): the guard seal could not be read, so input to it stops", hint: "Unlock the login Keychain, then run doctor again.")
            default:
                let why = rules.state == "changed" ? "were changed outside Offsider" : "are not approved yet"
                add(.unattendedGuard, .fail, "\(rules.app): its guard rules \(why), so input to it stops", step: GuardReport.approveCommand(app: rules.app))
            }
        }

        harnessChecks(facts.harness, add: add)
        return Outcome(checks: checks, steps: steps)
    }

    private static func deviceChecks(
        _ device: UnattendedFacts.Device, now: Date, end: Date, endText: String, window: String, add: (DoctorCheckID, CheckStatus, String, String?, String?) -> Void
    ) {
        let name = "\(device.name) (\(device.key))"
        let allow = DeviceAddPlanText.command(key: device.key)
        if let refusal = device.refusal {
            add(.unattendedDevice, .fail, "\(name): refused now (\(refusal))", nil, allow)
            return
        }
        if let expires = device.expires, expires < end {
            add(.unattendedDevice, .fail, "\(name): allowed until \(ProcessStamp.timestamp(expires)), before the window ends at \(endText)", nil, allow)
        }
        switch device.link {
        case .usb: break
        case .wifi: add(.unattendedDevice, .fail, "\(name): connected over Wi-Fi; Offsider drives a device over USB only", "Connect it with a cable.", nil)
        case .absent: add(.unattendedDevice, .fail, "\(name): not connected", "Connect it with a cable and unlock it.", nil)
        case .unknown: add(.unattendedDevice, .warn, "\(name): its connection could not be read, as when no adb server is running", "Run `offsider devices`, then doctor again.", nil)
        }
        if !device.testDevice {
            add(.unattendedDevice, .warn, "\(name): not a test device, so wake --unlock, guard asks and logins that confirm need a person", nil, nil)
        }
        if let profile = device.profileExpiry, profile < end {
            add(.unattendedDevice, .fail, "\(name): the runner's provisioning profile \(profile <= now ? "expired" : "expires") \(ProcessStamp.timestamp(profile)), inside the \(window) window", nil, "offsider runner build --device \(device.key)")
        }
        if let lock = device.uncodedLock {
            let risk = lock.name.map { "has a \($0) and no saved code, so if it sleeps or locks a person must unlock it" }
                ?? "Offsider could not read whether it has a PIN, pattern or password, so if it sleeps or locks a person may have to unlock it"
            add(
                .unattendedDevice, .warn, "\(name): \(risk)",
                lock.stayAwakeOn ? "Leave stay awake on until the run ends." : "Run `offsider stay-awake on --device \(device.key)`.",
                lock.takesCode ? UnlockCodeScreen.setCommand(device.key) : nil
            )
        }
        for check in device.live where check.status != .pass && check.status != .skip {
            add(check.id, check.status, "\(name): \(check.detail)", check.hint, nil)
        }
        if device.expires.map({ $0 >= end }) ?? true, device.link == .usb, device.testDevice, device.profileExpiry.map({ $0 >= end }) ?? true,
           device.uncodedLock == nil, !device.live.contains(where: { $0.status == .fail || $0.status == .warn }) {
            add(.unattendedDevice, .pass, "\(name): wired, a test device, allowed past the window", nil, nil)
        }
    }

    /// `--ttl` minutes that cover the window from now, at most the 24 hours a lease may last.
    static func ttlCovering(_ window: TimeInterval) -> Int {
        min(DeviceLease.minutes.upperBound, Int((window / 60).rounded(.up)))
    }

    /// A lease that ends inside the window fails unless the run's commands renew it; one another session holds, or none, warns.
    private static func leaseCheck(_ held: UnattendedFacts.Lease, facts: UnattendedFacts, endText: String, add: (DoctorCheckID, CheckStatus, String, String?, String?) -> Void) {
        let ttl = ttlCovering(facts.window)
        let longer = facts.window > TimeInterval(DeviceLease.minutes.upperBound * 60)
            ? "A lease lasts at most 24 h: set \(DeviceLeaseRules.sessionVariable) to its label in the run's environment so its commands renew it." : nil
        func setCommand(_ label: String) -> String {
            "offsider lease set --device \(held.key) --label \(DeviceLeaseRules.shellQuoted(label)) --ttl \(ttl)"
        }
        guard let lease = held.lease else {
            let label = facts.sessionLabel ?? "unattended run"
            let owned = facts.sessionLabel == nil
                ? "Set \(DeviceLeaseRules.sessionVariable)=\(DeviceLeaseRules.shellQuoted(label)) in the run's environment too, so its commands own and renew the lease." : longer
            add(.unattendedLease, .warn, "\(held.key): not leased, so another session may take it mid run", owned, setCommand(label))
            return
        }
        let label = "'\(lease.label)'"
        let until = ProcessStamp.timestamp(lease.expires)
        guard held.mine else {
            add(.unattendedLease, .warn, "\(held.key): leased to \(label) by another session until \(until)", "Choose another device from `offsider devices`, or pass --lease with the lease's label if it is yours.", nil)
            return
        }
        if lease.expires >= facts.windowEnd {
            add(.unattendedLease, .pass, "\(held.key): leased to \(label) until \(until), past the window", nil, nil)
        } else if facts.sessionLabel == lease.label {
            add(.unattendedLease, .pass, "\(held.key): leased to \(label) until \(until); commands under \(DeviceLeaseRules.sessionVariable) renew it by \(lease.renewalMinutes) min before it ends", nil, nil)
        } else {
            add(.unattendedLease, .fail, "\(held.key): leased to \(label) until \(until), before the window ends at \(endText)", longer, setCommand(lease.label))
        }
    }

    private static func harnessChecks(_ harness: UnattendedFacts.Harness, add: (DoctorCheckID, CheckStatus, String, String?, String?) -> Void) {
        guard harness.filesRead > 0 else {
            add(.unattendedPrompts, .skip, "No Claude Code settings found", nil, nil)
            return
        }
        let denyLine = #""permissions": { "denyInsteadOfPrompting": true }"#
        if harness.denyInsteadOfPrompting != true, let file = harness.denyIgnoredIn.first {
            add(
                .unattendedPrompts, .warn,
                "permissions.denyInsteadOfPrompting is set only in \(TerminalText.line(file, cap: 200, keepsTab: false)), which Claude Code ignores for this key, so one approval prompt can stall the run",
                "Set it in ~/.claude/settings.json; Claude Code reads it from user or managed settings only.", denyLine
            )
        } else if harness.denyInsteadOfPrompting != true {
            add(.unattendedPrompts, .warn, "permissions.denyInsteadOfPrompting is off in ~/.claude/settings.json, so one approval prompt can stall the run", nil, denyLine)
        }
        let shadows = harness.shadowed.filter { !harness.asks.contains($0.ask) }
        for ask in harness.rawAsks where !shadows.contains(where: { $0.ask == ask }) {
            add(.unattendedPrompts, .warn, "\(TerminalText.line(ask.file, cap: 200, keepsTab: false)) asks before \(TerminalText.quoted(ask.rule, cap: 200)), so a lane that calls it raw stalls; keep the rule and have lanes use `offsider devices --booted --json` and `offsider doctor --device <id>`", nil, nil)
        }
        let initOwn = Set(AgentPermissionRules.rules.map(\.claudePattern))
        for shadow in shadows {
            let file = TerminalText.line(shadow.ask.file, cap: 200, keepsTab: false)
            let rule = TerminalText.quoted(shadow.ask.rule, cap: 200)
            let first = shadow.allows[0]
            let more = shadow.allows.count > 1 ? " and \(shadow.allows.count - 1) more" : ""
            let detail = "\(file) asks before \(rule), and ask beats allow, so \(TerminalText.line(first.file, cap: 200, keepsTab: false))'s allow \(TerminalText.quoted(first.rule, cap: 200))\(more) never fires where they overlap, so the line still prompts"
            if isRaw(shadow.ask.rule) {
                add(.unattendedPrompts, .warn, detail, "Keep the ask rule and swap the raw call for Offsider's read, such as `offsider devices --booted --json` or `offsider doctor --device <id>`.", nil)
            } else if initOwn.contains(shadow.ask.rule) {
                add(.unattendedPrompts, .warn, detail, "Keep the ask rule: `offsider init` adds it and puts it back, so keep that command out of unattended lanes.", nil)
            } else {
                add(.unattendedPrompts, .warn, detail, nil, "Remove \(rule) from permissions.ask in \(shadow.ask.file)")
            }
        }
        for ask in harness.asks {
            let file = TerminalText.line(ask.file, cap: 200, keepsTab: false)
            let rule = TerminalText.quoted(ask.rule, cap: 200)
            if initOwn.contains(ask.rule) {
                add(.unattendedPrompts, .warn, "\(file) asks before \(rule), a command the run uses; `offsider init` adds it and puts it back, so keep it and keep that command out of unattended lanes", nil, nil)
            } else {
                add(.unattendedPrompts, .warn, "\(file) asks before \(rule), a command the run uses", nil, "Remove \(rule) from permissions.ask in \(ask.file)")
            }
        }
        if harness.denyInsteadOfPrompting == true, harness.asks.isEmpty, harness.rawAsks.isEmpty, shadows.isEmpty {
            add(.unattendedPrompts, .pass, "No approval prompt waits on the commands the run uses", nil, nil)
        }
        if harness.autoModeNamesOffsider == true {
            add(.unattendedAutoMode, .pass, "autoMode.environment describes Offsider", nil, nil)
        } else {
            add(.unattendedAutoMode, .warn, "autoMode.environment does not describe Offsider, so auto mode may stop on its commands", nil, #""autoMode": { "environment": [""# + autoModeLine + #""] }"#)
        }
    }

    /// An ask rule on raw `adb`, `devicectl` or `simctl`, which Offsider's own reads replace.
    static func isRaw(_ rule: String) -> Bool {
        rawCommands.contains { PlanBlockingRules.claudeMatches(rule, command: $0) }
            || ["adb", "devicectl", "simctl"].contains { tool in rule.split(whereSeparator: { $0 == " " || $0 == "(" || $0 == "/" || $0 == ":" }).contains { $0 == tool } }
    }
}

extension AwakeReading {
    /// Neither lock settings nor the keyguard said whether a credential is set, which is not the same as none.
    public var lockUnread: Bool { credential == nil && keyguardSecure == nil }
}

/// The leases `doctor --unattended` checks against its window.
public enum UnattendedLeases {
    /// With `scope`, the lease on each device `--device` named, leased or not; without, every live lease this session holds.
    public static func facts(
        scope: [(platform: DevicePlatform, key: String)]?, store: DeviceLeaseStore, sessionLabel: String?, ancestors: [ProcessIdentity], processes: ProcessTable, now: Date
    ) -> [UnattendedFacts.Lease] {
        func mine(_ lease: DeviceLease) -> Bool {
            DeviceLeaseRules.ownership(of: lease, sessionLabel: sessionLabel, ancestors: ancestors, processes: processes) == .thisSession
        }
        guard let scope else {
            return store.all(now: now).filter { mine($0.lease) }.map { UnattendedFacts.Lease(platform: $0.platform, key: $0.key, lease: $0.lease, mine: true) }
        }
        return scope.map { target in
            let lease = store.lease(platform: target.platform, key: target.key, now: now)
            return UnattendedFacts.Lease(platform: target.platform, key: target.key, lease: lease, mine: lease.map(mine) ?? false)
        }
    }
}

/// The command a person runs to allow a device again, as `devices add --plan` would fill it.
public enum DeviceAddPlanText {
    public static func command(key: String) -> String {
        "offsider devices add --device \(key)"
    }
}

/// Parses `pmset -g` and `pmset -g assertions`.
public enum UnattendedPower {
    public static func parse(settings: String, assertions: String) -> UnattendedFacts.Power? {
        func minutes(_ key: String) -> Int? {
            settings.split(whereSeparator: \.isNewline).lazy.compactMap { line -> Int? in
                let words = line.split(separator: " ", omittingEmptySubsequences: true)
                guard words.count >= 2, words[0] == key else { return nil }
                return Int(words[1])
            }.first
        }
        func held(_ key: String) -> Bool {
            assertions.split(whereSeparator: \.isNewline).contains { line in
                let words = line.split(separator: " ", omittingEmptySubsequences: true)
                return words.count >= 2 && words[0] == key && words[1] != "0"
            }
        }
        let system = minutes("sleep")
        let display = minutes("displaysleep")
        guard system != nil || display != nil else { return nil }
        return UnattendedFacts.Power(
            systemSleep: system, displaySleep: display,
            preventsSystemSleep: held("PreventUserIdleSystemSleep") || held("PreventSystemSleep"),
            preventsDisplaySleep: held("PreventUserIdleDisplaySleep")
        )
    }
}
