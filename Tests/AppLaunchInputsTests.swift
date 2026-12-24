import Foundation
import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid
@testable import OffsiderIOSDevice

/// An Android backend that records whether a steered launch was sent.
@MainActor
final class FakeSteeredLauncher: FakeDeviceBackend, AppLaunchingWithInputs {
    var installer: String?
    private(set) var calls: [String] = []
    private(set) var sent: AppLaunchInputs?

    init(installer: String?) {
        self.installer = installer
        super.init(platform: .android, trees: [])
    }

    func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo {
        calls.append("info")
        return AppInfo(app: app, installer: installer)
    }

    var echoedFailure: String?

    func launchApp(_ app: String, inputs: AppLaunchInputs, on id: DeviceID) async throws -> AppLaunch {
        calls.append("launch")
        sent = inputs
        if let echoedFailure { throw AppLifecycleError(.failed, echoedFailure) }
        return AppLaunch(app: app, start: .cold, restarted: true)
    }

    func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
    func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop { AppStop(app: app, wasRunning: nil) }
    func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { AppLaunch(app: app, start: nil, restarted: restart) }
}

@Suite("app launch --arg and --extra")
@MainActor
struct AppLaunchInputsTests {
    static let secret = "s3cr3t-token-value"
    static let app = AppReinstallTests.app
    static let emulator = AppReinstallTests.emulator

    @Test("extras split at the first =, so a value may hold one, and an empty value is kept")
    func parsesExtras() throws {
        let inputs = try AppLaunchInputs.parse(arguments: ["-SeedFixture", "YES"], extras: ["mode=fixture", "query=a=b", "empty="])
        #expect(inputs.arguments == ["-SeedFixture", "YES"])
        #expect(inputs.extras == [.init(key: "mode", value: "fixture"), .init(key: "query", value: "a=b"), .init(key: "empty", value: "")])
    }

    @Test("a refusal never echoes the value it refused", arguments: [
        ([String](), ["\(secret)"]),
        ([String](), ["bad key=\(secret)"]),
        ([String](), ["9key=\(secret)"]),
        (["\(secret)\n"], [String]()),
        ([String](), ["k=\(secret)\t"]),
        ([String(repeating: "x", count: 1025) + secret], [String]()),
        ([String](), ["k=\u{202E}\(secret)"]),
    ] as [([String], [String])])
    func refusesWithoutEcho(arguments: [String], extras: [String]) {
        let error = #expect(throws: AppLaunchInputError.self) { try AppLaunchInputs.parse(arguments: arguments, extras: extras) }
        #expect(error?.message.contains(Self.secret) == false)
    }

    @Test("counts, a key named twice and the total size are capped")
    func caps() {
        #expect(throws: AppLaunchInputError.self) { try AppLaunchInputs.parse(arguments: Array(repeating: "a", count: 33), extras: []) }
        #expect(throws: AppLaunchInputError.self) { try AppLaunchInputs.parse(arguments: [], extras: (0..<33).map { "k\($0)=v" }) }
        #expect(throws: AppLaunchInputError.self) { try AppLaunchInputs.parse(arguments: [], extras: ["k=a", "k=b"]) }
        #expect(throws: AppLaunchInputError.self) { try AppLaunchInputs.parse(arguments: Array(repeating: String(repeating: "x", count: 1000), count: 9), extras: []) }
        #expect(throws: Never.self) { try AppLaunchInputs.parse(arguments: Array(repeating: String(repeating: "x", count: 1000), count: 8), extras: []) }
    }

    @Test("the command takes values that start with a dash, and refuses a bad one at parsing")
    func commandParsing() throws {
        let command = try #require(try OffsiderCommand.parseAsRoot(["app", "launch", "--arg", "-SeedFixture", "--arg", "YES", "--app", Self.app, "--device", "00000000-0000-0000-0000-000000000001"]) as? AppLaunchCommand)
        #expect(command.arguments == ["-SeedFixture", "YES"])
        #expect(throws: (any Error).self) { try OffsiderCommand.parseAsRoot(["app", "launch", "--extra", "novalue", "--app", Self.app, "--device", "emulator-5554"]) }
    }

    @Test("each flag is refused on the other platform before routing, naming the right one")
    func wrongPlatform() {
        let arg = #expect(throws: CLIError.self) { try AppLaunchSteering.requirePlatform(AppLaunchInputs(arguments: ["x"]), "emulator-5554") }
        #expect(arg?.errorDescription?.contains("--extra key=value") == true)
        let extra = #expect(throws: CLIError.self) { try AppLaunchSteering.requirePlatform(AppLaunchInputs(extras: [.init(key: "k", value: "v")]), "00000000-0000-0000-0000-000000000001") }
        #expect(extra?.errorDescription?.contains("--arg") == true)
        #expect(throws: Never.self) { try AppLaunchSteering.requirePlatform(AppLaunchInputs(arguments: ["x"]), "00008130-0000000000000ABC") }
    }

