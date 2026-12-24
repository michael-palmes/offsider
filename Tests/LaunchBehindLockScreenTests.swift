import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

@Suite("Launch behind a lock screen")
@MainActor
struct LaunchBehindLockScreenTests {
    static let phone = WakeCommandTests.phone
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    nonisolated static let wake = "offsider wake --device ZY22FAKE01"

    struct Case: Sendable {
        let reading: AwakeReading
        var saved = false
        let says: String
        let hint: String?
        let asks: Bool
    }

    nonisolated static func reading(_ lockScreen: LockScreen, _ credential: String, screen: ScreenPower = .on) -> AwakeReading {
        AwakeReading(screen: screen, lockScreen: lockScreen, credential: credential, maker: "motorola")
    }

    static func check(_ backend: FakeDeviceBackend, ready: Bool?, device: DeviceID = phone, store: MemoryUnlockCodeStore = MemoryUnlockCodeStore(), ledger: UnlockAttemptLedger) async -> (error: CLIError?, notes: [String], waits: Int) {
        var notes: [String] = []
        var waits = 0
        do {
            try await ScreenStateHint.requireUsable(
                after: "Launched com.example.app", app: "com.example.app", ready: ready, on: DeviceRouter.Route(backend: backend, device: device), records: UnlockRecords(store: store, ledger: ledger),
                note: { notes.append($0) }, sleep: { _ in waits += 1 }
            )
            return (nil, notes, waits)
        } catch {
            return (error as? CLIError, notes, waits)
        }
    }

