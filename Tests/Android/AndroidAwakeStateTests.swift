import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

/// Replies in order, holding the last.
final class ScriptedOutputs: @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [String]

    init(_ outputs: [String]) {
        self.outputs = outputs
    }

    func next() -> String {
        lock.withLock { outputs.count > 1 ? outputs.removeFirst() : outputs[0] }
    }
}

@Suite("Android awake state")
@MainActor
struct AndroidAwakeStateTests {
    static let device = AndroidBackendTests.device
    nonisolated static let shellPrefix = "shell,v2,raw:"

    /// A moto g on Android 16, awake and unlocked, as the read script prints it.
    nonisolated static let motoAwake = """
      mWakefulness=Awake
      mIsPowered=true
      mPlugType=1
      mScreenOffTimeoutSetting=1800000
      mMaximumScreenOffTimeoutFromDeviceAdmin=9223372036854775807 (enforced=false)
      mStayOnWhilePluggedInSetting=0
      mIsPowered=true
          showing=false
          occluded=false
          secure=true
        CredentialType: PIN

    """

    nonisolated static func state(_ wakefulness: String = "Awake", showing: Bool = false, secure: Bool = true, stayOn: Int = 0) -> String {
        motoAwake
            .replacingOccurrences(of: "mWakefulness=Awake", with: "mWakefulness=\(wakefulness)")
            .replacingOccurrences(of: "showing=false", with: "showing=\(showing)")
            .replacingOccurrences(of: "secure=true", with: "secure=\(secure)")
            .replacingOccurrences(of: "mStayOnWhilePluggedInSetting=0", with: "mStayOnWhilePluggedInSetting=\(stayOn)")
    }

    /// The lock screen with System UI's PIN field focused, or `package`'s own focused password field.
    nonisolated static func dump(package: String = "com.android.systemui", focused: Bool = true) -> String {
        """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="\(package):id/keyguard_security_container" class="android.widget.FrameLayout" package="\(package)" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2424]" hint=""><node index="0" text="" resource-id="\(package):id/pinEntry" class="android.widget.EditText" package="\(package)" content-desc="PIN area" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="\(focused)" scrollable="false" long-clickable="false" password="true" selected="false" bounds="[184,679][895,815]" hint="" /></node></hierarchy>
        """
    }

    static func server(states: ScriptedOutputs, dump: String = dump(), reply: @escaping @Sendable (String) -> FakeAdbServer.Reply? = { _ in nil }) -> FakeAdbServer {
        FakeAdbServer(handler: FakeAdbServer.devices(
            ["emulator-5556"],
            host: { $0 == "host:version" ? FakeAdbServer.okay(payload: "0029") : .hang },
            device: { _, service in
                let command = service.hasPrefix(shellPrefix) ? String(service.dropFirst(shellPrefix.count)) : service
                if let reply = reply(command) { return reply }
                if command == AndroidAwakeState.readScript { return FakeAdbServer.shell(stdout: states.next()) }
                if command.hasSuffix(AndroidDisplayGeometry.probeScript) { return FakeAdbServer.shell(stdout: AndroidBackendTests.geometryOutput) }
                if command.contains("uiautomator dump") { return FakeAdbServer.shell(stdout: dump) }
                return FakeAdbServer.shell()
            }
        ))
    }

    static func backend(_ server: FakeAdbServer) throws -> AndroidBackend {
        let host = AndroidTestHost.make(home: try AndroidTestHost.homeWithSDK(), environment: ["OFFSIDER_ANDROID_TREE": "uiautomator"], adb: server)
        return AndroidBackend(host: host) { _, _ in }
    }

    static func shellCommands(_ server: FakeAdbServer) -> [String] {
        server.services.filter { $0.hasPrefix(shellPrefix) }.map { String($0.dropFirst(shellPrefix.count)) }
    }

    // MARK: Parsing

    @Test("an awake moto reads on and unlocked, charging over AC, with a PIN set and the first repeated key winning")
    func parseAwake() throws {
        let reading = try #require(AndroidAwakeState.parse(Self.motoAwake))
        #expect(reading == AwakeReading(screen: .on, lockScreen: .hidden, credential: "pin", stayAwake: [], charging: [.ac], screenTimeoutMilliseconds: 1_800_000, keyguardSecure: true))
    }