    @Test("simctl gets the arguments after the bundle ID, and a plain launch is unchanged")
    func simctlArguments() {
        #expect(SimulatorApps.launchArguments(udid: "U", bundleID: Self.app, restart: true, arguments: ["-a", "--b"]) == ["simctl", "launch", "--terminate-running-process", "U", Self.app, "-a", "--b"])
        #expect(SimulatorApps.launchArguments(udid: "U", bundleID: Self.app, restart: false) == ["simctl", "launch", "U", Self.app])
    }

    @Test("devicectl gets -- before the bundle ID only when there are arguments, so -x never reads as its own option")
    func devicectlArguments() {
        let steered = DevicectlAppProcess.launchArguments(udid: "U", bundleID: Self.app, restart: true, arguments: ["--device", "other"])
        #expect(Array(steered.suffix(4)) == ["--", Self.app, "--device", "other"])
        #expect(steered.firstIndex(of: "--")! < steered.lastIndex(of: "--device")!)
        #expect(DevicectlAppProcess.launchArguments(udid: "U", bundleID: Self.app, restart: false).last == Self.app)
        #expect(!DevicectlAppProcess.launchArguments(udid: "U", bundleID: Self.app, restart: false).contains("--"))
    }

    @Test("Android sends each extra single-quoted with --es before the component, after the stop")
    func androidScript() async throws {
        let (backend, server) = try AndroidAppLifecycleTests.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\nLaunchState: COLD\nTotalTime: 900\n") }
        let inputs = AppLaunchInputs(extras: [.init(key: "mode", value: "it's $(reboot)")])
        let launch = try await backend.launchApp(AndroidAppLifecycleTests.package, inputs: inputs, on: AndroidAppLifecycleTests.device)
        #expect(launch.start == .cold && launch.restarted)
        let script = try #require(AndroidAppLifecycleTests.shellCommands(server).last)
        #expect(script.contains(#" --es 'mode' 'it'\''s $(reboot)' -n "$c""#))
        let stop = try #require(script.range(of: "am force-stop \"$p\""))
        let start = try #require(script.range(of: "am start -W"))
        #expect(stop.lowerBound < start.lowerBound)
    }

    @Test("a plain Android launch sends no extras")
    func androidPlain() {
        #expect(!AndroidAppPackage.launchScript(package: Self.app, restart: false).contains("--es"))
    }