    @Test("a start the screen was usable for passes with no second read")
    func usableReadsNothingMore() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend(Self.reading(.secure, "pin"))
            #expect(await Self.check(backend, ready: true, ledger: ledger).error == nil)
            #expect(backend.stateCalls.isEmpty)
        }
    }

    @Test("a screen that cleared passes on the second read, with no look at the app in front: a permission prompt or a sign-in page there is not the lock's doing")
    func clearedPasses() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend()
            backend.foregrounds = [Self.front(Self.permissionPrompt)]
            #expect(await Self.check(backend, ready: false, ledger: ledger).error == nil)
            #expect(backend.stateCalls == ["awake read"] && backend.foregroundReads == 0)
        }
    }

    // MARK: An app over the lock screen

    nonisolated static let clock = "com.example.clock/com.example.clock.AlarmActivity"
    nonisolated static let permissionPrompt = "com.google.android.permissioncontroller/com.android.permissioncontroller.permission.ui.GrantPermissionsActivity"

    nonisolated static func front(_ activity: String?) -> ForegroundActivities { ForegroundActivities(top: activity, home: "com.example.home/com.example.home.Main") }

    nonisolated static func covered(_ lock: LockScreen, _ credential: String) -> AwakeReading {
        AwakeReading(screen: .on, lockScreen: .hidden, credential: credential, maker: "motorola", coveredLock: lock)
    }

    @Test("an alarm still in front over the lock screen is device_locked, naming the alarm's app: an agent looks at it on an emulator, a person closes it on a phone", arguments: [
        (covered(.swipe, "none"), "over the lock screen of"), (covered(.secure, "pin"), "over the PIN lock screen of"),
    ])
    func alarmOverLock(_ reading: AwakeReading, says: String) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            for (device, hint, asks) in [
                (Self.phone, reading.credential == "pin" ? "offsider unlock-code set --device ZY22FAKE01" : Self.wake, true),
                (Self.emulator, reading.credential == "pin" ? "offsider unlock-code set --device Fake" : "offsider describe-ui --device emulator-5554", reading.credential == "pin"),
            ] {
                let backend = WakeCommandTests.backend(reading)
                backend.foregrounds = [Self.front(Self.clock)]
                let error = try #require(await Self.check(backend, ready: false, device: device, ledger: ledger).error)
                #expect(error.reason == .deviceLocked && error.exitCode.rawValue == 7)
                #expect(error.userFacingDescription.hasPrefix("Launched com.example.app, but com.example.clock is in front of it, \(says) "))
                #expect(error.userFacingDescription.contains("Close com.example.clock first. "))
                #expect(error.hint == hint)
                #expect(error.ask == (asks ? "Can you close the app over the lock screen on \(PersonAsk.devicePlaceholder) and unlock it?" : nil))
                #expect(backend.foregroundReads == 1)
            }
        }
    }

    @Test("over a lock screen, the started app itself, a permission prompt and an app nobody could name all pass", arguments: [
        "com.example.app/com.example.app.CallActivity", permissionPrompt, nil,
    ])
    func startedAppOverLock(_ activity: String?) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend(Self.covered(.secure, "pin"))
            backend.foregrounds = [Self.front(activity)]
            #expect(await Self.check(backend, ready: false, ledger: ledger).error == nil)
            backend.foregroundError = CLIError(errorDescription: "no resumed activity line")
            #expect(await Self.check(backend, ready: false, ledger: ledger).error == nil)
        }
    }

    @Test("the started app in front of a lock screen Android still calls covered, as just after an alarm gives way, is device_locked once the lock is back, and passes when the lock goes", arguments: [1, 3])
    func lockBackAfterAlarm(_ stale: Int) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            for (settled, says) in [(Self.reading(.swipe, "none"), "is showing its lock screen"), (Self.reading(.secure, "pin"), "is showing its PIN lock screen"), (Self.reading(.hidden, "pin"), nil)] as [(AwakeReading, String?)] {
                let backend = WakeCommandTests.backend()
                backend.nextAwakes = Array(repeating: Self.covered(says == nil ? .secure : settled.lockScreen, settled.credential ?? "none"), count: stale) + [settled]
                backend.foregrounds = [Self.front("com.example.app/com.example.app.MainActivity")]
                let (error, _, waits) = await Self.check(backend, ready: false, ledger: ledger)
                #expect(error?.reason == (says == nil ? nil : .deviceLocked))
                if let says { #expect(error?.userFacingDescription.contains(says) == true) }
                #expect(waits == stale)
            }
        }
    }

    @Test("an alarm in front fails with no wait, and an app that stays over the lock screen is watched for 1.5 s, then passes")
    func coveredWaits() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            for (activity, waits) in [(Self.clock, 0), ("com.example.app/com.example.app.CallActivity", 6)] {
                let backend = WakeCommandTests.backend(Self.covered(.secure, "pin"))
                backend.foregrounds = [Self.front(activity)]
                let result = await Self.check(backend, ready: false, ledger: ledger)
                #expect(result.waits == waits)
                #expect((result.error == nil) == (waits > 0))
            }
            #expect(ScreenStateHint.coveredPoll * ScreenStateHint.coveredPolls == .milliseconds(1500))
        }
    }

    @Test("rn open fails behind an alarm over the lock screen, and passes when its own app is the one shown there")
    func rnOpenBehindAlarm() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            for (activity, reason) in [(Self.clock, FailureReason.deviceLocked), ("com.example.app/com.example.app.MainActivity", nil)] as [(String, FailureReason?)] {
                let backend = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
                backend.awake = Self.covered(.swipe, "none")
                backend.foregrounds = [Self.front(activity)]
                #expect(await Self.rnOpen(backend, ledger: ledger)?.reason == reason)
                #expect(backend.openedURLs.count == 1)
            }
        }
    }

    @Test("a lock screen, a screen saver or a dark screen is device_locked with the step that clears it, and an ask only when a person must", arguments: [
        Case(reading: reading(.secure, "pin"), says: "is showing its PIN lock screen", hint: "offsider unlock-code set --device ZY22FAKE01", asks: true),
        Case(reading: reading(.secure, "password"), saved: true, says: "is showing its password lock screen", hint: "offsider wake --unlock --device ZY22FAKE01", asks: false),
        Case(reading: reading(.secure, "pattern"), saved: true, says: "is showing its pattern lock screen", hint: nil, asks: true),
        Case(reading: reading(.swipe, "none"), says: "is showing its lock screen", hint: wake, asks: false),
        Case(reading: reading(.hidden, "none", screen: .dreaming), says: "is showing a screen saver", hint: wake, asks: false),
        Case(reading: reading(.secure, "pin", screen: .off), says: "but the screen of Motorola Fake (ZY22FAKE01) is off", hint: wake, asks: false),
    ])
    func lockedFails(_ example: Case) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let store = example.saved ? try WakeCommandTests.store("2580") : MemoryUnlockCodeStore()
            let backend = WakeCommandTests.backend(example.reading)
            let error = try #require(await Self.check(backend, ready: false, store: store, ledger: ledger).error)
            #expect(error.reason == .deviceLocked)
            #expect(error.exitCode.rawValue == 7)
            #expect(error.userFacingDescription.hasPrefix("Launched com.example.app, but "))
            #expect(error.userFacingDescription.contains(example.says))
            #expect(error.hint == example.hint)
            #expect(error.ask == (example.asks ? "Can you unlock \(PersonAsk.devicePlaceholder)?" : nil))
            #expect(store.reads == 0)
            #expect(backend.enteredCodes.isEmpty)
        }
    }

    @Test("a saved code the lock screen turned down is a person's to save again, never typed again")
    func rejectedCodeAsks() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            try ledger.record(UnlockAttemptRecord(outcome: .rejected, at: nil, credential: "pin"), for: Self.phone.rawValue)
            let error = await Self.check(WakeCommandTests.backend(Self.reading(.secure, "pin")), ready: false, store: try WakeCommandTests.store("2580"), ledger: ledger).error
            #expect(error?.reason == .deviceLocked)
            #expect(error?.hint == "offsider unlock-code set --device ZY22FAKE01")
            #expect(error?.ask != nil)
        }
    }

    @Test("a screen no read could see is a note when the start read nothing either, and device_locked when the start saw it locked")
    func unreadable() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend()
            backend.awakeError = CLIError(errorDescription: "no wakefulness line")
            let unknown = await Self.check(backend, ready: nil, ledger: ledger)
            #expect(unknown.error == nil)
            #expect(unknown.notes.count == 1 && unknown.notes[0].contains("offsider doctor --device ZY22FAKE01"))
            let locked = await Self.check(backend, ready: false, ledger: ledger)
            #expect(locked.error?.reason == .deviceLocked && locked.error?.hint == Self.wake && locked.error?.ask == nil)
        }
    }

    @Test("a start am gave up on is device_locked while the lock screen stays, and the timeout it was once the screen has cleared, never a success")
    func unfinishedStart() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let timeout = AppLifecycleError(.failed, "may still be starting")
            let launch = AppLaunch(app: "com.example.app", start: .cold, restarted: false, screenReady: false, unfinished: timeout)
            func check(_ backend: FakeDeviceBackend) async throws {
                try await ScreenStateHint.requireUsable(
                    after: "Launched com.example.app", launch: launch, on: DeviceRouter.Route(backend: backend, device: Self.phone),
                    records: UnlockRecords(store: MemoryUnlockCodeStore(), ledger: ledger)
                )
            }
            await #expect(throws: timeout) { try await check(WakeCommandTests.backend()) }
            let locked = await #expect(throws: CLIError.self) { try await check(WakeCommandTests.backend(Self.reading(.secure, "pin"))) }
            #expect(locked?.reason == .deviceLocked)
        }
    }

    // MARK: Before the first unlock

    static func start(_ error: any Error, _ backend: FakeDeviceBackend, device: DeviceID = phone, store: MemoryUnlockCodeStore = MemoryUnlockCodeStore(), ledger: UnlockAttemptLedger) async -> (any Error)? {
        do {
            try await ScreenStateHint.starting("launch com.example.app", on: DeviceRouter.Route(backend: backend, device: device), records: UnlockRecords(store: store, ledger: ledger)) { throw error }
            return nil
        } catch {
            return error
        }
    }

    nonisolated static func waiting(_ userUnlocked: Bool?, _ credential: String = "pin", lockScreen: LockScreen = .secure, screen: ScreenPower = .on) -> AwakeReading {
        AwakeReading(screen: screen, lockScreen: lockScreen, credential: credential, maker: "motorola", userUnlocked: userUnlocked)
    }

    @Test("on a phone not unlocked since it started up, a missing launcher or link screen is device_locked, naming the unlock even when the panel is dark or an alarm covers the lock screen", arguments: [
        waiting(false), waiting(false, screen: .off), waiting(false, lockScreen: .hidden),
    ])
    func firstUnlockIsNamed(_ reading: AwakeReading) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            for kind in [AppLifecycleError.Kind.noLauncher, .linkNotHandled] {
                let error = try #require(await Self.start(AppLifecycleError(kind, "nothing"), WakeCommandTests.backend(reading), ledger: ledger) as? CLIError)
                #expect(error.reason == .deviceLocked && error.exitCode.rawValue == 7)
                #expect(error.userFacingDescription.hasPrefix("Could not launch com.example.app: Motorola Fake (ZY22FAKE01) has not been unlocked since it started up"))
                #expect(error.hint == "offsider unlock-code set --device ZY22FAKE01")
                #expect(error.ask == "Can you unlock \(PersonAsk.devicePlaceholder)?")
            }
            let store = try WakeCommandTests.store("2580")
            let saved = await Self.start(AppLifecycleError(.noLauncher, "nothing"), WakeCommandTests.backend(reading), store: store, ledger: ledger) as? CLIError
            #expect(saved?.hint == "offsider wake --unlock --device ZY22FAKE01" && saved?.ask == nil)
            #expect(store.reads == 0)
        }
    }

    @Test("a phone Android does not say was unlocked blames the lock only while a secure lock screen shows")
    func firstUnlockUnknown() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let missing = AppLifecycleError(.noLauncher, "nothing")
            let locked = await Self.start(missing, WakeCommandTests.backend(Self.waiting(nil)), ledger: ledger) as? CLIError
            #expect(locked?.reason == .deviceLocked)
            #expect(locked?.userFacingDescription.contains("is showing its PIN lock screen") == true)
            #expect(await Self.start(missing, WakeCommandTests.backend(Self.waiting(nil, lockScreen: .hidden)), ledger: ledger) as? AppLifecycleError == missing)
        }
    }

    @Test("the start's own error stays when the lock is not the cause: unlocked since, no credential, unreadable, another failure, or iOS")
    func startErrorStays() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let missing = AppLifecycleError(.noLauncher, "nothing")
            let unreadable = WakeCommandTests.backend(Self.waiting(false))
            unreadable.awakeError = CLIError(errorDescription: "no wakefulness line")
            for backend in [WakeCommandTests.backend(Self.waiting(true)), WakeCommandTests.backend(Self.waiting(false, "none")), unreadable] {
                #expect(await Self.start(missing, backend, ledger: ledger) as? AppLifecycleError == missing)
            }
            let other = WakeCommandTests.backend(Self.waiting(false))
            let failed = AppLifecycleError(.failed, "refused")
            #expect(await Self.start(failed, other, ledger: ledger) as? AppLifecycleError == failed)
            #expect(await Self.start(missing, other, device: AppCommandTests.simulator, ledger: ledger) as? AppLifecycleError == missing)
            #expect(other.stateCalls.isEmpty)
        }
    }

    @Test("rn open names the first unlock too, whether the app's scheme or its link found nothing")
    func rnOpenFirstUnlock() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let noScheme = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
            noScheme.expoSchemes = []
            let noScreen = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
            noScreen.openURLError = ExpoDevClientError(.writeFailed, "unable to resolve Intent")
            for backend in [noScheme, noScreen] {
                backend.awake = Self.waiting(false)
                let error = await Self.rnOpen(backend, ledger: ledger)
                #expect(error?.reason == .deviceLocked)
                #expect(error?.userFacingDescription.hasPrefix("Could not open com.example.app: ") == true)
                #expect(backend.treeReads == 0)
                backend.awake = Self.waiting(true, lockScreen: .hidden)
                #expect(await Self.rnOpen(backend, ledger: ledger)?.reason == .expoDevClientFailed)
            }
        }
    }

    @Test("an iOS start reads nothing")
    func iosSkipped() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = FakeDeviceBackend(trees: [])
            #expect(await Self.check(backend, ready: nil, device: AppCommandTests.simulator, ledger: ledger).error == nil)
            #expect(backend.stateCalls.isEmpty)
        }
    }

    // MARK: rn open

    static func rnOpen(_ backend: FakeDeviceBackend, ledger: UnlockAttemptLedger) async -> CLIError? {
        await UnlockRecords.$current.withValue(UnlockRecords(store: MemoryUnlockCodeStore(), ledger: ledger)) {
            do {
                let command = try RNOpen.parse(["--port", "8742", "--bundle-id", "com.example.app", "--device", emulator.rawValue])
                _ = try await command.open(on: DeviceRouter.Route(backend: backend, device: emulator), metro: RNOpenCommandTests.running, clock: ScriptedClock().poll)
                return nil
            } catch {
                return error as? CLIError
            }
        }
    }

    @Test("rn open sends its link once behind a lock screen, then exits 7 rather than waiting for an app nobody can see")
    func rnOpenLocked() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
            backend.awake = Self.reading(.secure, "pin")
            let error = try #require(await Self.rnOpen(backend, ledger: ledger))
            #expect(error.reason == .deviceLocked)
            #expect(error.userFacingDescription.hasPrefix("Sent com.example.app its dev client link, but "))
            #expect(backend.openedURLs.count == 1 && backend.treeReads == 0)
        }
    }

    @Test("rn open without --wait-id fails when the lock screen came up while it waited, since that is as still as a loaded app")
    func rnOpenLocksWhileWaiting() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
            backend.onTreeRead = { [unowned backend] in backend.awake = Self.reading(.swipe, "none") }
            #expect(await Self.rnOpen(backend, ledger: ledger)?.reason == .deviceLocked)
            let unlocked = FakeDeviceBackend(platform: .android, trees: [RNOpenCommandTests.app])
            #expect(await Self.rnOpen(unlocked, ledger: ledger) == nil)
        }
    }

    // MARK: Every command

    static func files(calling calls: [String]) throws -> Set<String> {
        let lines = try #require(SourceLines.all)
        return Set(lines.filter { line in !line.isComment && line.file.hasPrefix("Offsider/") && calls.contains { line.text.contains($0) } }.map(\.file))
    }

    @Test("every command that starts an app or sends it a link checks for a lock screen in front of it")
    func everyStartChecks() throws {
        let starters = try Self.files(calling: [".launchApp(", ".openLink(", ".openURL("])
        #expect(starters == ["Offsider/Commands/AppLaunch.swift", "Offsider/Commands/AppOpen.swift", "Offsider/Commands/RNOpen.swift"])
        #expect(try starters.subtracting(Self.files(calling: ["ScreenStateHint.requireUsable("])).isEmpty)
        #expect(try starters.subtracting(Self.files(calling: ["ScreenStateHint.starting("])).isEmpty)
    }

    @Test("every command that turns an Android screen off asks first whether anyone could unlock it again")
    func everySleepChecks() throws {
        let sleepers = try Self.files(calling: [".sleepScreen(on:"])
        #expect(sleepers == ["Offsider/Commands/Sleep.swift"])
        #expect(try sleepers.subtracting(Self.files(calling: ["UnattendedLock.check("])).isEmpty)
    }
}