    @Test("the maker the read script echoes first names the phone, and an empty one is nil")
    func parseMaker() {
        #expect(AndroidAwakeState.parse("maker=motorola\n" + Self.motoAwake)?.maker == "motorola")
        #expect(AndroidAwakeState.parse("maker=\n" + Self.motoAwake)?.maker == nil)
        #expect(AndroidAwakeState.readScript.hasPrefix("echo maker=$(getprop ro.product.manufacturer); "))
    }

    @Test("asleep with the keyguard showing reads off behind a secure lock screen")
    func parseAsleep() throws {
        let reading = try #require(AndroidAwakeState.parse(Self.state("Asleep", showing: true)))
        #expect(reading.screen == .off)
        #expect(reading.lockScreen == .secure)
        #expect(!reading.isUsable)
    }

    @Test("an app shown over the lock screen counts as hidden and names the lock screen beneath it, and a lock screen with no credential is a swipe")
    func parseOccludedAndSwipe() throws {
        func occluded(_ state: String) -> AwakeReading? { AndroidAwakeState.parse(state.replacingOccurrences(of: "occluded=false", with: "occluded=true")) }
        let alarm = try #require(occluded(Self.state(showing: true)))
        #expect(alarm.lockScreen == .hidden && alarm.isUsable && alarm.coveredLock == .secure)
        #expect(occluded(Self.state(showing: true, secure: false))?.coveredLock == .swipe)
        #expect(occluded(Self.state(showing: false))?.coveredLock == .hidden)
        let swipe = try #require(AndroidAwakeState.parse(Self.state(showing: true, secure: false)))
        #expect(swipe.lockScreen == .swipe && swipe.coveredLock == .hidden)
    }

    @Test("Android 11 names a password credential in mixed case, and a device policy cap is read")
    func parsePixel() throws {
        let pixel = Self.motoAwake
            .replacingOccurrences(of: "CredentialType: PIN", with: "CredentialType: Password")
            .replacingOccurrences(of: "(enforced=false)", with: "(enforced=true)")
        let reading = try #require(AndroidAwakeState.parse(pixel))
        #expect(reading.credential == "password")
        #expect(reading.timeoutCappedByPolicy)
    }

    @Test("Android 9 prints no credential type: a keyguard that is not secure reads as no credential")
    func android9NoCredential() throws {
        let reading = try #require(AndroidAwakeState.parse(Android9Fixtures.awakeRead))
        #expect(reading.credential == "none")
        #expect(!reading.hasCredential)
        #expect(reading.isUsable)
    }

    @Test("a secure keyguard without a credential type has a credential of unknown type")
    func secureUnknownType() throws {
        let secure = Android9Fixtures.awakeRead.replacingOccurrences(of: "secure=false", with: "secure=true")
        let reading = try #require(AndroidAwakeState.parse(secure))
        #expect(reading.credential == nil)
        #expect(reading.hasCredential)
        #expect(reading.credentialName == "PIN, pattern or password")
    }

    @Test("a named credential type wins over the keyguard's secure line")
    func namedTypeWins() throws {
        let named = try #require(AndroidAwakeState.parse(Self.motoAwake.replacingOccurrences(of: "secure=true", with: "secure=false")))
        #expect(named.credential == "pin")
        #expect(named.hasCredential)
    }

    @Test("Android 17 prints no keyguard secure line: the lock settings credential makes a PIN lock screen secure")
    func android17PINLockScreen() throws {
        let reading = try #require(AndroidAwakeState.parse(Android17Fixtures.awakeLocked))
        #expect(reading.lockScreen == .secure)
        #expect(reading.credential == "pin")
        #expect(reading.keyguardSecure == nil)
        #expect(reading.screenSummary == "on, PIN lock screen showing")
        #expect(AndroidAwakeState.parse(Android17Fixtures.awake(credential: "Password"))?.lockScreen == .secure)
    }

