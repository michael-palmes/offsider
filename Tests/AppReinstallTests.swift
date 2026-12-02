import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// An Android backend that answers installs from a script and records what it was asked to do.
@MainActor
final class FakeAppManager: FakeDeviceBackend, AppManaging, AppLifecycleControlling {
    var installReplies: [Result<Bool, any Error>]
    var installer: String?
    private(set) var calls: [String] = []

    init(installs: [Result<Bool, any Error>], installer: String? = nil) {
        installReplies = installs
        self.installer = installer
        super.init(platform: .android, trees: [])
    }

    func installApp(_ file: ApkFile, as app: String, on id: DeviceID) async throws -> AppInstall {
        calls.append("install")
        let reply = installReplies.isEmpty ? .success(false) : installReplies.removeFirst()
        return AppInstall(app: app, replaced: try reply.get(), bytes: file.size, milliseconds: 1)
    }

    func uninstallApp(_ app: String, on id: DeviceID) async throws -> AppUninstall {
        calls.append("uninstall")
        return AppUninstall(app: app, wasInstalled: true)
    }

    func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo {
        calls.append("info")
        return AppInfo(app: app, installer: installer)
    }

    func appPreferences(_ app: String, on id: DeviceID) async throws -> AppPreferences { AppPreferences(app: app, files: []) }
    func sendBroadcast(_ action: String, receiver: String?, to app: String, on id: DeviceID) async throws -> AppBroadcast {
        AppBroadcast(app: app, action: action, receiver: receiver, receivers: [], resultCode: nil)
    }
    func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
    func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop { AppStop(app: app, wasRunning: nil) }
    func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
}

@Suite("app install --reinstall")
@MainActor
struct AppReinstallTests {
    static let app = "com.example.fixture"
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let phone = AppArgumentTests.pixel
    static let path = "/tmp/Build Output/app-debug.apk"
    static let downgrade = AppLifecycleError(.installFailed, "This build is older, so nothing changed (INSTALL_FAILED_VERSION_DOWNGRADE).", deviceCode: "INSTALL_FAILED_VERSION_DOWNGRADE")
    static let otherKey = AppLifecycleError(.installFailed, "This build is signed with another key, so nothing changed (INSTALL_FAILED_UPDATE_INCOMPATIBLE).", deviceCode: "INSTALL_FAILED_UPDATE_INCOMPATIBLE")
    static let storage = AppLifecycleError(.installFailed, "No room (INSTALL_FAILED_INSUFFICIENT_STORAGE).", deviceCode: "INSTALL_FAILED_INSUFFICIENT_STORAGE")

    static func file() throws -> ApkFile { try ApkFile(path: ApkManifestTests.seeds.appendingPathComponent("deflated.apk").path) }

    static func allowance(testDevice: Bool) -> DeviceAllowance {
        DeviceAllowance(platform: .android, key: phone.rawValue, name: "Test Pixel", added: Date(), expires: nil, apps: testDevice ? [DeviceAllowance.wholeDevicePin] : [app], testDevice: testDevice)
    }

    static func route(_ backend: FakeAppManager, allowance: DeviceAllowance?) -> DeviceRouter.Route {
        DeviceRouter.Route(backend: backend, device: allowance == nil ? emulator : phone, allowance: allowance)
    }

    static func install(_ backend: FakeAppManager, allowance: DeviceAllowance? = nil, reinstall: Bool, gate: DevicePolicyGate? = nil) async throws -> AppInstall {
        let gate = gate ?? AppArgumentTests.gate(allowance ?? Self.allowance(testDevice: false))
        return try await AppReinstall.install(try file(), path: path, as: app, route: route(backend, allowance: allowance), reinstall: reinstall, gate: gate)
    }

    @Test("on an emulator or a test device, an older build or another key is removed and installed again, and says its data went", arguments: [
        (downgrade, false), (otherKey, false), (downgrade, true), (otherKey, true),
    ])
    func reinstalls(refusal: AppLifecycleError, testDevice: Bool) async throws {
        let backend = FakeAppManager(installs: [.failure(refusal), .success(false)])
        let allowance = testDevice ? Self.allowance(testDevice: true) : nil
        let installed = try await Self.install(backend, allowance: allowance, reinstall: true)
        #expect(backend.calls == ["install", "info", "uninstall", "install"])
        #expect(installed.reinstalledFor == refusal.deviceCode)
        #expect(AppReinstall.dataLost(Self.app, code: refusal.deviceCode!).contains("removed \(Self.app) and its data"))
        let json = AppManagementReport.install(installed, path: Self.path, on: Self.emulator)
        #expect(json.contains(#""reinstalled":true,"deviceCode":"\#(refusal.deviceCode!)""#))
    }

    @Test("an install Android takes removes nothing, with or without the flag")
    func keepsDataWhenItCan() async throws {
        let backend = FakeAppManager(installs: [.success(true)])
        let installed = try await Self.install(backend, reinstall: true)
        #expect(backend.calls == ["install"])
        #expect(installed.reinstalledFor == nil && installed.replaced)
        #expect(AppManagementReport.install(installed, path: Self.path, on: Self.emulator).contains(#""reinstalled":false,"deviceCode":null"#))
    }

