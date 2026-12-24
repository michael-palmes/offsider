import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

/// System UI's notification shade or quick settings over the app: `wake` closes it on an emulator or a test device, and a phone in personal use is sent nothing.
/// The dumps are invented, in the window manager's format.
@Suite("The notification shade")
@MainActor
struct AndroidShadeTests {
    static let phone = AndroidBackendHelperTests.phone
    static let emulator = AndroidBackendTests.device
    nonisolated static let app = AndroidSystemWindowTests.app
    nonisolated static let systemUI = "com.android.systemui"
    nonisolated static let shade = AndroidSystemWindowTests.focus(title: "NotificationShade", owner: systemUI)
    nonisolated static let passwordSheet = AndroidSystemWindowTests.focus(title: AndroidPasswordSheetTests.sheetTitle)
    nonisolated static let appInFront = AndroidSystemWindowTests.focus(title: "\(app)/\(app).MainActivity", owner: app)
    nonisolated static let permissionDialog = AndroidSystemWindowTests.focus(
        title: "com.android.permissioncontroller/com.android.permissioncontroller.permission.ui.GrantPermissionsActivity", owner: "com.android.permissioncontroller"
    )
    nonisolated static let collapse = "shell,v2,raw:cmd statusbar collapse"
    nonisolated static let pinned = AndroidAppScope(permitted: [app], managedCeiling: nil)
    nonisolated static let testDevice = AndroidAppScope(permitted: [], managedCeiling: nil, wholeDevice: true)

    /// A USB phone whose focus reads come from `focus` in order, with the screen as `awake` says.
    static func phoneBackend(focus: [String], awake: String = AndroidAwakeStateTests.motoAwake, scope: AndroidAppScope = pinned) async throws -> (AndroidBackend, FakeAdbServer) {
        let reads = ScriptedOutputs(focus)
        let server = AndroidDeviceStateTests.server(devicesList: "R58M123ABC device usb:1-1 model:Pixel_9 transport_id:2\n") { command in
            if command == AndroidForeground.readScript {
                return FakeAdbServer.shell(stdout: "top=  topResumedActivity=ActivityRecord{1a2b u0 \(app)/.MainActivity t12}\nhome=com.example.launcher/.Home\n")
            }
            if command == AndroidWindowFocus.readScript { return FakeAdbServer.shell(stdout: reads.next()) }
            if command == AndroidWindowFocus.keyboardScript { return FakeAdbServer.shell(stdout: "com.example.keyboard/.Service\n") }
            if command == AndroidAwakeState.readScript { return FakeAdbServer.shell(stdout: awake) }
            if command.hasSuffix(AndroidDisplayGeometry.probeScript) { return FakeAdbServer.shell(stdout: AndroidBackendTests.geometryOutput) }
            return FakeAdbServer.shell()
        }
        let backend = try AndroidBackendTests.backend(server)
        backend.appScopes[phone.rawValue] = scope
        try await backend.prepare()
        return (backend, server)
    }

    /// An emulator whose awake reads come from `states` and focus reads from `focus`, each in order.
    static func emulatorBackend(states: [String] = [AndroidAwakeStateTests.motoAwake], focus: [String]) throws -> (AndroidBackend, FakeAdbServer) {
        let reads = ScriptedOutputs(focus)
        let server = AndroidAwakeStateTests.server(states: ScriptedOutputs(states)) { command in
            command == AndroidWindowFocus.readScript ? FakeAdbServer.shell(stdout: reads.next()) : nil
        }
        return (try AndroidAwakeStateTests.backend(server), server)
    }

    static func sent(_ server: FakeAdbServer) -> [String] {
        server.services.filter { $0.contains("input ") || $0.contains("statusbar") || $0.contains("dismiss-keyguard") }
    }

    // MARK: Telling the shade from other windows

    @Test("System UI's panel with focus is the shade or quick settings")
    func panelIsTheShade() {
        #expect(AndroidWindowFocus.parse(Self.shade)?.isShade == true)
    }

