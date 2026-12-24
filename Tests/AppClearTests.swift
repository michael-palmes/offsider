import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// An Android backend that clears from a script and records what it was asked to do.
@MainActor
final class FakeAppClearer: FakeDeviceBackend, AppDataClearing, AppLifecycleControlling {
    var installer: String?
    private(set) var calls: [String] = []

    init(installer: String? = nil) {
        self.installer = installer
        super.init(platform: .android, trees: [])
    }

    func clearAppData(_ app: String, on id: DeviceID) async throws -> AppClear {
        calls.append("clear")
        return AppClear(app: app, wasRunning: true)
    }

    func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo {
        calls.append("info")
        return AppInfo(app: app, installer: installer)
    }

    func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
    func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop { AppStop(app: app, wasRunning: nil) }
    func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
}

/// The reasons a person at the Mac was asked to confirm.
final class AskLog: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []

    var reasons: [String] { lock.withLock { asked } }

    func add(_ reason: String) {
        lock.withLock { asked.append(reason) }
    }
}

@Suite("app clear", .serialized)
@MainActor
struct AppClearTests {
    static let app = AppReinstallTests.app
    static let emulator = AppReinstallTests.emulator

    static func route(_ backend: FakeAppClearer, allowance: DeviceAllowance?) -> DeviceRouter.Route {
        DeviceRouter.Route(backend: backend, device: allowance == nil ? emulator : AppReinstallTests.phone, allowance: allowance)
    }

    /// The guard rules `app clear` never reads: rules a person approved, rules changed outside Offsider, and a guard file that cannot be read.
    enum Rules: CaseIterable {
        case none, approved, changed, unreadable

        var loaded: GuardSources.Loaded {
            var loaded = GuardSources.Loaded()
            guard self != .none else { return loaded }
            let rule = GuardRule(name: "Place an order", action: .ask, control: GuardMatcher(id: "order-confirm"))
            loaded.approvals = GuardApprovals().approving(GuardConfig(apps: [app], rules: [rule]), source: nil, now: Date(timeIntervalSince1970: 0))
            loaded.sealIntact = self != .changed
            loaded.sealedApps = self == .changed ? [app] : []
            loaded.problem = self == .unreadable ? "Could not read offsider.guard.json: bad." : nil
            return loaded
        }
    }

    /// Clears through the gate and the command's own work, with a person at the Mac who would decline; returns what the device was sent and who was asked.
    func clear(installer: String?, rules: Rules, testDevice: Bool, unattended: Bool) async throws -> (result: AppClear, calls: [String], asked: [String]) {
        let backend = FakeAppClearer(installer: installer)
        let allowance = testDevice ? AppReinstallTests.allowance(testDevice: true) : nil
        let route = Self.route(backend, allowance: allowance)
        let signIns = try SignInTrackerFixture()
        defer { signIns.remove() }
        let asked = AskLog()
        let environment = AppGuard.Environment(
            confirm: { reason in
                asked.add(reason)
                throw CLIError.personRequired("declined", ask: "Can you approve it?")
            },
            signedIn: { _, _ in nil }, isTestDevice: { _ in testDevice ? true : nil }
        )
        let loaded = rules.loaded
        let result = try await GuardSources.$source.withValue({ loaded }) {
            try await AppGuard.$environment.withValue(environment) {
                try await Unattended.$isOn.withValue(unattended) {
                    try AppReinstall.requireTestDevice(route, action: "app clear", otherwise: "", gate: AppArgumentTests.gate(allowance ?? AppReinstallTests.allowance(testDevice: false)))
                    return try await AppDataClear.clear(Self.app, route: route, tracker: signIns.tracker)
                }
            }
        }
        return (result, backend.calls, asked.reasons)
    }

