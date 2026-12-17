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

    @Test("on an emulator or a test device it reads the installer first, then clears", arguments: [false, true])
    func clears(testDevice: Bool) async throws {
        let backend = FakeAppClearer(installer: "com.android.shell")
        let allowance = testDevice ? AppReinstallTests.allowance(testDevice: true) : nil
        let route = Self.route(backend, allowance: allowance)
        try AppReinstall.requireTestDevice(route, action: "app clear", otherwise: "", gate: AppArgumentTests.gate(allowance ?? AppReinstallTests.allowance(testDevice: false)))
        let result = try await AppDataClear.clear(Self.app, route: route)
        #expect(backend.calls == ["info", "clear"])
        #expect(AppManagementReport.clear(result, on: Self.emulator) == """
        {"version":1,"action":"clear","device":"emulator-5554","platform":"android","app":"\(Self.app)","cleared":true,"wasRunning":true}
        """)
    }

    @Test("a copy an app store installed is never cleared, on an emulator or a test device", arguments: [
        ("com.android.vending", false), ("com.sec.android.app.samsungapps", true), ("com.amazon.venezia", false), ("com.huawei.appmarket", true),
    ])
    func storeCopy(installer: String, testDevice: Bool) async throws {
        let backend = FakeAppClearer(installer: installer)
        let route = Self.route(backend, allowance: testDevice ? AppReinstallTests.allowance(testDevice: true) : nil)
        let error = await #expect(throws: AppLifecycleError.self) { try await AppDataClear.clear(Self.app, route: route) }
        #expect(backend.calls == ["info"])
        #expect(error?.message.contains(AppReinstall.stores[installer]!) == true)
        #expect(error?.message.contains("Nothing was cleared") == true)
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

    static func guarded(_ apps: [String] = [app], sealIntact: Bool = true, problem: String? = nil) -> GuardSources.Loaded {
        var loaded = GuardSources.Loaded()
        let rule = GuardRule(name: "Place an order", action: .ask, control: GuardMatcher(id: "order-confirm"))
        loaded.approvals = GuardApprovals().approving(GuardConfig(apps: apps, rules: [rule]), source: nil, now: Date(timeIntervalSince1970: 0))
        loaded.sealIntact = sealIntact
        loaded.sealedApps = sealIntact ? [] : apps
        loaded.problem = problem
        return loaded
    }

    /// Clears under `loaded` with a person who answers `approves`; returns what the device was sent, who was asked and the failure.
    func clear(
        _ loaded: GuardSources.Loaded, installer: String = "com.android.shell", approves: Bool = true, unattended: Bool = false, testDevice: Bool = false
    ) async -> (calls: [String], asked: [String], failure: CLIError?) {
        let backend = FakeAppClearer(installer: installer)
        let route = Self.route(backend, allowance: testDevice ? AppReinstallTests.allowance(testDevice: true) : nil)
        let asked = AskLog()
        let environment = AppGuard.Environment(
            confirm: { reason in
                asked.add(reason)
                if !approves { throw CLIError.personRequired("declined", ask: "Can you approve it?") }
            },
            signedIn: { _, _ in nil }, isTestDevice: { _ in testDevice ? true : nil }
        )
        var failure: CLIError?
        await GuardSources.$source.withValue({ loaded }) {
            await AppGuard.$environment.withValue(environment) {
                await Unattended.$isOn.withValue(unattended) {
                    await Unattended.$arguments.withValue({ ["app", "clear", "--app", Self.app, "--device", Self.emulator.rawValue] }) {
                        do {
                            _ = try await AppDataClear.clear(Self.app, route: route)
                        } catch {
                            failure = error as? CLIError ?? CLIError(errorDescription: error.localizedDescription)
                        }
                    }
                }
            }
        }
        return (backend.calls, asked.reasons, failure)
    }

    @Test("with no guard rules, or rules only for other apps, it clears without asking anyone", arguments: [false, true])
    func noRulesClears(otherAppOnly: Bool) async {
        let loaded = otherAppOnly ? Self.guarded(["com.example.other"]) : GuardSources.Loaded()
        let result = await clear(loaded, unattended: true)
        #expect(result.failure == nil)
        #expect(result.calls == ["info", "clear"])
        #expect(result.asked.isEmpty)
    }

    @Test("an app with guard rules asks a person first, on an emulator and on a test device", arguments: [false, true])
    func rulesAsk(testDevice: Bool) async {
        let result = await clear(Self.guarded(), testDevice: testDevice)
        #expect(result.failure == nil)
        #expect(result.asked.count == 1)
        #expect(result.asked.first?.hasPrefix("clear the data of \(Self.app) on ") == true)
        #expect(result.calls == ["info", "clear"])
    }

    @Test("an app with guard rules is left as it was when the person declines")
    func declined() async {
        let result = await clear(Self.guarded(), approves: false)
        #expect(result.failure?.reason == .personRequired)
        #expect(result.failure?.errorDescription == "\(Self.app) has app guard rules, so clearing its data asks a person first, and nobody approved it at this Mac. Nothing was cleared.")
        #expect(result.calls == ["info"])
    }

    @Test("unattended, an app with guard rules is refused with the step for a person, and nobody is asked")
    func unattendedRefuses() async {
        let result = await clear(Self.guarded(), unattended: true)
        #expect(result.failure?.reason == .personRequired)
        #expect(result.failure?.errorDescription?.contains("OFFSIDER_UNATTENDED is on, so nobody was asked. Nothing was cleared.") == true)
        #expect(result.failure?.ask == "Can you run `offsider app clear --app \(Self.app) --device emulator-5554` at the Mac and approve it with Touch ID?")
        #expect(result.asked.isEmpty)
        #expect(result.calls == ["info"])
    }

    @Test("rules that cannot be trusted, or a guard file that cannot be read, clear nothing and ask nobody")
    func untrustedRules() async {
        let changed = await clear(Self.guarded(sealIntact: false))
        #expect(changed.failure?.reason == .guardedControl)
        #expect(changed.calls == ["info"])
        #expect(changed.asked.isEmpty)
        let broken = await clear(Self.guarded(problem: "Could not read offsider.guard.json: bad."))
        #expect(broken.failure?.reason == .usage)
        #expect(broken.failure?.errorDescription?.contains("Offsider cleared nothing") == true)
        #expect(broken.calls == ["info"])
        #expect(broken.asked.isEmpty)
    }

    @Test("a store copy of a guarded app is refused before anyone is asked")
    func storeCopyBeforeAsking() async {
        let result = await clear(Self.guarded(), installer: "com.android.vending")
        #expect(result.failure?.errorDescription?.contains("Nothing was cleared") == true)
        #expect(result.calls == ["info"])
        #expect(result.asked.isEmpty)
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

    @Test("it changes device state and reaches a phone only through the router, so the audit trail names it")
    func tables() {
        #expect(CommandEffect.of("app clear") == .input)
        #expect(AuditCoverage.table["app clear"] == .routed)
        #expect(AppCommand.configuration.subcommands.contains { $0 == AppClearCommand.self })
    }
}