    @Test("a permission dialog, a window android owns, the app's own window, an app that borrows the title and System UI's other windows are not the shade", arguments: [
        permissionDialog,
        AndroidSystemWindowTests.focus(),
        appInFront,
        AndroidSystemWindowTests.focus(title: "NotificationShade", owner: app),
        AndroidSystemWindowTests.focus(title: "VolumeDialog", owner: systemUI),
        AndroidSystemWindowTests.focus(title: "StatusBar", owner: systemUI),
    ])
    func otherWindowsAreNot(dump: String) throws {
        #expect(try #require(AndroidWindowFocus.parse(dump)).isShade == false)
    }

    // MARK: Refusals

    @Test("input under the shade on a phone in personal use is refused naming the shade, asks a person to close it, and sends nothing")
    func personalPhoneInput() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade])
        let session = try await backend.openInputSession(for: Self.phone)

        let error = await #expect(throws: AndroidError.self) { try await session.perform(.tapAt(x: 10, y: 10)) }

        #expect(error?.message == "The notification shade or quick settings is open on R58M123ABC, over the app, so Offsider did nothing. Offsider never closes it on a phone in personal use.")
        #expect(error?.ask == "Can you close the notification shade on \(PersonAsk.devicePlaceholder)?")
        #expect(error?.hint == nil)
        #expect(error?.isOtherAppInFront == true)
        #expect(Self.sent(server).isEmpty)
    }

    @Test("Back and Home under the shade on a phone in personal use get the same refusal")
    func personalPhoneButtons() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade])
        let session = try await backend.openInputSession(for: Self.phone)
        for button in [HardwareButton.back, .home] {
            let error = await #expect(throws: AndroidError.self) { try await session.perform(.shortButtonPress(button)) }
            #expect(error?.ask == "Can you close the notification shade on \(PersonAsk.devicePlaceholder)?")
        }
        #expect(Self.sent(server).isEmpty)
    }

    @Test("input under the shade on a test device held to an app names wake as the fix, and asks no person")
    func testDeviceInput() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade], scope: Self.testDevice)
        backend.holdToApp(Self.app, on: Self.phone.rawValue)
        let session = try await backend.openInputSession(for: Self.phone)

        let error = await #expect(throws: AndroidError.self) { try await session.perform(.tapAt(x: 10, y: 10)) }

        #expect(error?.message == "The notification shade or quick settings is open on R58M123ABC, over the app, so Offsider did nothing. Run `offsider wake --device R58M123ABC`, which closes it, then retry.")
        #expect(error?.hint == "offsider wake --device R58M123ABC")
        #expect(error?.ask == nil)
        #expect(Self.sent(server).isEmpty)
    }

    @Test("the lock screen shares the shade's window, so with the keyguard up the refusal stays as it was", arguments: [true, false])
    func lockScreenIsNotTheShade(screenOn: Bool) async throws {
        let awake = AndroidAwakeStateTests.state(screenOn ? "Awake" : "Asleep", showing: true)
        let (backend, _) = try await Self.phoneBackend(focus: [Self.shade], awake: awake)
        let session = try await backend.openInputSession(for: Self.phone)

        let error = await #expect(throws: AndroidError.self) { try await session.perform(.tapAt(x: 10, y: 10)) }

        #expect(error?.message.contains(Self.systemUI) == true)
        #expect(error?.message.contains("notification shade") == false)
        #expect(error?.ask == nil)
    }

    @Test("under an alarm over the lock screen, input is refused without naming a shade or a wake that would do nothing", arguments: [pinned, testDevice])
    func alarmOverLockIsNotTheShade(scope: AndroidAppScope) async throws {
        let covered = AndroidAwakeStateTests.state(showing: true).replacingOccurrences(of: "occluded=false", with: "occluded=true")
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade], awake: covered, scope: scope)
        backend.holdToApp(Self.app, on: Self.phone.rawValue)
        let session = try await backend.openInputSession(for: Self.phone)

        for event in [InputEvent.tapAt(x: 10, y: 10), .shortButtonPress(.home)] {
            let error = await #expect(throws: AndroidError.self) { try await session.perform(event) }
            #expect(error?.isOtherAppInFront == true)
            #expect(error?.message.contains("notification shade") == false)
            #expect(error?.hint == nil && error?.ask == nil)
        }
        #expect(Self.sent(server).isEmpty)
    }

    @Test("a permission dialog stays refused as it was, and costs no screen read")
    func permissionDialogUnchanged() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.permissionDialog])
        let session = try await backend.openInputSession(for: Self.phone)

        let error = await #expect(throws: AndroidError.self) { try await session.perform(.tapAt(x: 10, y: 10)) }

        #expect(error?.message.hasPrefix("A permission dialog is in front on R58M123ABC") == true)
        #expect(error?.message.contains("notification shade") == false)
        #expect(!server.services.contains("shell,v2,raw:" + AndroidAwakeState.readScript))
        #expect(Self.sent(server).isEmpty)
    }

    @Test("a screenshot or tree read under the shade on a phone in personal use names the shade too")
    func personalPhoneReads() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade])
        let ask = "Can you close the notification shade on \(PersonAsk.devicePlaceholder)?"

        let capture = await #expect(throws: AndroidError.self) {
            try await PhoneRead.$overSystemWindow.withValue(true) { try await backend.requireReadableFocus(Self.phone.rawValue) }
        }
        #expect(capture?.ask == ask)

        let tree = try AndroidSystemWindowTests.covered(by: Self.systemUI, title: "")
        let read = await #expect(throws: AndroidError.self) { _ = try await backend.requireReadableWindows(tree, on: Self.phone.rawValue) }
        #expect(read?.ask == ask)
        #expect(Self.sent(server).isEmpty)
    }

    // MARK: The shade and Android's saved-password sheet

    @Test("with the saved-password sheet and the shade both listed, the one that holds the focus is named, in one focus read", arguments: [
        (shade, "offsider wake --device R58M123ABC"),
        (passwordSheet, "offsider alert deny --app \(app) --device R58M123ABC"),
    ])
    func sheetAndShadeListed(focus: String, hint: String) async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [focus], scope: Self.testDevice)
        backend.holdToApp(Self.app, on: Self.phone.rawValue)
        let tree = try AndroidPhoneScopeTests.tree(AndroidPasswordSheetTests.sheetWindow + "," + AndroidPhoneScopeTests.shade)

        let error = await #expect(throws: AndroidError.self) { _ = try await backend.requireReadableWindows(tree, on: Self.phone.rawValue) }

        #expect(error?.hint == hint)
        #expect(AndroidSystemWindowTests.focusReads(server) == 1)
        #expect(Self.sent(server).isEmpty)
    }

    @Test("a lock screen over the saved-password sheet is taken for neither")
    func lockScreenOverSheet() async throws {
        let (backend, _) = try await Self.phoneBackend(focus: [Self.shade], awake: AndroidAwakeStateTests.state(showing: true), scope: Self.testDevice)
        backend.holdToApp(Self.app, on: Self.phone.rawValue)
        let tree = try AndroidPhoneScopeTests.tree(AndroidPasswordSheetTests.sheetWindow + "," + AndroidPhoneScopeTests.shade)

        let error = await #expect(throws: AndroidError.self) { _ = try await backend.requireReadableWindows(tree, on: Self.phone.rawValue) }

        #expect(error?.isOtherAppInFront == true)
        #expect(error?.hint == nil)
    }

    @Test("wake leaves the saved-password sheet up: it is not a shade to close")
    func wakeLeavesSheet() async throws {
        let (emulator, emulatorServer) = try Self.emulatorBackend(focus: [Self.passwordSheet])
        #expect(try await emulator.wake(on: Self.emulator).sent.isEmpty)
        #expect(Self.sent(emulatorServer).isEmpty)

        let (phone, phoneServer) = try await Self.phoneBackend(focus: [Self.passwordSheet], scope: Self.testDevice)
        #expect(try await phone.wake(on: Self.phone).sent.isEmpty)
        #expect(Self.sent(phoneServer).isEmpty)
    }

    // MARK: wake

    @Test("wake on an emulator closes an open shade with one collapse and says so")
    func wakeClosesOnEmulator() async throws {
        let (backend, server) = try Self.emulatorBackend(focus: [Self.shade, Self.shade, Self.appInFront])

        let outcome = try await backend.wake(on: Self.emulator)

        #expect(outcome.sent == ["statusbar collapse"])
        #expect(outcome.closedShade && !outcome.wokeScreen)
        #expect(Self.sent(server) == [Self.collapse])
    }

    @Test("wake on a test device closes an open shade")
    func wakeClosesOnTestDevice() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade, Self.appInFront], scope: Self.testDevice)

        let outcome = try await backend.wake(on: Self.phone)

        #expect(outcome.closedShade)
        #expect(Self.sent(server) == [Self.collapse])
    }

    @Test("wake on a phone in personal use sends nothing for an open shade, and its refusal asks a person")
    func wakeLeavesPersonalPhone() async throws {
        let (backend, server) = try await Self.phoneBackend(focus: [Self.shade])

        let error = await #expect(throws: AndroidError.self) { try await backend.wake(on: Self.phone) }

        #expect(error?.ask == "Can you close the notification shade on \(PersonAsk.devicePlaceholder)?")
        #expect(error?.message.contains("Offsider never closes it on a phone in personal use.") == true)
        #expect(Self.sent(server).isEmpty)
    }

    @Test("wake with no shade open sends nothing more than before, on any device")
    func wakeWithoutShade() async throws {
        let (emulator, emulatorServer) = try Self.emulatorBackend(focus: [Self.appInFront])
        #expect(try await emulator.wake(on: Self.emulator).sent.isEmpty)
        #expect(Self.sent(emulatorServer).isEmpty)

        let (phone, phoneServer) = try await Self.phoneBackend(focus: [Self.appInFront])
        #expect(try await phone.wake(on: Self.phone).sent.isEmpty)
        #expect(Self.sent(phoneServer).isEmpty)
    }

    @Test("a lock screen still leaving through the shade's window just after an unlock is not taken for the shade")
    func wakeAfterUnlockSettles() async throws {
        let states = [AndroidAwakeStateTests.state("Asleep", showing: true, secure: false), AndroidAwakeStateTests.state(secure: false)]
        let (backend, server) = try Self.emulatorBackend(states: states, focus: [Self.shade, Self.appInFront])

        let outcome = try await backend.wake(on: Self.emulator)

        #expect(outcome.sent == ["KEYCODE_WAKEUP", "dismiss-keyguard"])
        #expect(!server.services.contains(Self.collapse))
    }

    @Test("wake leaves a locked or dark screen's focus unread: the lock screen is not a shade to close")
    func wakeLockedReadsNoFocus() async throws {
        let (backend, server) = try Self.emulatorBackend(states: [AndroidAwakeStateTests.state("Asleep", showing: true), AndroidAwakeStateTests.state(showing: true)], focus: [Self.shade])

        let outcome = try await backend.wake(on: Self.emulator)

        #expect(outcome.current.lockScreen == .secure)
        #expect(!server.services.contains("shell,v2,raw:" + AndroidWindowFocus.readScript))
        #expect(!server.services.contains(Self.collapse))
    }

    @Test("wake sends nothing under an alarm over the lock screen, which keeps the focus in the shade's own window")
    func wakeUnderAlarm() async throws {
        let covered = AndroidAwakeStateTests.state(showing: true).replacingOccurrences(of: "occluded=false", with: "occluded=true")
        let (backend, server) = try Self.emulatorBackend(states: [covered], focus: [Self.shade])

        let outcome = try await backend.wake(on: Self.emulator)

        #expect(outcome.current.coveredLock == .secure && outcome.sent.isEmpty)
        #expect(Self.sent(server).isEmpty)
    }

    @Test("a shade that stays open after the collapse is an error naming the screenshot to check with")
    func wakeShadeStaysOpen() async throws {
        let (backend, server) = try Self.emulatorBackend(focus: [Self.shade])

        let error = await #expect(throws: AndroidError.self) { try await backend.wake(on: Self.emulator) }

        #expect(error?.message == "The notification shade on emulator-5556 stayed open after `cmd statusbar collapse`. Check the device with `offsider screenshot --device emulator-5556`, then retry.")
        #expect(server.services.filter { $0 == Self.collapse }.count == 1)
    }
}