    @Test("a store copy clears on an emulator and on a test device, attended or not, with nobody asked and nothing read first", arguments: [
        nil, "com.android.shell", "com.android.vending", "com.sec.android.app.samsungapps", "com.amazon.venezia", "com.huawei.appmarket",
    ], [(false, false), (false, true), (true, false), (true, true)])
    func clearsAnyInstaller(installer: String?, on place: (testDevice: Bool, unattended: Bool)) async throws {
        let cleared = try await clear(installer: installer, rules: .none, testDevice: place.testDevice, unattended: place.unattended)
        #expect(cleared.calls == ["clear"])
        #expect(cleared.asked.isEmpty)
        #expect(AppManagementReport.clear(cleared.result, on: Self.emulator) == """
        {"version":1,"action":"clear","device":"emulator-5554","platform":"android","app":"\(Self.app)","cleared":true,"wasRunning":true}
        """)
    }

    @Test("an app with guard rules clears the same way, whatever state its rules are in", arguments: Rules.allCases, [(false, false), (false, true), (true, false), (true, true)])
    func clearsGuardedApps(rules: Rules, on place: (testDevice: Bool, unattended: Bool)) async throws {
        let cleared = try await clear(installer: "com.android.vending", rules: rules, testDevice: place.testDevice, unattended: place.unattended)
        #expect(cleared.calls == ["clear"])
        #expect(cleared.asked.isEmpty)
    }

    @Test("clearing forgets who was signed in to that app on that device, whoever's logins it uses, and nobody else", arguments: [false, true])
    func forgetsSignIn(testDevice: Bool) async throws {
        let fixture = try SignInTrackerFixture()
        defer { fixture.remove() }
        let route = Self.route(FakeAppClearer(), allowance: testDevice ? AppReinstallTests.allowance(testDevice: true) : nil)
        let cleared = route.device.rawValue
        let elsewhere = testDevice ? Self.emulator.rawValue : AppReinstallTests.phone.rawValue
        let tracker = fixture.tracker
        tracker.record(app: Self.app, foreground: Self.app, key: "qa-admin", deviceID: cleared)
        tracker.record(app: "com.example.owner", foreground: Self.app, key: "qa-joined", deviceID: cleared)
        tracker.record(app: "com.example.other", foreground: "com.example.other", key: "qa-other", deviceID: cleared)
        tracker.record(app: Self.app, foreground: Self.app, key: "qa-admin", deviceID: elsewhere)

        _ = try await AppDataClear.clear(Self.app, route: route, tracker: tracker)

        #expect(tracker.signedInHere(app: Self.app, deviceID: cleared) == nil)
        #expect(tracker.signedInHere(app: "com.example.owner", deviceID: cleared) == nil)
        #expect(tracker.signedInHere(app: "com.example.other", deviceID: cleared) == "qa-other")
        #expect(tracker.signedInHere(app: Self.app, deviceID: elsewhere) == "qa-admin")
    }

    @Test("a phone in personal use is refused before anything is sent, with no way round offered")
    func personalPhone() {
        let personal = AppReinstallTests.allowance(testDevice: false)
        let backend = FakeAppClearer()
        let refused = #expect(throws: CLIError.self) {
            try AppReinstall.requireTestDevice(Self.route(backend, allowance: personal), action: "app clear", otherwise: "", gate: AppArgumentTests.gate(personal))
        }
        #expect(refused?.reason == .notSupported)
        #expect(refused?.errorDescription?.contains("app clear deletes an app's data") == true)
        #expect(refused?.errorDescription?.hasSuffix("Nothing was sent.") == true)
        #expect(backend.calls.isEmpty)
    }

    @Test("iOS is refused before routing: a simulator is pointed at uninstall then install, an iPhone at nothing")
    func iOSRefused() {
        let simulator = #expect(throws: CLIError.self) { try AppDataClear.requireAndroid("00000000-0000-0000-0000-000000000001", app: Self.app) }
        #expect(simulator?.hint == "offsider app uninstall --app \(Self.app) --device 00000000-0000-0000-0000-000000000001")
        #expect(simulator?.errorDescription?.contains("app install") == true)
        let iPhone = #expect(throws: CLIError.self) { try AppDataClear.requireAndroid("00008130-0000000000000ABC", app: Self.app) }
        #expect(iPhone?.hint == nil)
        #expect(iPhone?.errorDescription?.contains("never runs on an iPhone or iPad") == true)
        #expect(throws: Never.self) { try AppDataClear.requireAndroid("emulator-5554", app: Self.app) }
    }

    @Test("a simulator's refusal hints a command only when it would run as written", arguments: [nil, "<bundle-id>", "two words", ""])
    func iOSRefusedWithoutAnApp(app: String?) {
        let refused = #expect(throws: CLIError.self) { try AppDataClear.requireAndroid("00000000-0000-0000-0000-000000000001", app: app) }
        #expect(refused?.hint == nil)
        #expect(refused?.errorDescription?.contains("`offsider app uninstall --app <bundle-id> --device 00000000-0000-0000-0000-000000000001`") == true)
    }

    @Test("it changes device state and reaches a phone only through the router, so the audit trail names it")
    func tables() {
        #expect(CommandEffect.of("app clear") == .input)
        #expect(AuditCoverage.table["app clear"] == .routed)
        #expect(AppCommand.configuration.subcommands.contains { $0 == AppClearCommand.self })
    }
}
