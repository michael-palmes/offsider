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
            "unattended.session", "unattended.sleep", "unattended.keychain", "unattended.logins", "unattended.device", "unattended.wait-lock",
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

    @Test("an init rule that asks is flagged but never offered for removal, a broken guard file fails, and an unread link warns")
    func reviewCases() {
        let initRule = AgentPermissionRules.rules.first { $0.decision == .ask && $0.claude.hasPrefix("offsider permission") }?.claudePattern ?? "Bash(offsider permission:*)"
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

    @Test("settings are read for three keys only: an env block's token never reaches the report")
    func harness() throws {
        let user = Data(#"{"env":{"API_TOKEN":"sk-secret-value"},"permissions":{"ask":["Bash(adb:*)","Bash(offsider permission:*)","Bash(offsider screenshot * --no-mask-secure*)"],"denyInsteadOfPrompting":false},"autoMode":{"environment":["Trusted repo: offsider drives test devices"]}}"#.utf8)
        let managed = Data(#"{"permissions":{"denyInsteadOfPrompting":true}}"#.utf8)
        let read = UnattendedHarness.read([("~/.claude/settings.json", user), ("/Library/managed-settings.json", managed)])
        #expect(read.denyInsteadOfPrompting == true)
        #expect(read.asks == [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: "Bash(offsider permission:*)")])
        #expect(read.rawAsks == [PlanBlockingRules.Finding(file: "~/.claude/settings.json", rule: "Bash(adb:*)")])
        #expect(read.autoModeNamesOffsider == true)
        let outcome = UnattendedRules.outcome(Self.facts(harness: read))
        #expect(!(outcome.checks.map(\.detail) + outcome.steps).joined().contains("sk-secret-value"))
        #expect(outcome.checks.contains { $0.id == .unattendedPrompts && $0.detail.contains("Bash(adb:*)") && $0.detail.contains("offsider devices --booted --json") })
        #expect(!outcome.steps.contains { $0.contains("adb") })
        #expect(UnattendedHarness.read([]).filesRead == 0)
        #expect(UnattendedHarness.read([("x", Data("not json".utf8))]).denyInsteadOfPrompting == nil)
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
    }

    @Test("--for needs --unattended, which reads every allowed device and fixes nothing")
    func validation() throws {
        #expect(throws: (any Error).self) { try Doctor.parse(["--for", "8h"]) }
        #expect(throws: (any Error).self) { try Doctor.parse(["--unattended", "--device", "emulator-5554"]) }
        #expect(throws: (any Error).self) { try Doctor.parse(["--unattended", "--fix"]) }
        #expect(throws: (any Error).self) { try Doctor.parse(["--unattended", "--for", "12"]) }
        #expect(try Doctor.parse(["--unattended", "--for", "2d"]).window == "2d")
    }

    @Test("stay-awake status reads the setting and changes nothing")
    func stayAwakeStatus() throws {
        #expect(try StayAwakeCommand.parse(["status", "--device", "emulator-5554"]).target() == nil)
        #expect(throws: (any Error).self) { try StayAwakeCommand.parse(["maybe", "--device", "emulator-5554"]) }
    }
}