    @Test("Android 17 with no credential is a swipe, unlocked is hidden, and unreadable lock settings never read as secure")
    func android17OtherLockScreens() throws {
        #expect(AndroidAwakeState.parse(Android17Fixtures.awake(credential: "NONE"))?.lockScreen == .swipe)
        #expect(AndroidAwakeState.parse(Android17Fixtures.awakeUnlocked)?.isUsable == true)
        let unread = try #require(AndroidAwakeState.parse(Android17Fixtures.awakeLocked.replacingOccurrences(of: "  CredentialType: PIN\n", with: "")))
        #expect(unread.lockScreen == .swipe)
        #expect(unread.credential == nil)
        #expect(unread.keyguardSecure == nil)
    }

    @Test("on Android 17 a SIM PIN pad reads as a secure lock screen even with no device credential, which Android 16 said with secure=")
    func simLockScreen() throws {
        #expect(AndroidAwakeState.parse(Android17Fixtures.awake(credential: "NONE", simSecure: true))?.lockScreen == .secure)
        #expect(AndroidAwakeState.readScript.contains("|secure|simSecure)="))
    }

    @Test("states map from mWakefulness, and output without it or the keyguard is unreadable")
    func parseStates() {
        #expect(["Awake", "Asleep", "Dozing", "Dreaming"].compactMap { AndroidAwakeState.parse(Self.state($0))?.screen } == [.on, .off, .dozing, .dreaming])
        #expect(AndroidAwakeState.parse("  mWakefulness=Awake\n") == nil)
        #expect(AndroidAwakeState.parse("      showing=false\n") == nil)
        #expect(AndroidAwakeState.parse(Self.state("Hibernating")) == nil)
    }

    @Test("a set reads the reading before and the value written back after the marker")
    func parseSet() throws {
        let (before, after) = try #require(AndroidAwakeState.parseSet(Self.motoAwake + AndroidAwakeState.afterMarker + "\n15\n"))
        #expect(before.stayAwake.isEmpty)
        #expect(after == [.ac, .usb, .wireless, .dock])
        #expect(AndroidAwakeState.parseSet(Self.motoAwake) == nil)
    }

    // MARK: Scripts

    @Test("wake sends the wake key only for a dark screen and dismisses only a showing lock screen")
    func wakeScripts() {
        #expect(AndroidAwakeState.wakeScript(screenOn: true, lockScreen: .hidden) == nil)
        #expect(AndroidAwakeState.wakeScript(screenOn: false, lockScreen: .hidden)?.sent == ["KEYCODE_WAKEUP"])
        #expect(AndroidAwakeState.wakeScript(screenOn: false, lockScreen: .secure)?.script == "input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard")
        #expect(AndroidAwakeState.wakeScript(screenOn: true, lockScreen: .swipe)?.sent == ["dismiss-keyguard"])
    }

    @Test("only a focused password field inside System UI counts as the lock screen's code field")
    func codeField() throws {
        func roots(_ xml: String) throws -> [UINode] {
            AndroidTreeMapping.roots(from: try UIAutomatorDump.parse(xml), scale: 2.625)
        }
        #expect(AndroidAwakeState.lockScreenCodeField(in: try roots(Self.dump()))?.id == "com.android.systemui:id/pinEntry")
        #expect(AndroidAwakeState.lockScreenCodeField(in: try roots(Self.dump(focused: false))) == nil)
        #expect(AndroidAwakeState.lockScreenCodeField(in: try roots(Self.dump(package: "com.example.app"))) == nil)
    }

    // MARK: Backend

    @Test("stay awake is one round trip that reports the earlier and new settings")
    func setStayAwake() async throws {
        let server = Self.server(states: ScriptedOutputs([Self.motoAwake])) { command in
            command == AndroidAwakeState.setScript(true) ? FakeAdbServer.shell(stdout: Self.motoAwake + AndroidAwakeState.afterMarker + "\n15\n") : nil
        }
        let (previous, current) = try await Self.backend(server).setStayAwake(true, on: Self.device)

        #expect(Self.shellCommands(server) == [AndroidAwakeState.setScript(true)])
        #expect(AndroidAwakeState.setScript(true).contains("settings put global stay_on_while_plugged_in 15"))
        #expect(previous.stayAwake.isEmpty)
        #expect(current.stayAwake == [.ac, .usb, .wireless, .dock])
    }

