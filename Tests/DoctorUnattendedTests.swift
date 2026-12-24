import ArgumentParser
import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

@Suite("doctor --unattended")
@MainActor
struct DoctorUnattendedTests {
    static let now = PolicyFixtures.now

    static func facts(
        devices: [UnattendedFacts.Device] = [], logins: [UnattendedFacts.LoginAsk] = [], guards: [UnattendedFacts.Guard] = [],
        power: UnattendedFacts.Power? = UnattendedFacts.Power(systemSleep: 0, displaySleep: 0, preventsSystemSleep: false, preventsDisplaySleep: false),
        harness: UnattendedFacts.Harness = UnattendedFacts.Harness(denyInsteadOfPrompting: true, asks: [], autoModeNamesOffsider: true, filesRead: 1),
        environment: (wait: String?, unattended: String?) = ("120", "1"), console: UnattendedFacts.Console = .onConsole, locked: Bool? = false
    ) -> UnattendedFacts {
        UnattendedFacts(
            window: 8 * 3_600, now: now, console: console, power: power, keychainLocked: locked,
            seals: [UnattendedFacts.Seal(name: "device allow-list", problem: nil)], logins: logins, devices: devices,
            waitLock: environment.wait, unattended: environment.unattended, guards: guards, harness: harness
        )
    }

    static func device(expires: Date? = now.addingTimeInterval(86_400), link: UnattendedFacts.Link = .usb, test: Bool = true, profile: Date? = nil, live: [DoctorCheckResult] = []) -> UnattendedFacts.Device {
        UnattendedFacts.Device(name: "Test Pixel", key: "ZY22FAKE01", platform: .android, testDevice: test, expires: expires, link: link, profileExpiry: profile, live: live)
    }

    static func statuses(_ outcome: UnattendedRules.Outcome, _ id: DoctorCheckID) -> [CheckStatus] {
        outcome.checks.filter { $0.id == id }.map(\.status)
    }

