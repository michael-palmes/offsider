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

    static func check(_ backend: FakeDeviceBackend, ready: Bool?, device: DeviceID = phone, store: MemoryUnlockCodeStore = MemoryUnlockCodeStore(), ledger: UnlockAttemptLedger) async -> (error: CLIError?, notes: [String]) {
        var notes: [String] = []
        do {
            try await ScreenStateHint.requireUsable(
                after: "Launched com.example.app", ready: ready, on: DeviceRouter.Route(backend: backend, device: device), records: UnlockRecords(store: store, ledger: ledger)
            ) { notes.append($0) }
            return (nil, notes)
        } catch {
            return (error as? CLIError, notes)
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

    @Test("a screen that cleared, or an app shown over the lock screen, passes on the second read")
    func clearedPasses() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend()
            #expect(await Self.check(backend, ready: false, ledger: ledger).error == nil)
            #expect(backend.stateCalls == ["awake read"])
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
    }

    @Test("every command that turns an Android screen off asks first whether anyone could unlock it again")
    func everySleepChecks() throws {
        let sleepers = try Self.files(calling: [".sleepScreen(on:"])
        #expect(sleepers == ["Offsider/Commands/Sleep.swift"])
        #expect(try sleepers.subtracting(Self.files(calling: ["UnattendedLock.check("])).isEmpty)
    }
}
