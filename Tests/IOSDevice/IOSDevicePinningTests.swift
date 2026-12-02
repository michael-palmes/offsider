import ArgumentParser
import Foundation
@testable import Offsider
import OffsiderCore
@testable import OffsiderIOSDevice
import Testing

@Suite("Pinned app on a physical iPhone")
@MainActor
struct IOSDevicePinningTests {
    static let phone = DeviceID(rawValue: IOSDeviceFixtures.phone, platform: .ios)
    static let playground = "com.mpalmes.offsider.playground"
    static let allowance = DeviceAllowance(platform: .ios, key: IOSDeviceFixtures.phone, name: "Test iPhone", added: Date(), expires: nil, apps: [playground])

    static func backend(_ transport: FakeRunnerTransport, onUSB: Bool = true, apps: [String] = [playground], timings: LockedBox<[String]>? = nil) throws -> IOSDeviceBackend {
        var host = IOSDeviceHost.fake(
            try FakeDevicectl.listing("devicectl-list-xcode26.json"),
            usbmux: onUSB ? FakeUsbmuxListing.onUSB(IOSDeviceFixtures.phone) : FakeUsbmuxListing([])
        )
        host.runnerConnector = FakeRunnerConnector(transport: transport)
        if let timings { host.timing = .printing { line in timings.value.append(line) } }
        let backend = IOSDeviceBackend(host: host) { _, _ in }
        backend.input.coreDeviceVersion = { CoreDeviceVersion("518.24") }
        let allowance = DeviceAllowance(platform: .ios, key: IOSDeviceFixtures.phone, name: "Test iPhone", added: Date(), expires: nil, apps: apps)
        let policy = PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [allowance]))
        IOSDevicePinning.configure(backend, allowance: allowance, policy: policy, profileBundleID: { nil })
        return backend
    }

    @Test("the pin is --app, else offsider.login.json's bundleId, else the allowance's only app")
    func defaultPin() {
        #expect(IOSDevicePinning.defaultPin(profile: "com.example.login", allowance: Self.allowance) == "com.example.login")
        #expect(IOSDevicePinning.defaultPin(profile: nil, allowance: Self.allowance) == Self.playground)
        let two = DeviceAllowance(platform: .ios, key: IOSDeviceFixtures.phone, name: "Test iPhone", added: Date(), expires: nil, apps: [Self.playground, "com.example.two"])
        #expect(IOSDevicePinning.defaultPin(profile: nil, allowance: two) == nil)
    }

    @Test("with no app named the command is a usage error (exit 64) and nothing reaches the runner")
    func noPinIsUsage() async throws {
        let transport = FakeRunnerTransport()
        let backend = try Self.backend(transport, apps: [])
        let error = await #expect(throws: IOSDeviceError.self) { try await backend.requirePinnedAppInFront(Self.phone) }
        #expect(error?.reason == .usage)
        #expect(error?.message.contains("Pass --app <bundle-id>") == true)
        #expect(transport.calls.isEmpty)
    }

    @Test("a batch's --app counts before its input session opens, so a phone with no pinned app takes the batch, and without it nothing is sent")
    func batchAppBeforeSession() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        let backend = try Self.backend(transport, apps: [Self.playground, "com.example.two"])
        let route = DeviceRouter.Route(backend: backend, device: Self.phone)

        let unnamed = try Batch.parse(["--device", IOSDeviceFixtures.phone, "--no-settle", "--step", "tap -x 10 -y 20"])
        let error = await #expect(throws: IOSDeviceError.self) { try await unnamed.run(on: route, logger: OffsiderLogger()) }
        #expect(error?.reason == .usage)
        #expect(!transport.calls.contains { $0.path == "/tap-point" })

        let named = try Batch.parse(["--device", IOSDeviceFixtures.phone, "--app", Self.playground, "--no-settle", "--step", "tap -x 10 -y 20"])
        try await named.run(on: route, logger: OffsiderLogger())
        #expect(transport.calls.last?.path == "/tap-point")
        #expect(transport.calls.last?.body["app"] == AnyHashable(Self.playground))
    }

    @Test("rn tools off on a phone with no app named says to pass --app, not that the screen cannot be read")
    func rnToolsOffNamesTheApp() async throws {
        let transport = FakeRunnerTransport()
        let backend = try Self.backend(transport, apps: [])
        let route = DeviceRouter.Route(backend: backend, device: Self.phone)
        let error = await #expect(throws: IOSDeviceError.self) {
            _ = try await RNToolsOff.parse(["--device", IOSDeviceFixtures.phone]).turnOff(on: route, clock: .live)
        }
        #expect(error?.reason == .usage)
        #expect(error?.message.contains("Pass --app <bundle-id>") == true)
    }

    /// Commands with `--device` that never read or drive a phone's screen: refused on a phone, a setting, or their own `--app`.
    static let noScreenOnPhone: Set<String> = [
        "device-session serve", "android-session serve", "doctor", "logs", "notifications", "displays", "shake", "login", "credential", "rn prepare", "rn open",
        "orientation", "posture", "appearance", "content-size", "device-settings", "permission", "alert", "status-bar", "biometric", "stay-awake", "airplane", "screen-reader", "wake", "sleep", "unlock-code",
        "devices add", "devices status", "devices remove", "runner status", "runner build", "runner stop",
        "session status", "session stop", "lease", "run start", "run stop", "run status",
    ]

    @Test("every command with --device takes --app unless it never reads or drives a phone's screen, as the refusal without one says")
    func appOptionOnEveryPhoneCommand() {
        func leaves(_ command: any ParsableCommand.Type, path: [String]) -> [(String, any ParsableCommand.Type)] {
            let name = path + [command._commandName]
            let children = command.configuration.subcommands
            return children.isEmpty ? [(name.dropFirst().joined(separator: " "), command)] : children.flatMap { leaves($0, path: name) }
        }
        let missing = leaves(OffsiderCommand.self, path: []).filter { name, command in
            let help = command.helpMessage(columns: 400)
            return help.contains("\n  --device <") && !help.contains("--app <bundle-id>") && !Self.noScreenOnPhone.contains(name)
        }.map(\.0)
        #expect(missing.isEmpty, "\(missing)")
    }

    @Test("a deny-listed or unpinned app is app_not_allowed before the runner is asked")
    func refusedApps() async throws {
        let transport = FakeRunnerTransport()
        let backend = try Self.backend(transport)
        backend.targetApp = "com.apple.mobilesafari"
        let browser = await #expect(throws: IOSDeviceError.self) { try await backend.requirePinnedAppInFront(Self.phone) }
        #expect(browser?.reason == .appNotAllowed)
        #expect(browser?.isOtherAppInFront == false)
        backend.targetApp = "com.example.other"
        let other = await #expect(throws: IOSDeviceError.self) { _ = try await backend.rawAccessibilitySource(for: Self.phone) }
        #expect(other?.reason == .appNotAllowed)
        // The command keeps the apps already pinned and adds this one.
        #expect(other?.message.contains("`offsider devices add --device \(IOSDeviceFixtures.phone) --app ") == true, "\(other?.message ?? "")")
        #expect(other?.message.contains(" --app com.example.other`") == true)
        #expect(transport.calls.isEmpty)
    }

    @Test("input is refused with nothing sent while another app is in front, and goes through once the pinned app is")
    func inputNeedsPinnedAppInFront() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = "com.example.other"
        let backend = try Self.backend(transport)
        let error = await #expect(throws: IOSDeviceError.self) { try await backend.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20)) }
        #expect(error?.reason == .appNotAllowed)
        #expect(error?.message.contains("com.example.other is in front") == true)
        #expect(error?.isOtherAppInFront == true, "a wait sits this out")
        #expect(!transport.calls.contains { $0.path == "/tap-point" })

        transport.foregroundApp = Self.playground
        try await backend.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20))
        #expect(transport.calls.last?.path == "/tap-point")
        #expect(transport.calls.last?.body["app"] == AnyHashable(Self.playground))
    }

    @Test("input for a pinned app under a system prompt names the prompt, not SpringBoard, with nothing sent")
    func promptOverPinnedApp() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = "com.apple.springboard"
        transport.foregroundPrompt = "“Demo” would like to paste from “Notes”"
        let backend = try Self.backend(transport)
        let error = await #expect(throws: IOSDeviceError.self) { try await backend.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20)) }
        #expect(error?.reason == .systemPromptInFront)
        #expect(error?.message.contains("“Demo” would like to paste from “Notes”") == true)
        #expect(!transport.calls.contains { $0.path == "/tap-point" })
    }

    private static func testDeviceBackend(_ transport: FakeRunnerTransport) throws -> IOSDeviceBackend {
        var host = IOSDeviceHost.fake(try FakeDevicectl.listing("devicectl-list-xcode26.json"), usbmux: FakeUsbmuxListing.onUSB(IOSDeviceFixtures.phone))
        host.runnerConnector = FakeRunnerConnector(transport: transport)
        let whole = IOSDeviceBackend(host: host) { _, _ in }
        whole.input.coreDeviceVersion = { CoreDeviceVersion("518.24") }
        let allowance = DeviceAllowance(platform: .ios, key: IOSDeviceFixtures.phone, name: "Test iPhone", added: Date(), expires: nil, apps: [], testDevice: true)
        IOSDevicePinning.configure(whole, allowance: allowance, policy: PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [allowance])), profileBundleID: { nil })
        return whole
    }

    @Test("a read under a system prompt gives a test device's agent the alert command that answers it, and any other device's only a request to a person")
    func promptAdviceFollowsTheAllowance() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        let pinned = try Self.backend(transport)
        pinned.targetApp = Self.playground
        transport.promptOverApp = "Allow?"
        let asks = await #expect(throws: IOSDeviceError.self) { _ = try await pinned.rawAccessibilitySource(for: Self.phone) }
        #expect(asks?.reason == .systemPromptInFront)
        #expect(asks?.ask != nil)
        #expect(asks?.hint == nil)

        let whole = try Self.testDeviceBackend(transport)
        whole.targetApp = Self.playground
        let may = await #expect(throws: IOSDeviceError.self) { _ = try await whole.rawAccessibilitySource(for: Self.phone) }
        #expect(may?.reason == .systemPromptInFront)
        #expect(may?.reason.exitCode == .deviceUnavailable)
        #expect(may?.ask == nil, "an agent may answer a test device's prompt, so it never asks a person")
        #expect(may?.isOtherAppInFront == false, "a wait fails at once, as nobody else will answer it")
        #expect(may?.message.contains("Allow?") == true)
        #expect(may?.message.contains("Retry") == false)
        #expect(may?.message.contains("`offsider alert show --app \(Self.playground) --device \(IOSDeviceFixtures.phone)`, which answers it too") == true)
        #expect(may?.hint == "offsider alert show --app \(Self.playground) --device \(IOSDeviceFixtures.phone)")
    }

    @Test("input the runner sends for a named app under a prompt names, on a test device, the alert command that answers it, and elsewhere asks a person")
    func promptOverNamedAppForInput() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        transport.promptOverApp = "“Playground” Would Like to Send You Notifications"
        let whole = try Self.testDeviceBackend(transport)
        whole.targetApp = Self.playground
        let may = await #expect(throws: IOSDeviceError.self) { try await whole.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20)) }
        #expect(may?.reason == .systemPromptInFront)
        #expect(may?.ask == nil)
        #expect(may?.message.contains("Would Like to Send You Notifications") == true)
        #expect(may?.message.contains("Read it with `offsider alert show --app \(Self.playground) --device \(IOSDeviceFixtures.phone)`, which answers it too when it is \(Self.playground)'s permission prompt") == true)
        #expect(may?.message.hasSuffix("taps with `offsider tap --label <button> --device \(IOSDeviceFixtures.phone)`.") == true)

        let pinned = try Self.backend(transport)
        pinned.targetApp = Self.playground
        let asks = await #expect(throws: IOSDeviceError.self) { try await pinned.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20)) }
        #expect(asks?.reason == .systemPromptInFront)
        #expect(asks?.ask == "Can you answer the system prompt on \(PersonAsk.devicePlaceholder)?")
        #expect(asks?.message.contains("offsider tap") == false, "a phone in personal use never gets the commands that answer its prompts")
    }

    @Test("the read a prompt's error names reaches the runner without an app, so it reads what is in front")
    func namedReadAnswersOnATestDevice() async throws {
        let transport = FakeRunnerTransport()
        transport.promptOverApp = "Allow?"
        let whole = try Self.testDeviceBackend(transport)
        _ = try await whole.rawAccessibilitySource(for: Self.phone)
        #expect(transport.calls.last?.path == "/snapshot")
        #expect(transport.calls.last?.body["app"] == nil)
    }

    @Test("a read on a test device that times out names the read that works, not a retry")
    func timeoutOnATestDevice() async throws {
        let transport = FakeRunnerTransport()
        transport.timesOut = "/snapshot"
        let whole = try Self.testDeviceBackend(transport)
        whole.targetApp = Self.playground
        let error = await #expect(throws: IOSDeviceError.self) { _ = try await whole.rawAccessibilitySource(for: Self.phone) }
        #expect(error?.reason == .runnerUnavailable)
        #expect(error?.message.contains("Retry") == false)
        #expect(error?.hint == "offsider describe-ui --summary --device \(IOSDeviceFixtures.phone)")
    }

    static func foregroundChecks(_ transport: FakeRunnerTransport) -> Int {
        transport.calls.filter { $0.path == "/foreground" }.count
    }

    @Test("a capture after input asks the runner again, timed as foreground-recheck; captures alone keep the two-second reuse video relies on")
    func recheckAfterInput() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        let timings = LockedBox<[String]>([])
        let backend = try Self.backend(transport, timings: timings)

        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        #expect(Self.foregroundChecks(transport) == 1)

        let session = try await backend.openInputSession(for: Self.phone)
        try await session.perform(.tapAt(x: 10, y: 20))
        let afterOpen = Self.foregroundChecks(transport)
        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        #expect(Self.foregroundChecks(transport) == afterOpen + 1)
        #expect(timings.value.contains { $0.hasPrefix("offsider timing: foreground-recheck ") })

        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        try await session.perform(.tapAt(x: 10, y: 20))
        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        #expect(Self.foregroundChecks(transport) == afterOpen + 2)
    }

    @Test("a tap that opens another app is caught by the capture that follows it")
    func tapThenCaptureRefused() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        let backend = try Self.backend(transport)
        let session = try await backend.openInputSession(for: Self.phone)
        try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2)
        try await session.perform(.tapAt(x: 10, y: 20))
        transport.foregroundApp = "com.apple.mobilesafari"
        let error = await #expect(throws: IOSDeviceError.self) { try await backend.requirePinnedAppInFront(Self.phone, maxAge: 2) }
        #expect(error?.reason == .appNotAllowed)
    }

    @Test("a device usbmuxd no longer lists on USB gets no input")
    func cablePulled() async throws {
        let transport = FakeRunnerTransport()
        transport.foregroundApp = Self.playground
        let backend = try Self.backend(transport, onUSB: false)
        let error = await #expect(throws: IOSDeviceError.self) { try await backend.openInputSession(for: Self.phone).perform(.tapAt(x: 10, y: 20)) }
        #expect(error?.reason == .deviceNotWired)
        #expect(!transport.calls.contains { $0.path == "/tap-point" })
    }

    @Test("the runner's 409 app_not_in_front is app_not_allowed")
    func runnerConflict() async throws {
        let transport = FakeRunnerTransport()
        transport.failure = ("/snapshot", 409, "app_not_in_front")
        let client = RunnerClient(udid: IOSDeviceFixtures.phone, token: "t", transport: transport)
        let error = await #expect(throws: IOSDeviceError.self) { _ = try await client.snapshot(app: Self.playground) }
        #expect(error?.reason == .appNotAllowed)
    }

    @Test("a backend the CLI did not configure enforces no pin")
    func unconfigured() async throws {
        var host = IOSDeviceHost.fake(try FakeDevicectl.listing("devicectl-list-xcode26.json"))
        host.runnerConnector = FakeRunnerConnector(transport: FakeRunnerTransport())
        let backend = IOSDeviceBackend(host: host) { _, _ in }
        try await backend.requirePinnedAppInFront(Self.phone)
    }
}
