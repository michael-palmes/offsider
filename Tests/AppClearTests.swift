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

@Suite("app clear")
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