    @Test("without the flag the refusal names the command that gets past it, and nothing is removed")
    func namesTheFlag() async throws {
        let backend = FakeAppManager(installs: [.failure(Self.downgrade)])
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, reinstall: false) }
        let command = "offsider app install '/tmp/Build Output/app-debug.apk' --app \(Self.app) --device emulator-5554 --reinstall"
        #expect(error?.hint == command)
        #expect(error?.message.contains("`\(command)`") == true)
        #expect(error?.deviceCode == "INSTALL_FAILED_VERSION_DOWNGRADE")
        #expect(!backend.calls.contains("uninstall"))
    }

    @Test("a refusal removal would not fix is passed on as it was, and nothing is removed")
    func otherRefusals() async throws {
        let backend = FakeAppManager(installs: [.failure(Self.storage)])
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, reinstall: true) }
        #expect(error == Self.storage)
        #expect(backend.calls == ["install"])
    }

    @Test("a copy an app store installed is never removed, with or without the flag, even on an emulator", arguments: [
        ("com.android.vending", true), ("com.android.vending", false), ("com.sec.android.app.samsungapps", true),
    ])
    func storeCopy(installer: String, reinstall: Bool) async throws {
        let backend = FakeAppManager(installs: [.failure(Self.otherKey), .success(false)], installer: installer)
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, allowance: Self.allowance(testDevice: true), reinstall: reinstall) }
        #expect(backend.calls == ["install", "info"])
        #expect(error?.deviceCode == "INSTALL_FAILED_UPDATE_INCOMPATIBLE")
        #expect(error?.hint == nil)
        #expect(error?.message.contains("Offsider will not remove it") == true)
        #expect(error?.message.contains(AppReinstall.stores[installer]!) == true)
    }

    @Test("a phone in personal use is refused the flag before anything is sent, and its refusal offers no removal")
    func personalPhone() async throws {
        let personal = Self.allowance(testDevice: false)
        let route = Self.route(FakeAppManager(installs: []), allowance: personal)
        let refused = #expect(throws: CLIError.self) { try AppReinstall.requireTestDevice(route, gate: AppArgumentTests.gate(personal)) }
        #expect(refused?.reason == .notSupported)
        #expect(refused?.errorDescription?.contains("in personal use") == true && refused?.errorDescription?.contains("Nothing was sent") == true)

        let backend = FakeAppManager(installs: [.failure(Self.downgrade)])
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, allowance: personal, reinstall: false) }
        #expect(error?.hint == nil)
        #expect(error?.message.contains("--reinstall") == false)
        #expect(error?.message.contains("owner's call") == true)
        #expect(!backend.calls.contains("uninstall"))
    }

    @Test("an emulator and a test device pass the flag's check; one managed policy turns off does not")
    func allowedTargets() throws {
        let test = Self.allowance(testDevice: true)
        try AppReinstall.requireTestDevice(Self.route(FakeAppManager(installs: []), allowance: nil), gate: AppArgumentTests.gate(test))
        try AppReinstall.requireTestDevice(Self.route(FakeAppManager(installs: []), allowance: test), gate: AppArgumentTests.gate(test))
        let managed = DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: ManagedDevicePolicy(allowTestDevices: false), list: DeviceAllowList(entries: [test])))
        #expect(throws: CLIError.self) { try AppReinstall.requireTestDevice(Self.route(FakeAppManager(installs: []), allowance: test), gate: managed) }
    }

    @Test("a build Android refuses again after the removal says the app is gone now")
    func secondRefusal() async throws {
        let backend = FakeAppManager(installs: [.failure(Self.otherKey), .failure(Self.storage)])
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, reinstall: true) }
        #expect(error?.message.contains("is not installed now") == true)
        #expect(error?.deviceCode == "INSTALL_FAILED_INSUFFICIENT_STORAGE")
    }

    @Test("a connection lost after the removal still says the app is gone now", arguments: [true, false])
    func lostAfterRemoval(lifecycle: Bool) async throws {
        let lost: any Error = lifecycle ? AppLifecycleError(.installFailed, "The connection dropped.") : CLIError(errorDescription: "adb went away.", reason: .adbCommandFailed)
        let backend = FakeAppManager(installs: [.failure(Self.downgrade), .failure(lost)])
        let error = await #expect(throws: AppLifecycleError.self) { try await Self.install(backend, reinstall: true) }
        #expect(error?.message.contains("removed \(Self.app) and its data") == true && error?.message.contains("is not installed now") == true)
        #expect(error?.message.contains(lifecycle ? "The connection dropped." : "adb went away.") == true)
    }

    @Test("the audit record names the flag, and a plain install stays as it was")
    func auditedAction() throws {
        let flagged = try #require(try OffsiderCommand.parseAsRoot(["app", "install", "/tmp/a.apk", "--device", "emulator-5554", "--reinstall"]) as? AppInstallCommand)
        #expect(AuditTrail.command("app install", action: flagged.auditedAction) == "app install reinstall")
        let plain = try #require(try OffsiderCommand.parseAsRoot(["app", "install", "/tmp/a.apk", "--device", "emulator-5554"]) as? AppInstallCommand)
        #expect(plain.auditedAction == nil)
    }

    @Test("an iOS device is refused the flag before any stack starts", arguments: ["00000000-0000-0000-0000-000000000001", PolicyFixtures.phone])
    func androidOnly(device: String) async throws {
        let command = try #require(try OffsiderCommand.parseAsRoot(["app", "install", "/tmp/Example.app", "--device", device, "--reinstall"]) as? AppInstallCommand)
        let error = await #expect(throws: CLIError.self) { try await command.run() }
        #expect(error?.reason == .usage)
        #expect(error?.errorDescription?.contains("Android only") == true)
    }

    @Test("Android's code reaches the JSON error as deviceCode, listed as device text")
    func errorJSON() {
        let payload = ErrorPayload(Self.downgrade)
        #expect(payload.jsonLine().contains(#""candidates":[],"deviceCode":"INSTALL_FAILED_VERSION_DOWNGRADE""#))
        #expect(payload.untrustedPaths().contains("error.deviceCode"))
        #expect(!ErrorPayload(reason: .installFailed, message: "x").jsonLine().contains("deviceCode"))
    }
}
