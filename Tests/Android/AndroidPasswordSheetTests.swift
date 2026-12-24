import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

/// Android's saved-password sheet over the app a test device is held to: a read walks the sheet alone, as it holds the focus, and the window manager names the app beneath it.
/// The dumps are invented, in the helper's, uiautomator's and the window manager's formats.
@Suite("The saved-password sheet on a test device")
@MainActor
struct AndroidPasswordSheetTests {
    static let phone = AndroidSystemWindowTests.phone
    nonisolated static let app = AndroidSystemWindowTests.app
    nonisolated static let sheetTitle = "Autofill options"
    static var deny: String { "offsider alert deny --app \(app) --device \(phone.rawValue)" }

    /// The sheet's window as the helper lists it when it is the only window walked.
    static let sheetWindow = #"{"id":2400,"type":"system","layer":5,"title":"\#(sheetTitle)","displayId":0,"bounds":[0,1400,1080,2424],"active":true,"focused":true,"root":{"i":9,"class":"android.widget.FrameLayout","package":"android","resourceId":"android:id/autofill_dialog_picker","bounds":[0,1400,1080,2424],"children":[{"i":10,"class":"android.widget.Button","package":"android","resourceId":"android:id/autofill_dialog_yes","text":"Continue","bounds":[560,2200,1040,2330],"clickable":true,"focusable":true},{"i":11,"class":"android.widget.Button","package":"android","resourceId":"android:id/autofill_dialog_no","text":"No thanks","bounds":[40,2200,520,2330],"clickable":true,"focusable":true}]}}"#

    /// The same sheet as `uiautomator dump` gives it; `package` other than android makes a look-alike.
    nonisolated static func sheetDump(package: String = "android") -> String {
        let flags = #"checkable="false" checked="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" hint="""#
        return """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="android:id/autofill_dialog_picker" class="android.widget.FrameLayout" package="\(package)" content-desc="" clickable="false" \(flags) bounds="[0,1400][1080,2424]"><node index="0" text="Continue" resource-id="android:id/autofill_dialog_yes" class="android.widget.Button" package="\(package)" content-desc="" clickable="true" \(flags) bounds="[560,2200][1040,2330]" /><node index="1" text="No thanks" resource-id="android:id/autofill_dialog_no" class="android.widget.Button" package="\(package)" content-desc="" clickable="true" \(flags) bounds="[40,2200][520,2330]" /></node></hierarchy>
        """
    }

    nonisolated static let testDevice = AndroidAppScope(permitted: [], managedCeiling: nil, wholeDevice: true)

    /// A phone held to the app, whose focus is `focus` and whose read is `dump` through uiautomator.
    static func backend(focus: String, dump: String? = sheetDump(), scope: AndroidAppScope = testDevice) async throws -> (AndroidBackend, FakeAdbServer) {
        let server = AndroidDeviceStateTests.server(devicesList: "R58M123ABC device usb:1-1 model:Pixel_9 transport_id:2\n") { command in
            if command == AndroidForeground.readScript {
                return FakeAdbServer.shell(stdout: "top=  topResumedActivity=ActivityRecord{1a2b u0 \(app)/.MainActivity t12}\nhome=com.example.launcher/.Home\n")
            }
            if command == AndroidWindowFocus.readScript { return FakeAdbServer.shell(stdout: focus) }
            if command == AndroidWindowFocus.keyboardScript { return FakeAdbServer.shell(stdout: "com.example.keyboard/.Service\n") }
            if command.hasSuffix(AndroidDisplayGeometry.probeScript) { return FakeAdbServer.shell(stdout: AndroidBackendTests.geometryOutput) }
            if command.contains("uiautomator dump") { return dump.map { FakeAdbServer.shell(stdout: $0) } ?? FakeAdbServer.shell(status: 1) }
            return FakeAdbServer.shell()
        }
        let host = AndroidTestHost.make(home: try AndroidTestHost.homeWithSDK(), environment: ["OFFSIDER_ANDROID_TREE": "uiautomator"], adb: server)
        let backend = AndroidBackend(host: host) { _, _ in }
        backend.appScopes[phone.rawValue] = scope
        _ = backend.selectApp(app, on: phone.rawValue)
        try await backend.prepare()
        return (backend, server)
    }

    static func inputSent(_ server: FakeAdbServer) -> Bool {
        server.services.contains { $0.contains("input ") && !$0.contains("dumpsys input ") }
    }

    // MARK: Who is beneath