    @Test("wake sends nothing to a screen that is on and unlocked")
    func wakeUsable() async throws {
        let server = Self.server(states: ScriptedOutputs([Self.motoAwake]))
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.sent.isEmpty)
        #expect(Self.shellCommands(server) == [AndroidAwakeState.readScript, AndroidWindowFocus.readScript])
    }

    @Test("wake turns a sleeping screen on behind a swipe lock and waits until it is usable")
    func wakeSwipe() async throws {
        let states = ScriptedOutputs([Self.state("Asleep", showing: true, secure: false), Self.state(showing: true, secure: false), Self.state(secure: false)])
        let server = Self.server(states: states)
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.sent == ["KEYCODE_WAKEUP", "dismiss-keyguard"])
        #expect(outcome.current.isUsable)
        #expect(Self.shellCommands(server).filter { $0 != AndroidAwakeState.readScript && $0 != AndroidWindowFocus.readScript } == ["input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard"])
    }

    @Test("a screen that takes over 3 s to turn on is waited for, and gets the wake key once more")
    func wakeSlowScreen() async throws {
        let asleep = Self.state("Asleep", showing: true)
        let states = ScriptedOutputs(Array(repeating: asleep, count: 1 + AndroidBackend.wakeResendPoll + 2) + [Self.state(showing: true)])
        let server = Self.server(states: states)
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.current.screen == .on)
        #expect(outcome.current.lockScreen == .secure)
        #expect(outcome.sent == ["KEYCODE_WAKEUP", "dismiss-keyguard", "KEYCODE_WAKEUP"])
    }

    @Test("a screen that never turns on gets the wake key twice, no more, and reads off")
    func wakeDeadScreen() async throws {
        let server = Self.server(states: ScriptedOutputs([Self.state("Asleep", showing: true)]))
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.current.screen == .off)
        #expect(Self.shellCommands(server).filter { $0.contains("KEYCODE_WAKEUP") }.count == 2)
        #expect(Self.shellCommands(server).filter { $0 == AndroidAwakeState.readScript }.count == 1 + AndroidBackend.wakePolls)
    }

    @Test("wake stops waiting for a secure lock screen soon after the screen is on")
    func wakeSecure() async throws {
        let server = Self.server(states: ScriptedOutputs([Self.state("Asleep", showing: true), Self.state(showing: true)]))
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.current.lockScreen == .secure)
        #expect(Self.shellCommands(server).filter { $0 == AndroidAwakeState.readScript }.count == 1 + AndroidBackend.securePolls)
    }

    nonisolated static let covered = state(showing: true).replacingOccurrences(of: "occluded=false", with: "occluded=true")

    static func reads(_ server: FakeAdbServer) -> Int {
        shellCommands(server).filter { $0 == AndroidAwakeState.readScript }.count
    }

    @Test("a PIN lock screen that comes up a moment after the screen turns on, as after a screen saver or a quick sleep, is found and never called unlocked", arguments: ["Dreaming", "Asleep"], [1, 5])
    func wakeLockComesBack(from wakefulness: String, unlockedReads: Int) async throws {
        let states = [Self.state(wakefulness)] + Array(repeating: Self.motoAwake, count: unlockedReads) + [Self.state(showing: true)]
        let server = Self.server(states: ScriptedOutputs(states))
        let outcome = try await Self.backend(server).wake(on: Self.device)

        #expect(outcome.current.lockScreen == .secure)
        #expect(outcome.sent == ["KEYCODE_WAKEUP", "dismiss-keyguard"])
    }

    @Test("a phone with a PIN that woke unlocked is watched for 1.5 s and reported unlocked; one with no code is not watched")
    func wakeWatchesOnlyACode() async throws {
        let withCode = Self.server(states: ScriptedOutputs([Self.state("Asleep"), Self.motoAwake]))
        #expect(try await Self.backend(withCode).wake(on: Self.device).current.isUsable)
        #expect(Self.reads(withCode) == 2 + LockScreenWatch.polls)

        let none = Self.server(states: ScriptedOutputs([Self.state("Asleep", secure: false), Self.state(secure: false)].map { $0.replacingOccurrences(of: "CredentialType: PIN", with: "CredentialType: NONE") }))
        #expect(try await Self.backend(none).wake(on: Self.device).current.isUsable)
        #expect(Self.reads(none) == 2)
    }

    @Test("a lock screen Android calls covered just after an alarm closed is found once it is back, and one that has gone reads unlocked with nothing sent")
    func wakeAfterAlarm() async throws {
        let back = Self.server(states: ScriptedOutputs([Self.covered, Self.covered, Self.state(showing: true)]))
        let locked = try await Self.backend(back).wake(on: Self.device)
        #expect(locked.current.lockScreen == .secure)
        #expect(locked.sent == ["dismiss-keyguard"])

        let gone = Self.server(states: ScriptedOutputs([Self.covered, Self.motoAwake]))
        let unlocked = try await Self.backend(gone).wake(on: Self.device)
        #expect(unlocked.current.isUsable && unlocked.current.coveredLock == .hidden)
        #expect(unlocked.sent.isEmpty)
        #expect(Self.reads(gone) == 2)
    }

    /// The lock screen as the helper reports it: System UI's focused PIN field, or `package`'s own password field.
    nonisolated static func keyguardDump(package: String = "com.android.systemui", focused: Bool = true, enabled: Bool = true) -> String {
        let field = #"{"i":1,"class":"android.widget.EditText","package":"\#(package)","resourceId":"\#(package):id/pinEntry","bounds":[184,679,895,815],"clickable":true,"enabled":\#(enabled),"focusable":true,"focused":\#(focused),"editable":true,"password":true}"#
        return #"{"generation":1,"idle":true,\#(FakeHelperDevice.display),"windows":[{"id":2292,"type":"application","layer":0,"title":"Keyguard","displayId":0,"bounds":[0,0,1080,2424],"active":true,"focused":true,"root":{"i":0,"class":"android.widget.FrameLayout","package":"\#(package)","bounds":[0,0,1080,2424],"children":[\#(field)]}}],"truncated":false,"eventSeq":3}"#
    }

    /// emulator-5556 with the helper, answering the awake read with `states`.
    static func helperRig(states: ScriptedOutputs, dump: String = keyguardDump(), environment: [String: String] = [:]) throws -> HelperRig {
        let device = FakeHelperDevice()
        device.dump = dump
        let rig = try HelperRig(device, environment: environment)
        let fallback = device.other
        device.other = { service in
            if service == shellPrefix + AndroidAwakeState.readScript { return FakeAdbServer.shell(stdout: states.next()) }
            return fallback(service)
        }
        return rig
    }

    static func shellCommands(_ rig: HelperRig) -> [String] {
        rig.server.services.filter { $0.hasPrefix(shellPrefix) }.map { String($0.dropFirst(shellPrefix.count)) }
    }

    @Test("a code is typed once through the helper as key events, then Enter, and the device reads unlocked")
    func enterCode() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true), Self.motoAwake]))
        var marked = false
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) { marked = true }

        #expect(marked)
        #expect(attempt.typed)
        #expect(attempt.reading.isUsable)
        #expect(rig.device.injected == ["text 2580", "key press 66 meta 0"])
        #expect(!Self.shellCommands(rig).contains { $0.contains("input ") })
        #expect(!rig.server.services.contains { $0.contains("2580") })
    }

    @Test("on Android 17 wake stops at the PIN lock screen and the code is typed once, then the device reads unlocked")
    func android17EnterCode() async throws {
        let server = Self.server(states: ScriptedOutputs([Android17Fixtures.awakeLocked]))
        let outcome = try await Self.backend(server).wake(on: Self.device)
        #expect(outcome.current.lockScreen == .secure)

        let rig = try Self.helperRig(states: ScriptedOutputs([Android17Fixtures.awakeLocked, Android17Fixtures.awakeUnlocked]))
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}
        #expect(attempt.typed)
        #expect(attempt.reading.isUsable)
        #expect(rig.device.injected == ["text 2580", "key press 66 meta 0"])
    }

    @Test("a focused SIM PIN or PUK field gets nothing typed and nothing marked, and says the device is locked", arguments: ["simPinEntry", "pukEntry"])
    func simCodeFieldTypesNothing(field: String) async throws {
        let dump = Self.keyguardDump().replacingOccurrences(of: ":id/pinEntry", with: ":id/\(field)")
        let rig = try Self.helperRig(states: ScriptedOutputs([Android17Fixtures.awake(simSecure: true)]), dump: dump)
        var marked = false
        let error = await #expect(throws: AndroidError.self) {
            _ = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) { marked = true }
        }
        #expect(error?.reason == .deviceLocked)
        #expect(!marked)
        #expect(rig.device.injected.isEmpty)
    }

    @Test("a right code on a slow phone is not called wrong: the check waits for a lock screen that goes after 12 s")
    func slowUnlock() async throws {
        let pollsIn12Seconds = 12_000 / 200
        let stillUp = Array(repeating: Self.state(showing: true), count: pollsIn12Seconds)
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)] + stillUp + [Self.motoAwake]))
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}

        #expect(attempt.typed)
        #expect(attempt.reading.isUsable)
    }

    @Test("a lock screen that stays up ends the check at the window, typed once, for the command to call wrong")
    func lockScreenStaysUp() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)]))
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}

        #expect(attempt.typed)
        #expect(attempt.reading.lockScreen == .secure)
        #expect(rig.sleeps.total >= AndroidBackend.codeCheckWindow)
        #expect(rig.sleeps.total <= AndroidBackend.codeCheckWindow + .seconds(1))
        #expect(rig.device.injected == ["text 2580", "key press 66 meta 0"])
    }

    @Test("an alarm over the lock screen just after the code went in is waited out, so a right code is confirmed")
    func alarmAfterCode() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true), Self.covered, Self.covered, Self.motoAwake]))
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}

        #expect(attempt.typed)
        #expect(attempt.reading.isUsable && attempt.reading.coveredLock == .hidden)
    }

    @Test("a code field disabled during a lockout countdown gets nothing typed, so a right code never reads as wrong")
    func fieldDisabled() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)]), dump: Self.keyguardDump(enabled: false))
        let error = await #expect(throws: AndroidError.self) {
            _ = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {
                Issue.record("nothing should be about to be typed")
            }
        }

        #expect(error?.reason == .deviceLocked)
        #expect(rig.device.injected.isEmpty)
    }

    @Test("a lock screen that went dark between finding the field and typing gets nothing typed")
    func screenWentDark() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state("Asleep", showing: true)]))
        let attempt = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {
            Issue.record("nothing should be about to be typed")
        }

        #expect(!attempt.typed)
        #expect(attempt.reading.screen == .off)
        #expect(rig.device.injected.isEmpty)
    }

    @Test("with no lock screen code field Offsider types nothing and says the device is locked")
    func noCodeField() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)]), dump: Self.keyguardDump(package: "com.example.app"))
        let error = await #expect(throws: AndroidError.self) {
            _ = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}
        }

        #expect(error?.reason == .deviceLocked)
        #expect(rig.device.injected.isEmpty)
        #expect(Self.shellCommands(rig).filter { $0 == "wm dismiss-keyguard" }.count == 2)
    }

    @Test("when the marker cannot be written, nothing is typed")
    func beforeTypingThrows() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)]))
        await #expect(throws: CancellationError.self) {
            _ = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) { throw CancellationError() }
        }
        #expect(rig.device.injected.isEmpty)
    }

    @Test("without the helper (forced uiautomator, or OFFSIDER_ANDROID_INPUT=input) the code is refused as helper_unavailable with nothing typed", arguments: [
        ("OFFSIDER_ANDROID_TREE", "uiautomator", "OFFSIDER_ANDROID_TREE is uiautomator"),
        ("OFFSIDER_ANDROID_INPUT", "input", "OFFSIDER_ANDROID_INPUT is input"),
    ])
    func noHelper(variable: String, value: String, reason: String) async throws {
        let server = Self.server(states: ScriptedOutputs([Self.state(showing: true)]))
        let host = AndroidTestHost.make(home: try AndroidTestHost.homeWithSDK(), environment: [variable: value], adb: server)
        let backend = AndroidBackend(host: host) { _, _ in }
        let error = await #expect(throws: AndroidError.self) {
            _ = try await backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {
                Issue.record("nothing should be about to be typed")
            }
        }

        #expect(error?.reason == .helperUnavailable)
        #expect(error?.message.contains(reason) == true)
        #expect(error?.message.contains("Nothing was typed") == true)
        #expect(!Self.shellCommands(server).contains { $0.contains("input ") })
    }

    @Test("a helper failure while typing names the helper's code, never the unlock code")
    func codeFailureWithheld() async throws {
        let rig = try Self.helperRig(states: ScriptedOutputs([Self.state(showing: true)]))
        rig.device.answer = { _, op, _ in op == "inject" ? .error(code: "inject-failed", message: "the window refused the event") : nil }
        let error = await #expect(throws: AndroidError.self) {
            _ = try await rig.backend.enterUnlockCode(try #require(UnlockCode("2580")), on: Self.device) {}
        }

        #expect(error?.message.contains("2580") == false)
        #expect(error?.message.contains("inject-failed") == true)
    }
}