    @Test("on Android a copy an app store installed is refused after one read, and nothing is launched", arguments: ["com.android.vending", "com.sec.android.app.samsungapps", "com.amazon.venezia", "com.huawei.appmarket"])
    func storeCopyRefused(installer: String) async {
        let backend = FakeSteeredLauncher(installer: installer)
        let error = await #expect(throws: AppLifecycleError.self) {
            _ = try await AppLaunchSteering.launch(Self.app, inputs: AppLaunchInputs(extras: [.init(key: "k", value: "v")]), backend: backend, on: Self.emulator)
        }
        #expect(error?.message.contains(AppReinstall.stores[installer]!) == true)
        #expect(backend.calls == ["info"])
    }

    @Test("a debug build that adb or Android Studio installed is launched with its extras")
    func debugBuildLaunched() async throws {
        let backend = FakeSteeredLauncher(installer: "com.android.shell")
        let inputs = AppLaunchInputs(extras: [.init(key: "mode", value: "fixture")])
        _ = try await AppLaunchSteering.launch(Self.app, inputs: inputs, backend: backend, on: Self.emulator)
        #expect(backend.calls == ["info", "launch"])
        #expect(backend.sent == inputs)
    }

    @Test("a device tool's failure that echoes a value shows <redacted> instead; one that echoes none is passed on as it was")
    func failureNeverEchoesValues() async throws {
        let backend = FakeSteeredLauncher(installer: nil)
        let inputs = AppLaunchInputs(extras: [.init(key: "token", value: Self.secret), .init(key: "on", value: "1")])
        backend.echoedFailure = "Unexpected argument '\(Self.secret)' after 1 try"
        let echoed = await #expect(throws: CLIError.self) { _ = try await AppLaunchSteering.launch(Self.app, inputs: inputs, backend: backend, on: Self.emulator) }
        #expect(echoed?.errorDescription == "Unexpected argument '<redacted>' after 1 try")
        backend.echoedFailure = "The device went away."
        let plain = await #expect(throws: AppLifecycleError.self) { _ = try await AppLaunchSteering.launch(Self.app, inputs: inputs, backend: backend, on: Self.emulator) }
        #expect(plain?.localizedDescription == "The device went away.")
    }

    @Test("a phone in personal use is refused before anything is sent; a test device is not")
    func personalPhone() throws {
        let personal = AppReinstallTests.allowance(testDevice: false)
        let backend = FakeSteeredLauncher(installer: nil)
        let route = DeviceRouter.Route(backend: backend, device: AppReinstallTests.phone, allowance: personal)
        let refused = #expect(throws: CLIError.self) { try AppLaunchSteering.requireTestDevice(route, gate: AppArgumentTests.gate(personal)) }
        #expect(refused?.errorDescription?.contains("steer an app into a test mode") == true)
        #expect(refused?.errorDescription?.contains("Nothing was sent.") == true)
        #expect(backend.calls.isEmpty)
        let test = AppReinstallTests.allowance(testDevice: true)
        let testRoute = DeviceRouter.Route(backend: backend, device: AppReinstallTests.phone, allowance: test)
        #expect(throws: Never.self) { try AppLaunchSteering.requireTestDevice(testRoute, gate: AppArgumentTests.gate(test)) }
    }

    @Test("an evidence or person-step line shows <redacted> for every value, in both forms and even when it starts with a dash")
    func redacted() {
        let line = SelectorRedaction.redacted(["app", "launch", "--arg", "-\(Self.secret)", "--arg=\(Self.secret)", "--extra", "k=\(Self.secret)", "--extra=k=\(Self.secret)", "--app", Self.app])
        #expect(!line.joined(separator: " ").contains(Self.secret))
        #expect(line.filter { $0.hasSuffix(BatchStepRedaction.marker) }.count == 4)
        #expect(line.suffix(2) == ["--app", Self.app])
    }

    @Test("a test device's audit record names --arg or --extra by option alone, never a key or value")
    func auditedByName() throws {
        let steered = try AppLaunchCommand.parse(["--arg", "-\(Self.secret)", "--arg", Self.secret, "--app", Self.app, "--device", "00008130-0000000000000ABC"])
        let extra = try AppLaunchCommand.parse(["--extra", "fixtureKey=\(Self.secret)", "--app", Self.app, "--device", AppReinstallTests.phone.rawValue])
        #expect(steered.auditedAction == "arg")
        #expect(extra.auditedAction == "extra")
        #expect(try AppLaunchCommand.parse(["--restart", "--app", Self.app, "--device", AppReinstallTests.phone.rawValue]).auditedAction == nil)
        let home = try makePolicyHome()
        defer { try? FileManager.default.removeItem(atPath: home) }
        for (command, platform) in [(steered, DevicePlatform.ios), (extra, .android)] {
            let trail = AuditFixtures.trail(home: home, command: AuditTrail.command("app launch", action: command.auditedAction))
            trail.record([AuditEvent(.ran, platform: platform, key: PolicyFixtures.serial, app: Self.app, exit: 0, testDevice: true)])
        }
        #expect(try AuditFixtures.objects(home).map { $0["command"] as? String } == ["app launch arg", "app launch extra"])
        let text = AuditFixtures.text(home)
        #expect(!text.contains(Self.secret))
        #expect(!text.contains("fixtureKey"))
    }

    @Test("an iPhone launches its own build with the arguments after --")
    func iPhoneDeveloperBuild() async throws {
        let apps = IOSDeviceAppLifecycleTests.reply(#"{"apps":[{"bundleIdentifier":"\#(IOSDeviceAppLifecycleTests.app)","name":"Offsider Playground","builtByDeveloper":true}]}"#)
        let (backend, devicectl) = try IOSDeviceAppLifecycleTests.setUp(["apps": apps, "launch": IOSDeviceAppLifecycleTests.launched])
        let launch = try await backend.launchApp(IOSDeviceAppLifecycleTests.app, inputs: AppLaunchInputs(arguments: ["-SeedFixture", "YES"]), on: IOSDeviceAppLifecycleTests.phone)
        #expect(launch.restarted && launch.start == .cold)
        let sent = try #require(devicectl.calls.first { $0.starts(with: ["device", "process", "launch"]) })
        #expect(Array(sent.suffix(4)) == ["--", IOSDeviceAppLifecycleTests.app, "-SeedFixture", "YES"])
        #expect(sent.contains("--terminate-existing"))
    }

    @Test("an iPhone copy from the App Store or TestFlight is refused and nothing is launched")
    func iPhoneStoreCopy() async throws {
        let (backend, devicectl) = try IOSDeviceAppLifecycleTests.setUp(["apps": IOSDeviceAppLifecycleTests.apps(), "launch": IOSDeviceAppLifecycleTests.launched])
        let error = await #expect(throws: AppLifecycleError.self) {
            _ = try await backend.launchApp(IOSDeviceAppLifecycleTests.app, inputs: AppLaunchInputs(arguments: [Self.secret]), on: IOSDeviceAppLifecycleTests.phone)
        }
        #expect(error?.message.contains("not a developer build") == true)
        #expect(error?.message.contains(Self.secret) == false)
        #expect(!devicectl.calls.contains { $0.starts(with: ["device", "process", "launch"]) })
    }
}