    @Test("the app beneath is the one focused app under a window android owns, and nothing else", arguments: [
        (AndroidWindowFocus(title: sheetTitle, owner: "android", focusedApps: [app]), app),
        (AndroidWindowFocus(title: sheetTitle, owner: "android", focusedApps: [app, app]), app),
        (AndroidWindowFocus(title: "\(app)/.MainActivity", owner: app, focusedApps: [app]), nil),
        (AndroidWindowFocus(title: sheetTitle, owner: "com.android.systemui", focusedApps: [app]), nil),
        (AndroidWindowFocus(title: sheetTitle, owner: "android", focusedApps: [app, "com.example.other"]), nil),
        (AndroidWindowFocus(title: sheetTitle, owner: "android", focusedApps: []), nil),
        (AndroidWindowFocus(title: "Choose an app", owner: "android", focusedApps: ["android"]), nil),
        (AndroidWindowFocus(title: sheetTitle, owner: nil, focusedApps: [app]), nil),
    ] as [(AndroidWindowFocus, String?)])
    func appBeneath(focus: AndroidWindowFocus, expected: String?) {
        #expect(AndroidBackend.appBeneath(focus) == expected)
    }

    @Test("an emulator's window manager names the app beneath the sheet in one focus read")
    func emulatorNamesTheApp() async throws {
        let focus = AndroidSystemWindowTests.focus(title: Self.sheetTitle)
        let server = AndroidDeviceStateTests.server { command in
            command == AndroidWindowFocus.readScript ? FakeAdbServer.shell(stdout: focus) : FakeAdbServer.shell()
        }
        let backend = try AndroidBackendTests.backend(server)
        #expect(try await backend.appBeneathSystemWindow(on: DeviceID(rawValue: "emulator-5556", platform: .android)) == Self.app)
        #expect(server.services.filter { $0.hasSuffix(AndroidWindowFocus.readScript) }.count == 1)
    }

    // MARK: Refusals name the way out

    @Test("a read under the sheet on a test device held to the app names alert deny, as tap --id meets it")
    func readNamesDeny() async throws {
        let (backend, _) = try await Self.backend(focus: AndroidSystemWindowTests.focus(title: Self.sheetTitle))
        let error = await #expect(throws: AndroidError.self) {
            _ = try await backend.requireReadableWindows(try AndroidPhoneScopeTests.tree(Self.sheetWindow), on: Self.phone.rawValue)
        }
        #expect(error?.isOtherAppInFront == true)
        #expect(error?.hint == Self.deny)
        #expect(error?.message.contains("never Continue or a saved login") == true)
    }

    @Test("a coordinate tap and Back under the sheet name alert deny, and nothing is sent", arguments: [
        InputEvent.tapAt(x: 10, y: 10), .shortButtonPress(.back),
    ])
    func inputNamesDeny(event: InputEvent) async throws {
        let (backend, server) = try await Self.backend(focus: AndroidSystemWindowTests.focus(title: Self.sheetTitle))
        let session = try await backend.openInputSession(for: Self.phone)
        let error = await #expect(throws: AndroidError.self) { try await session.perform(event) }
        #expect(error?.hint == Self.deny)
        #expect(!Self.inputSent(server))
    }

    @Test("any other window android owns, a look-alike, or the sheet over another app keeps the plain refusal", arguments: [
        (AndroidSystemWindowTests.focus(title: sheetTitle), Optional(AndroidBackendTreeTests.dump(rotation: 0))),
        (AndroidSystemWindowTests.focus(title: sheetTitle), Optional(sheetDump(package: "com.example.lookalike"))),
        (AndroidSystemWindowTests.focus(title: sheetTitle, focusedApp: "com.example.other"), Optional(sheetDump())),
        (AndroidSystemWindowTests.focus(title: sheetTitle), nil),
    ] as [(String, String?)])
    func otherWindowsUnchanged(focus: String, dump: String?) async throws {
        let (backend, server) = try await Self.backend(focus: focus, dump: dump)
        let session = try await backend.openInputSession(for: Self.phone)
        let error = await #expect(throws: AndroidError.self) { try await session.perform(.tapAt(x: 10, y: 10)) }
        #expect(error?.isOtherAppInFront == true)
        #expect(error?.hint?.contains("alert deny") != true)
        #expect(!Self.inputSent(server))
    }

    @Test("a phone in personal use keeps the plain refusal: alert never answers there")
    func personalPhoneUnchanged() async throws {
        let (backend, server) = try await Self.backend(focus: AndroidSystemWindowTests.focus(title: Self.sheetTitle), scope: AndroidAppScope(permitted: [Self.app], managedCeiling: nil))
        let error = await #expect(throws: AndroidError.self) {
            _ = try await backend.requireReadableWindows(try AndroidPhoneScopeTests.tree(Self.sheetWindow), on: Self.phone.rawValue)
        }
        #expect(error?.isOtherAppInFront == true)
        #expect(error?.hint?.contains("alert deny") != true)
        #expect(server.services.filter { $0.hasSuffix(AndroidWindowFocus.readScript) }.isEmpty)
    }
}