@Suite("Android first unlock and RAM")
struct AndroidUserStateTests {
    /// The E2E AVD (API 36, no credential) as `userStateScript` prints it.
    static let e2eUserState = """
    user_state=RUNNING_UNLOCKED
    ce_available=true
    memtotal_kb=MemTotal:        6149664 kB

    """

    static func reading(credential: String = "PIN", userState: String, ceAvailable: String = "") -> AwakeReading? {
        let output = AndroidAwakeStateTests.motoAwake.replacingOccurrences(of: "CredentialType: PIN", with: "CredentialType: \(credential)")
            + "user_state=\(userState)\nce_available=\(ceAvailable)\nmemtotal_kb=\n"
        return AndroidAwakeState.parse(output)
    }

    @Test("the user state decides first unlock, with ce_available as the fallback", arguments: [
        ("RUNNING_UNLOCKED", "", true), ("RUNNING_LOCKED", "true", false), ("RUNNING_UNLOCKING", "", false),
        ("", "true", true), ("", "false", false), ("", "", nil), ("Unknown user: 0", "", nil),
    ] as [(String, String, Bool?)])
    func userUnlocked(state: String, ceAvailable: String, expected: Bool?) {
        #expect(Self.reading(userState: state, ceAvailable: ceAvailable)?.userUnlocked == expected)
    }