    @Test("the preflight's own checks are the listed set, each with the unattended. prefix, and every one it emits is a member or a device probe's")
    func preflightSet() {
        #expect(DoctorCheckID.unattendedPreflight.map(\.rawValue) == [
            "unattended.session", "unattended.sleep", "unattended.keychain", "unattended.logins", "unattended.device", "unattended.lease", "unattended.wait-lock",
            "unattended.variable", "unattended.guard", "unattended.prompts", "unattended.auto-mode",
        ])
        let prefixed = DoctorCheckID.allCases.filter { $0.rawValue.hasPrefix("unattended.") }
        #expect(prefixed == DoctorCheckID.unattendedPreflight)
        let live = [DoctorCheckResult(id: .androidDeviceStayAwake, status: .warn, detail: "Off")]
        let outcome = UnattendedRules.outcome(Self.facts(devices: [Self.device(live: live)], environment: (nil, nil)))
        #expect(outcome.checks.allSatisfy { $0.id.isUnattendedPreflight || $0.id.isPerAndroidDevice || $0.id.isPerIOSDevice })
    }

    @Test("--for takes 10 minutes to 7 days in m, h or d, and nothing else", arguments: [
        ("30m", 1_800.0), ("8h", 28_800.0), ("2d", 172_800.0), ("7d", 604_800.0), ("9m", nil), ("8d", nil), ("8", nil), ("h", nil), ("-1h", nil), ("1w", nil),
    ] as [(String, TimeInterval?)])
    func window(text: String, seconds: TimeInterval?) {
        #expect(UnattendedWindow.parse(text) == seconds)
    }

    @Test("a ready Mac with a wired test device passes and leaves nothing to run")
    func ready() {
        let outcome = UnattendedRules.outcome(Self.facts(devices: [Self.device()]))
        #expect(outcome.checks.allSatisfy { $0.status == .pass })
        #expect(outcome.steps.isEmpty)
        #expect(Doctor.unattendedSteps(outcome.steps) == "Nothing to run before you leave.\n")
    }

    @Test("each gap becomes a named check, and every fix a person applies is one filled-in line, in order")
    func gaps() {
        let facts = Self.facts(
            devices: [Self.device(expires: Self.now.addingTimeInterval(3_600)), Self.device(link: .absent, test: false)],
            logins: [UnattendedFacts.LoginAsk(app: "com.mpalmes.offsider.playground.rn", name: "tester", always: true, phones: [])],
            guards: [UnattendedFacts.Guard(app: "com.mpalmes.offsider.playground.rn", state: "unapproved")],
            power: UnattendedFacts.Power(systemSleep: 10, displaySleep: 5, preventsSystemSleep: false, preventsDisplaySleep: false),
            harness: UnattendedFacts.Harness(
                denyInsteadOfPrompting: false, asks: [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: "Bash(offsider permission:*)")], autoModeNamesOffsider: false,
                filesRead: 1
            ),
            environment: (nil, nil)
        )
        let outcome = UnattendedRules.outcome(facts)
        #expect(Self.statuses(outcome, .unattendedSleep) == [.fail])
        #expect(Self.statuses(outcome, .unattendedDevice).contains(.fail))
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.detail.contains("before the window ends") })
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.detail.contains("not connected") })
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.detail.contains("not a test device") })
        #expect(outcome.checks.contains { $0.id == .unattendedLogins && $0.detail.contains("--confirm-always") })
        #expect(Self.statuses(outcome, .unattendedWaitLock) == [.warn])
        #expect(Self.statuses(outcome, .unattendedVariable) == [.warn])
        #expect(Self.statuses(outcome, .unattendedGuard) == [.fail])
        #expect(outcome.steps == [
            "sudo pmset -c sleep 0",
            "offsider devices add --device ZY22FAKE01",
            "offsider guard approve --app com.mpalmes.offsider.playground.rn",
            #""permissions": { "denyInsteadOfPrompting": true }"#,
            "Remove \"Bash(offsider permission:*)\" from permissions.ask in ~/.claude/settings.json",
            #""autoMode": { "environment": [""# + UnattendedRules.autoModeLine + #""] }"#,
        ])
        #expect(Doctor.unattendedSteps(outcome.steps).hasPrefix("Before you leave, run or apply:\n  sudo pmset -c sleep 0\n"))
    }

    static func phone(_ credential: String?, code: UnlockCodeFact?, stayAwake: PowerSources = []) -> AndroidDeviceFacts {
        var facts = AndroidDeviceFacts(id: "ZY22FAKE01", serial: "ZY22FAKE01", state: .booted)
        facts.awake = AwakeReading(screen: .on, lockScreen: .hidden, credential: credential, stayAwake: stayAwake)
        facts.unlockCode = code
        return facts
    }

    @Test("a phone with a PIN or password and no saved code warns that a sleep or lock needs a person, naming stay-awake and the command that saves the code")
    func lockWithNoCode() throws {
        var device = Self.device()
        device.uncodedLock = try #require(UnattendedFacts.UncodedLock(Self.phone("pin", code: UnlockCodeFact(saved: false, lastAttempt: nil))))
        let outcome = UnattendedRules.outcome(Self.facts(devices: [device]))
        let check = try #require(outcome.checks.first { $0.id == .unattendedDevice })
        #expect(Self.statuses(outcome, .unattendedDevice) == [.warn])
        #expect(check.detail == "Test Pixel (ZY22FAKE01): has a PIN and no saved code, so if it sleeps or locks a person must unlock it")
        #expect(check.hint == "Run `offsider stay-awake on --device ZY22FAKE01`.")
        #expect(outcome.steps == ["offsider unlock-code set --device ZY22FAKE01"])
    }

    @Test("with stay awake on already the warning stays without naming it again, and a pattern offers no code to save")
    func lockWithNoCodeVariants() throws {
        var device = Self.device()
        device.uncodedLock = UnattendedFacts.UncodedLock(Self.phone("pattern", code: UnlockCodeFact(saved: false, lastAttempt: nil), stayAwake: [.usb]))
        let outcome = UnattendedRules.outcome(Self.facts(devices: [device]))
        let check = try #require(outcome.checks.first { $0.id == .unattendedDevice })
        #expect(check.status == .warn && check.detail.contains("has a pattern"))
        #expect(check.hint?.contains("stay-awake on") == false)
        #expect(outcome.steps.isEmpty)
    }

    @Test("a lock Offsider could not read warns that it could not tell, never passes, and offers no code to save")
    func lockNotRead() throws {
        var noState = Self.phone(nil, code: nil)
        noState.awake = nil
        for facts in [Self.phone(nil, code: nil), noState] {
            var device = Self.device()
            device.uncodedLock = UnattendedFacts.UncodedLock(facts)
            let outcome = UnattendedRules.outcome(Self.facts(devices: [device]))
            #expect(Self.statuses(outcome, .unattendedDevice) == [.warn])
            let check = try #require(outcome.checks.first { $0.id == .unattendedDevice })
            #expect(check.detail.contains("Offsider could not read whether it has a PIN, pattern or password"))
            #expect(check.hint == "Run `offsider stay-awake on --device ZY22FAKE01`.")
            #expect(outcome.steps.isEmpty)
        }
        noState.state = .offline
        #expect(UnattendedFacts.UncodedLock(noState) == nil)
    }

    @Test("a saved code, no lock, or a Keychain that could not say gives no such warning", arguments: [
        ("pin", UnlockCodeFact(saved: true, lastAttempt: nil)), ("none", nil),
        ("pin", UnlockCodeFact(saved: false, lastAttempt: nil, unreadable: "the login Keychain is locked")),
    ] as [(String, UnlockCodeFact?)])
    func lockNotUncoded(credential: String, code: UnlockCodeFact?) {
        #expect(UnattendedFacts.UncodedLock(Self.phone(credential, code: code)) == nil)
    }

    @Test("a stale install.rules or install.hook puts the one init command first, once, ahead of the hand edits")
    func initLeadsWhenRulesOrHookWarn() {
        let edits = [#""permissions": { "denyInsteadOfPrompting": true }"#, "offsider init --rules-only"]
        let hook = DoctorCheckResult(id: .installHook, status: .warn, detail: "older hook", hint: "Run offsider init --rules-only.")
        let rules = DoctorCheckResult(id: .installRules, status: .warn, detail: "lacks rules", hint: "Run offsider init --rules-only.")
        let passing = DoctorCheckResult(id: .installHook, status: .pass, detail: "ok")
        #expect(UnattendedRules.beforeYouLeave(edits, hostChecks: [hook]) == ["offsider init --rules-only", #""permissions": { "denyInsteadOfPrompting": true }"#])
        #expect(UnattendedRules.beforeYouLeave([], hostChecks: [rules, hook]) == ["offsider init --rules-only"])
        #expect(UnattendedRules.beforeYouLeave(["sudo pmset -c sleep 0"], hostChecks: [passing]) == ["sudo pmset -c sleep 0"])
        let retiring = DoctorCheckResult(id: .installRules, status: .warn, detail: AgentPermissionRules.retireNote, hint: AgentPermissionRules.retireHint)
        #expect(UnattendedRules.beforeYouLeave([], hostChecks: [retiring, hook]) == [AgentPermissionRules.retireCommand])
        #expect(UnattendedRules.beforeYouLeave(edits, hostChecks: [retiring]) == [AgentPermissionRules.retireCommand, #""permissions": { "denyInsteadOfPrompting": true }"#])
    }

    @Test("an ask rule an earlier init wrote and init now retires is offered for removal")
    func retiredInitAsk() throws {
        let retired = try #require(AgentPermissionRules.replacedRules.first { $0.decision == .ask && !AgentPermissionRules.rules.contains($0) }).claudePattern
        let harness = UnattendedFacts.Harness(denyInsteadOfPrompting: true, asks: [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: retired)], autoModeNamesOffsider: true, filesRead: 1)
        let outcome = UnattendedRules.outcome(Self.facts(devices: [Self.device()], harness: harness))
        #expect(outcome.steps.contains("Remove \"\(retired)\" from permissions.ask in ~/.claude/settings.json"))
    }

    @Test("an init rule that asks is flagged but never offered for removal, a broken guard file fails, and an unread link warns")
    func reviewCases() throws {
        let initRule = try #require(AgentPermissionRules.rules.first { $0.decision == .ask }).claudePattern
        let harness = UnattendedFacts.Harness(denyInsteadOfPrompting: true, asks: [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: initRule)], autoModeNamesOffsider: true, filesRead: 1)
        let outcome = UnattendedRules.outcome(Self.facts(
            devices: [Self.device(link: .unknown)], guards: [UnattendedFacts.Guard(app: "Could not read /repo/offsider.guard.json: bad.", state: "broken")], harness: harness
        ))
        #expect(outcome.checks.contains { $0.id == .unattendedPrompts && $0.detail.contains("`offsider init` adds it") })
        #expect(!outcome.steps.contains { $0.hasPrefix("Remove") })
        #expect(outcome.checks.contains { $0.id == .unattendedGuard && $0.status == .fail && $0.detail.hasPrefix("Could not read /repo/offsider.guard.json") })
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.status == .warn && $0.detail.contains("no adb server") })
    }

    @Test("no GUI session, a locked Keychain and an unreadable seal each fail by name")
    func hostFailures() {
        let outcome = UnattendedRules.outcome(Self.facts(console: .none, locked: true))
        #expect(Self.statuses(outcome, .unattendedSession) == [.fail])
        #expect(outcome.checks.first { $0.id == .unattendedKeychain }?.detail.contains("locked") == true)
        var unreadable = Self.facts()
        unreadable.seals = [UnattendedFacts.Seal(name: "device allow-list", problem: "the login Keychain is locked")]
        #expect(UnattendedRules.outcome(unreadable).checks.first { $0.id == .unattendedKeychain }?.detail.contains("device allow-list seal could not be read") == true)
    }

    @Test("a display that sleeps only matters with an iPhone, whose screen stream stops with it")
    func displaySleep() {
        let dark = UnattendedFacts.Power(systemSleep: 0, displaySleep: 10, preventsSystemSleep: false, preventsDisplaySleep: false)
        #expect(Self.statuses(UnattendedRules.outcome(Self.facts(devices: [Self.device()], power: dark)), .unattendedSleep) == [.pass])
        var iphone = Self.device()
        iphone.platform = .ios
        let outcome = UnattendedRules.outcome(Self.facts(devices: [iphone], power: dark))
        #expect(Self.statuses(outcome, .unattendedSleep) == [.warn])
        #expect(outcome.steps == ["nohup caffeinate -d -t 28800 >/dev/null 2>&1 &"])
    }

    @Test("an iPhone runner profile that ends inside the window fails with the rebuild a person runs")
    func profileInsideWindow() {
        var iphone = Self.device(profile: Self.now.addingTimeInterval(3_600))
        iphone.platform = .ios
        let outcome = UnattendedRules.outcome(Self.facts(devices: [iphone]))
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.status == .fail && $0.detail.contains("provisioning profile") })
        #expect(outcome.steps == ["offsider runner build --device ZY22FAKE01"])
    }

    @Test("a device probe's warnings join under the device's name, and its passes stay out")
    func liveChecks() {
        let live = [
            DoctorCheckResult(id: .androidDeviceStayAwake, status: .warn, detail: "Off: the screen turns off after 30 s", hint: "Run `offsider stay-awake on --device ZY22FAKE01`."),
            DoctorCheckResult(id: .androidDeviceLock, status: .pass, detail: "No PIN"),
        ]
        let outcome = UnattendedRules.outcome(Self.facts(devices: [Self.device(live: live)]))
        #expect(outcome.checks.contains { $0.id == .androidDeviceStayAwake && $0.detail == "Test Pixel (ZY22FAKE01): Off: the screen turns off after 30 s" })
        #expect(!outcome.checks.contains { $0.id == .androidDeviceLock })
        #expect(!outcome.checks.contains { $0.id == .unattendedDevice && $0.status == .pass })
    }

    @Test("pmset's sleep minutes and the assertions that hold sleep off are read")
    func power() {
        let settings = " displaysleep         10\n sleep                1 (sleep prevented by caffeinate)\n disksleep            10\n"
        let assertions = "Assertion status system-wide:\n   PreventUserIdleDisplaySleep    0\n   PreventUserIdleSystemSleep     1\npid 412(caffeinate): [0x1] 00:01:00 PreventUserIdleSystemSleep named: \"caffeinate\"\n"
        #expect(UnattendedPower.parse(settings: settings, assertions: assertions) == UnattendedFacts.Power(systemSleep: 1, displaySleep: 10, preventsSystemSleep: true, preventsDisplaySleep: false))
        #expect(UnattendedPower.parse(settings: "", assertions: "") == nil)
    }

    @Test("settings are read for their permission and auto mode keys only: an env block's token never reaches the report")
    func harness() throws {
        let user = Data(#"{"env":{"API_TOKEN":"sk-secret-value"},"permissions":{"ask":["Bash(adb:*)","Bash(offsider permission:*)","Bash(offsider screenshot * --no-mask-secure*)"],"denyInsteadOfPrompting":false},"autoMode":{"environment":["Trusted repo: offsider drives test devices"]}}"#.utf8)
        let managed = Data(#"{"permissions":{"denyInsteadOfPrompting":true}}"#.utf8)
        let read = UnattendedHarness.read([.init(shown: "~/.claude/settings.json", data: user, scope: .user), .init(shown: "/Library/managed-settings.json", data: managed, scope: .managed)])
        #expect(read.denyInsteadOfPrompting == true)
        #expect(read.asks == [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: "Bash(offsider permission:*)")])
        #expect(read.rawAsks == [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: "Bash(adb:*)")])
        #expect(read.autoModeNamesOffsider == true)
        let outcome = UnattendedRules.outcome(Self.facts(harness: read))
        #expect(!(outcome.checks.map(\.detail) + outcome.steps).joined().contains("sk-secret-value"))
        #expect(outcome.checks.contains { $0.id == .unattendedPrompts && $0.detail.contains("Bash(adb:*)") && $0.detail.contains("offsider devices --booted --json") })
        #expect(!outcome.steps.contains { $0.contains("adb") })
        #expect(UnattendedHarness.read([]).filesRead == 0)
        #expect(UnattendedHarness.read([.init(shown: "x", data: Data("not json".utf8), scope: .user)]).denyInsteadOfPrompting == nil)
    }

    static func file(_ shown: String, _ json: String, _ scope: UnattendedHarness.Scope) -> UnattendedHarness.File {
        UnattendedHarness.File(shown: shown, data: Data(json.utf8), scope: scope)
    }

    @Test("denyInsteadOfPrompting counts from user or managed settings only, and a project copy is named with where it belongs")
    func denyScope() {
        let on = #"{"permissions":{"denyInsteadOfPrompting":true}}"#
        let off = #"{"permissions":{"denyInsteadOfPrompting":false}}"#
        let projectOnly = UnattendedHarness.read([Self.file("~/.claude/settings.json", "{}", .user), Self.file("~/repo/.claude/settings.json", on, .project)])
        #expect(projectOnly.denyInsteadOfPrompting == false)
        #expect(projectOnly.denyIgnoredIn == ["~/repo/.claude/settings.json"])
        let outcome = UnattendedRules.outcome(Self.facts(harness: projectOnly))
        let check = outcome.checks.first { $0.id == .unattendedPrompts }
        #expect(check?.status == .warn)
        #expect(check?.detail.contains("set only in ~/repo/.claude/settings.json") == true)
        #expect(check?.hint?.contains("~/.claude/settings.json") == true)
        #expect(outcome.steps.filter { !$0.hasPrefix(#""autoMode""#) } == [#""permissions": { "denyInsteadOfPrompting": true }"#])

        #expect(UnattendedHarness.read([Self.file("~/.claude/settings.json", on, .user), Self.file("/Library/managed-settings.json", off, .managed)]).denyInsteadOfPrompting == true)
        let both = UnattendedHarness.read([Self.file("~/.claude/settings.json", on, .user), Self.file("~/repo/.claude/settings.local.json", on, .project)])
        #expect(both.denyInsteadOfPrompting == true)
        #expect(both.denyIgnoredIn.isEmpty)
        #expect(UnattendedRules.outcome(Self.facts(harness: both)).checks.contains { $0.id == .unattendedPrompts && $0.status == .pass })
    }

    @Test("an allow rule an ask rule hides is flagged by both rules, with the one-line fix that fits the ask")
    func shadowedAllows() {
        let user = #"{"permissions":{"ask":["Bash(adb *)","Bash(gradle publish *)"],"denyInsteadOfPrompting":true}}"#
        let project = #"{"permissions":{"allow":["Bash(adb -s <SERIAL> shell dumpsys:*)","Bash(adb devices)","Bash(gradle publish --dry-run)","Bash(gradle build *)","Read(*)"]}}"#
        let read = UnattendedHarness.read([Self.file("~/.claude/settings.json", user, .user), Self.file(".claude/settings.json", project, .project)])
        #expect(read.shadowed.map(\.ask.rule) == ["Bash(adb *)", "Bash(gradle publish *)"])
        #expect(read.shadowed.first?.allows.map(\.rule) == ["Bash(adb -s <SERIAL> shell dumpsys:*)", "Bash(adb devices)"])
        #expect(read.shadowed.last?.allows.map(\.rule) == ["Bash(gradle publish --dry-run)"])

        let outcome = UnattendedRules.outcome(Self.facts(harness: read))
        let prompts = outcome.checks.filter { $0.id == .unattendedPrompts }
        #expect(prompts.allSatisfy { $0.status == .warn })
        let raw = prompts.first { $0.detail.contains("Bash(adb *)") }
        #expect(raw?.detail.contains("Bash(adb -s <SERIAL> shell dumpsys:*)") == true)
        #expect(raw?.detail.contains("and 1 more") == true)
        #expect(raw?.hint?.contains("offsider devices --booted --json") == true)
        #expect(prompts.filter { $0.detail.contains("Bash(adb *)") }.count == 1)
        #expect(outcome.steps.filter { !$0.hasPrefix(#""autoMode""#) } == [#"Remove "Bash(gradle publish *)" from permissions.ask in ~/.claude/settings.json"#])
    }

    @Test("a narrower ask inside a broad allow, and allow rules that match everything or nothing, are not shadows")
    func notShadows() {
        let asks = [PlanBlockingRules.Finding(file: "a", rule: "Bash(adb install *)")]
        let allows = ["Bash(adb *)", "Bash(*)", "Read(*)", "Bash()"].map { PlanBlockingRules.Finding(file: "b", rule: $0) }
        #expect(UnattendedHarness.shadows(allows: allows, asks: asks).isEmpty)
        let broad = UnattendedHarness.shadows(allows: [PlanBlockingRules.Finding(file: "b", rule: "Bash(git *)")], asks: [PlanBlockingRules.Finding(file: "a", rule: "Bash(*/adb *)")])
        #expect(broad.isEmpty)
        let retired = "Bash(offsider permission*)"
        #expect(AgentPermissionRules.replacedRules.contains { $0.claudePattern == retired })
        let hidden = UnattendedHarness.shadows(allows: [PlanBlockingRules.Finding(file: "b", rule: "Bash(offsider permission show *)")], asks: [PlanBlockingRules.Finding(file: "a", rule: retired)])
        let outcome = UnattendedRules.outcome(Self.facts(harness: UnattendedFacts.Harness(denyInsteadOfPrompting: true, asks: [], shadowed: hidden, autoModeNamesOffsider: true, filesRead: 1)))
        #expect(outcome.steps.contains { $0 == "Remove \"\(retired)\" from permissions.ask in a" })
    }

    @Test("an ask that hides part of a wildcard allow is flagged, as is a bare command a lone trailing wildcard also matches")
    func partialShadows() {
        let ask = PlanBlockingRules.Finding(file: "a", rule: "Bash(adb -s emulator-5554 *)")
        let partly = UnattendedHarness.shadows(allows: [PlanBlockingRules.Finding(file: "b", rule: "Bash(adb -s * shell dumpsys *)")], asks: [ask])
        #expect(partly.map(\.ask) == [ask])
        let bare = UnattendedHarness.shadows(allows: [PlanBlockingRules.Finding(file: "b", rule: "Bash(adb devices)")], asks: [PlanBlockingRules.Finding(file: "a", rule: "Bash(adb devices *)")])
        #expect(bare.count == 1)
        #expect(UnattendedHarness.overlap(Array("git * --force*".unicodeScalars), Array("git commit *".unicodeScalars)))
        #expect(!UnattendedHarness.overlap(Array("gradle publish *".unicodeScalars), Array("gradle build *".unicodeScalars)))
    }

    @Test("the live reader tags the user file, project files and managed settings by scope")
    func liveScopes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-unattended-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let home = root + "/home"
        let project = root + "/project"
        let managed = root + "/managed-settings.json"
        for folder in [home + "/.claude", project + "/.claude"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        for file in [home + "/.claude/settings.json", project + "/.claude/settings.json", project + "/.claude/settings.local.json", managed] {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: file))
        }
        let files = Doctor.liveSettings(home: home, directory: project, managed: managed)
        #expect(files.map(\.scope) == [.user, .project, .project, .managed])
    }

    @Test("a confirm login is flagged on each allowed phone that is not a test device it may reach, never on a test device, and never with its values")
    func loginsByPhone() async {
        let personal = DeviceAllowance(platform: .android, key: "ZY22FAKE02", name: "Pixel 9", added: PolicyFixtures.added, expires: nil, apps: ["com.mpalmes.offsider.playground.rn"])
        let test = DeviceAllowance(platform: .android, key: "ZY22FAKE01", name: "Test Pixel", added: PolicyFixtures.added, expires: nil, apps: [], testDevice: true)
        let policy = PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [personal, test]))
        let sources = Doctor.UnattendedSources(
            console: { .onConsole }, power: { nil }, keychainLocked: { false }, seals: { [] },
            logins: {
                [
                    ("com.mpalmes.offsider.playground.rn", "tester", true, false, true),
                    ("com.mpalmes.offsider.playground.rn", "virtual-only", true, false, false),
                    ("com.example.other", "plain", false, false, true),
                ]
            },
            guards: { [] }, settings: { [] },
            device: { entry, policy in UnattendedFacts.Device(name: entry.name, key: entry.key, platform: entry.platform, testDevice: policy.drivesWhole(entry), expires: entry.expires, link: .usb) },
            environment: [:]
        )
        let facts = await Doctor.unattendedFacts(sources, window: 3_600, now: Self.now, policy: policy)
        #expect(facts.logins == [UnattendedFacts.LoginAsk(app: "com.mpalmes.offsider.playground.rn", name: "tester", always: false, phones: ["Pixel 9"])])
        #expect(facts.devices.map(\.testDevice) == [false, true])
    }

    @Test("a phone's battery warns when low or warm and off power, and fails when hot")
    func battery() {
        var phone = AndroidDeviceFacts(id: "ZY22FAKE01", serial: "ZY22FAKE01", state: .booted)
        #expect(AndroidDoctorRules.battery(phone) == nil)
        phone.batteryLevel = 95
        phone.batteryTenthsCelsius = 312
        phone.awake = AwakeReading(screen: .on, lockScreen: .hidden, charging: [.usb])
        #expect(AndroidDoctorRules.battery(phone)?.status == .pass)
        #expect(AndroidDoctorRules.battery(phone)?.detail == "95%, charging, 31.2 °C")
        phone.batteryTenthsCelsius = 455
        #expect(AndroidDoctorRules.battery(phone)?.status == .fail)
        phone.batteryTenthsCelsius = 300
        phone.awake = AwakeReading(screen: .on, lockScreen: .hidden)
        phone.batteryLevel = 50
        #expect(AndroidDoctorRules.battery(phone)?.status == .warn)
        phone.batteryLevel = 20
        #expect(AndroidDoctorRules.battery(phone)?.status == .fail)
        phone.batteryTenthsCelsius = -5
        #expect(AndroidDoctorRules.battery(phone)?.detail == "20%, not charging, -0.5 °C")
    }

    static let sim = (platform: DevicePlatform.ios, key: "00000000-0000-4000-8000-000000000001")

    static func lease(_ label: String, endsIn seconds: TimeInterval, minutes: Int? = nil) -> DeviceLease {
        DeviceLease(label: label, created: now, expires: now.addingTimeInterval(seconds), pid: 7, minutes: minutes)
    }

    static func leaseOutcome(_ leases: [UnattendedFacts.Lease], label: String? = nil, window: TimeInterval = 8 * 3_600) -> UnattendedRules.Outcome {
        var facts = Self.facts()
        facts.window = window
        facts.leases = leases
        facts.sessionLabel = label
        return UnattendedRules.outcome(facts)
    }

    @Test("a lease of this session's that ends inside the window fails with the lease set --ttl that covers it, unless OFFSIDER_LEASE renews it")
    func leaseWindow() {
        let short = UnattendedFacts.Lease(platform: .ios, key: Self.sim.key, lease: Self.lease("soak", endsIn: 4 * 3_600), mine: true)
        let failing = Self.leaseOutcome([short])
        #expect(Self.statuses(failing, .unattendedLease) == [.fail])
        #expect(failing.steps == ["offsider lease set --device \(Self.sim.key) --label 'soak' --ttl 480"])

        let renewing = Self.leaseOutcome([short], label: "soak")
        #expect(Self.statuses(renewing, .unattendedLease) == [.pass])
        #expect(renewing.checks.contains { $0.detail.contains("renew it by 240 min") })
        #expect(renewing.steps.isEmpty)

        let long = UnattendedFacts.Lease(platform: .ios, key: Self.sim.key, lease: Self.lease("soak", endsIn: 9 * 3_600), mine: true)
        #expect(Self.statuses(Self.leaseOutcome([long]), .unattendedLease) == [.pass])
    }

    @Test("a window past a day asks for the longest lease and names OFFSIDER_LEASE; an unleased or someone else's device warns")
    func leaseEdges() {
        let short = UnattendedFacts.Lease(platform: .ios, key: Self.sim.key, lease: Self.lease("soak", endsIn: 3_600), mine: true)
        let twoDays = Self.leaseOutcome([short], window: 2 * 86_400)
        #expect(twoDays.steps == ["offsider lease set --device \(Self.sim.key) --label 'soak' --ttl 1440"])
        #expect(twoDays.checks.contains { $0.id == .unattendedLease && $0.hint?.contains("OFFSIDER_LEASE") == true })

        let free = Self.leaseOutcome([UnattendedFacts.Lease(platform: .android, key: "Offsider_E2E", lease: nil, mine: false)], label: "night run")
        #expect(Self.statuses(free, .unattendedLease) == [.warn])
        #expect(free.steps == ["offsider lease set --device Offsider_E2E --label 'night run' --ttl 480"])

        let unnamed = Self.leaseOutcome([UnattendedFacts.Lease(platform: .android, key: "Offsider_E2E", lease: nil, mine: false)])
        #expect(unnamed.steps == ["offsider lease set --device Offsider_E2E --label 'unattended run' --ttl 480"])
        #expect(unnamed.checks.first { $0.id == .unattendedLease }?.hint == "Set OFFSIDER_LEASE='unattended run' in the run's environment too, so its commands own and renew the lease.")

        let other = Self.leaseOutcome([UnattendedFacts.Lease(platform: .android, key: "Offsider_E2E", lease: Self.lease("theirs", endsIn: 600), mine: false)])
        #expect(Self.statuses(other, .unattendedLease) == [.warn])
        #expect(other.steps.isEmpty)
    }

    @Test("with OFFSIDER_UNATTENDED on, person gates pass as queued only while a run records; otherwise it warns with run start")
    func queuedOnlyInARun() {
        var facts = Self.facts()
        #expect(UnattendedRules.outcome(facts).checks.first { $0.id == .unattendedVariable }?.detail.contains("queued in the run") == true)
        facts.runActive = false
        let check = UnattendedRules.outcome(facts).checks.first { $0.id == .unattendedVariable }
        #expect(check?.status == .warn)
        #expect(check?.hint?.contains("`offsider run start offsider-run`") == true)
    }

    @Test("without --device the session's own leases are checked; with it, each named device's lease, leased or not")
    func leaseSelection() throws {
        let store = DeviceLeaseStore(root: try makePrivateLockRoot())
        _ = try LeaseCommand.perform(.set, target: Self.sim, label: "soak", minutes: 60, force: false, json: true, store: store, now: Self.now, pid: 7)
        _ = try LeaseCommand.perform(.set, target: (.android, "Offsider_E2E"), label: "theirs", minutes: 60, force: false, json: true, store: store, now: Self.now, pid: 8)
        let table = ProcessTable { _ in nil }
        let own = UnattendedLeases.facts(scope: nil, store: store, sessionLabel: "soak", ancestors: [], processes: table, now: Self.now)
        #expect(own.map(\.key) == [Self.sim.key])
        let scoped = UnattendedLeases.facts(
            scope: [(.android, "Offsider_E2E"), (.android, "Offsider_E2E_Fold")], store: store, sessionLabel: "soak", ancestors: [], processes: table, now: Self.now
        )
        #expect(scoped.map(\.key) == ["Offsider_E2E", "Offsider_E2E_Fold"])
        #expect(scoped.map(\.mine) == [false, false])
        #expect(scoped.map { $0.lease?.label } == ["theirs", nil])
    }

    @Test("--device scopes the preflight to the phones it names: another allowed phone is not read, and a named phone off the list fails")
    func scopedDevices() async {
        let named = DeviceAllowance(platform: .android, key: "ZY22FAKE01", name: "Test Pixel", added: PolicyFixtures.added, expires: nil, apps: [], testDevice: true)
        let other = DeviceAllowance(platform: .android, key: "ZY22FAKE02", name: "Pixel 9", added: PolicyFixtures.added, expires: nil, apps: [])
        let policy = PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [named, other]))
        let read = ReadLog()
        var sources = Doctor.UnattendedSources(
            console: { .onConsole }, power: { nil }, keychainLocked: { false }, seals: { [] }, logins: { [] }, guards: { [] }, settings: { [] },
            device: { entry, policy in
                read.append(entry.key)
                return UnattendedFacts.Device(name: entry.name, key: entry.key, platform: entry.platform, testDevice: policy.drivesWhole(entry), expires: entry.expires, link: .usb)
            },
            environment: [:]
        )
        sources.runActive = { false }
        let scope = [
            Doctor.ScopedDevice(lease: (.android, "ZY22FAKE01"), physical: (.android, "ZY22FAKE01")),
            Doctor.ScopedDevice(lease: (.android, "ZY22FAKE03"), physical: (.android, "ZY22FAKE03")),
            Doctor.ScopedDevice(lease: Self.sim, physical: nil),
        ]
        let facts = await Doctor.unattendedFacts(sources, window: 3_600, now: Self.now, scope: scope, policy: policy)
        #expect(read.keys == ["ZY22FAKE01"])
        #expect(facts.devices.map(\.key) == ["ZY22FAKE01", "ZY22FAKE03"])
        #expect(facts.devices.last?.refusal != nil)
        #expect(facts.runActive == false)
        let outcome = UnattendedRules.outcome(facts)
        #expect(outcome.checks.contains { $0.id == .unattendedDevice && $0.status == .fail && $0.detail.hasPrefix("ZY22FAKE03") })
    }

    @Test("--for needs --unattended, which reads every allowed device or each --device and fixes nothing")
    func validation() throws {
        #expect(throws: (any Error).self) { try Doctor.parse(["--for", "8h"]) }
        #expect(try Doctor.parse(["--unattended", "--device", "emulator-5554", "--device", "Offsider_E2E"]).deviceOption.explicitIDs == ["emulator-5554", "Offsider_E2E"])
        #expect(throws: (any Error).self) { try Doctor.parse(["--device", "emulator-5554", "--device", "Offsider_E2E"]) }
        #expect(throws: (any Error).self) { try Doctor.parse(["--unattended", "--fix"]) }
        #expect(throws: (any Error).self) { try Doctor.parse(["--unattended", "--for", "12"]) }
        #expect(try Doctor.parse(["--unattended", "--for", "2d"]).window == "2d")
    }

    @Test("--unattended runs the host's checks even when OFFSIDER_DEVICE names a device")
    func unattendedIgnoresDefaultDevice() throws {
        let unattended = try Doctor.parse(["--unattended"])
        let plain = try Doctor.parse([])
        DeviceDefault.$environment.withValue({ "00000000-0000-0000-0000-000000000001" }) {
            #expect(unattended.targetID == nil)
            #expect(plain.targetID == "00000000-0000-0000-0000-000000000001")
        }
    }

    @Test("stay-awake status reads the setting and changes nothing")
    func stayAwakeStatus() throws {
        #expect(try StayAwakeCommand.parse(["status", "--device", "emulator-5554"]).target() == nil)
        #expect(throws: (any Error).self) { try StayAwakeCommand.parse(["maybe", "--device", "emulator-5554"]) }
    }
}

/// The allowance keys a fake device probe was asked to read.
private final class ReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var read: [String] = []

    func append(_ key: String) { lock.withLock { read.append(key) } }
    var keys: [String] { lock.withLock { read } }
}