    @Test("a PIN device not yet unlocked since boot awaits its first unlock; one with no credential never does")
    func awaitsFirstUnlock() throws {
        #expect(try #require(Self.reading(userState: "RUNNING_LOCKED")).awaitsFirstUnlock)
        let none = try #require(Self.reading(credential: "NONE", userState: "RUNNING_UNLOCKING"))
        #expect(none.credential == "none")
        #expect(!none.hasCredential)
        #expect(!none.awaitsFirstUnlock)
    }

    @Test("the E2E AVD's real output reads as unlocked with its RAM")
    func e2eFixture() throws {
        let reading = try #require(AndroidAwakeState.parse(AndroidAwakeStateTests.motoAwake + Self.e2eUserState))
        #expect(reading.userUnlocked == true)
        #expect(reading.memTotalKB == 6_149_664)
    }

    @Test("output without the user state lines still parses, with nothing known about first unlock or RAM")
    func backwardsCompatible() throws {
        let reading = try #require(AndroidAwakeState.parse(AndroidAwakeStateTests.motoAwake))
        #expect(reading.userUnlocked == nil)
        #expect(reading.memTotalKB == nil)
        #expect(reading.credential == "pin")
    }

    @Test("the user state script is appended only for boot and doctor, never to the read wake uses")
    func scriptStaysOutOfWake() {
        #expect(!AndroidAwakeState.readScript.contains("get-started-user-state"))
        #expect(AndroidAwakeState.userStateScript.contains("am get-started-user-state"))
    }
}
