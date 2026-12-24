import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

@Suite("Sleep and lock with nobody to unlock")
@MainActor
struct UnattendedLockTests {
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let phone = WakeCommandTests.phone
    static let pin = AwakeReading(screen: .on, lockScreen: .hidden, credential: "pin")

    /// The code kept under the fake emulator's AVD name and the fake phone's serial.
    static func saved() throws -> MemoryUnlockCodeStore {
        let store = try WakeCommandTests.store("2580")
        store.codes["Fake"] = store.codes[phone.rawValue]
        return store
    }

    static func bound<T>(
        unattended: Bool = true, runs: EvidenceRunEnvironment? = nil, store: MemoryUnlockCodeStore = MemoryUnlockCodeStore(), ledger: UnlockAttemptLedger, _ body: () async throws -> T
    ) async throws -> T {
        try await Unattended.$isOn.withValue(unattended) {
            try await PersonStepQueue.$current.withValue(PersonStepQueue(environment: runs, command: "sleep", arguments: [])) {
                try await UnlockRecords.$current.withValue(UnlockRecords(store: store, ledger: ledger)) { try await body() }
            }
        }
    }

    static func refusal(
        _ reading: AwakeReading, device: DeviceID = emulator, unattended: Bool = true, runs: EvidenceRunEnvironment? = nil, store: MemoryUnlockCodeStore = MemoryUnlockCodeStore(),
        ledger: UnlockAttemptLedger
    ) async throws -> (error: CLIError?, reads: [String]) {
        let backend = WakeCommandTests.backend(reading)
        do {
            try await bound(unattended: unattended, runs: runs, store: store, ledger: ledger) { try await UnattendedLock.check("sleep", backend: backend, device: device) }
            return (nil, backend.stateCalls)
        } catch let error as CLIError {
            return (error, backend.stateCalls)
        }
    }

    @Test("unattended, sleep on a device with a PIN and no saved code refuses with nothing sent, naming stay-awake and asking a person to run it")
    func refusesUnattended() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let result = try await Self.refusal(Self.pin, ledger: ledger)
            let error = try #require(result.error)
            #expect(error.reason == .personRequired)
            #expect(error.userFacingDescription.hasPrefix("OFFSIDER_UNATTENDED is on, and Fake (emulator-5554) has a PIN with no saved code"))
            #expect(error.userFacingDescription.contains("Nothing was sent."))
            #expect(error.hint == "offsider stay-awake on --device emulator-5554")
            #expect(error.ask?.contains("`offsider sleep --device emulator-5554`") == true)
            #expect(result.reads == ["awake read"])
        }
    }

    @Test("a run that records the device refuses the same way; one for another device, or none, does not and reads nothing")
    func refusesWhileRecording() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let fixture = try RunFixture()
            _ = try RunDeviceTests.start(fixture, "android", devices: [Self.emulator])
            let recording = try await Self.refusal(Self.pin, unattended: false, runs: fixture.environment(), ledger: ledger)
            #expect(recording.error?.reason == .personRequired)
            #expect(recording.error?.userFacingDescription.hasPrefix("A run is recording this device, and ") == true)

            let other = try await Self.refusal(Self.pin, device: Self.phone, unattended: false, runs: fixture.environment(), ledger: ledger)
            #expect(other.error == nil && other.reads.isEmpty)
            let attended = try await Self.refusal(Self.pin, unattended: false, ledger: ledger)
            #expect(attended.error == nil && attended.reads.isEmpty)
        }
    }

    @Test("OFFSIDER_RUN in front of the command never hides the session's run, whether off or a folder that has stopped", arguments: ["off", "stopped"])
    func overrideHidesNothing(_ value: String) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let fixture = try RunFixture()
            var variables = ["OFFSIDER_RUN": value]
            if value == "stopped" {
                variables["OFFSIDER_RUN"] = fixture.folder("elsewhere")
                _ = try RunDeviceTests.start(fixture, "elsewhere", variables: variables)
                _ = try RunRegistry.stop(in: fixture.environment(variables: variables))
            }
            let environment = fixture.environment(variables: variables)
            #expect(try await Self.refusal(Self.pin, unattended: false, runs: environment, ledger: ledger).error == nil)
            _ = try RunDeviceTests.start(fixture, "android", devices: [Self.emulator])
            #expect(try RunRegistry.active(in: environment, device: RunDevice(Self.emulator)) == nil)
            let hidden = try await Self.refusal(Self.pin, unattended: false, runs: environment, ledger: ledger)
            #expect(hidden.error?.reason == .personRequired)
            #expect(hidden.error?.userFacingDescription.hasPrefix("A run is recording this device, and ") == true)
        }
    }

    @Test("a folder OFFSIDER_RUN names that is recording counts as a run")
    func overrideFolderCounts() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let fixture = try RunFixture()
            let environment = fixture.environment(variables: ["OFFSIDER_RUN": fixture.folder("elsewhere")])
            #expect(try await Self.refusal(Self.pin, unattended: false, runs: environment, ledger: ledger).error?.reason == .personRequired)
        }
    }

    @Test("a lock Offsider cannot read refuses and says so, even with a code saved, since wake --unlock types nothing into an unknown lock")
    func unreadLockRefuses() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let unread = AwakeReading(screen: .on, lockScreen: .hidden)
            for store in [MemoryUnlockCodeStore(), try Self.saved()] {
                let error = try #require(try await Self.refusal(unread, store: store, ledger: ledger).error)
                #expect(error.reason == .personRequired)
                #expect(error.userFacingDescription.hasPrefix("OFFSIDER_UNATTENDED is on, and Offsider could not read whether Fake (emulator-5554) has a PIN, pattern or password"))
                #expect(error.hint == "offsider stay-awake on --device emulator-5554")
            }
        }
    }

    @Test("nothing to unlock, or a screen already dark or locked, is left alone", arguments: [
        AwakeReading(screen: .on, lockScreen: .hidden, credential: "none"),
        AwakeReading(screen: .on, lockScreen: .swipe, credential: "none"),
        AwakeReading(screen: .off, lockScreen: .hidden, credential: "pin"),
        AwakeReading(screen: .on, lockScreen: .secure, credential: "pin"),
    ])
    func leavesOthersAlone(_ reading: AwakeReading) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            #expect(try await Self.refusal(reading, ledger: ledger).error == nil)
        }
    }

    @Test("a saved code lets an emulator sleep, but not a phone in personal use, whose code needs a person's Touch ID, and the code is never read")
    func savedCode() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let store = try Self.saved()
            #expect(try await Self.refusal(Self.pin, store: store, ledger: ledger).error == nil)
            #expect(try await Self.refusal(Self.pin, device: Self.phone, store: store, ledger: ledger).error?.reason == .personRequired)
            #expect(store.reads == 0)
        }
    }

    @Test("a code that would not clear the lock counts as none: a pattern, one turned down, or a Keychain that will not say")
    func codesThatDoNotHelp() async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let store = try Self.saved()
            let records = UnlockRecords(store: store, ledger: ledger)
            #expect(UnattendedLock.blocker(Self.pin, key: "Fake", whole: true, records: records) == nil)
            #expect(UnattendedLock.blocker(AwakeReading(screen: .on, lockScreen: .hidden, credential: "pattern"), key: "Fake", whole: true, records: records) != nil)
            #expect(UnattendedLock.blocker(Self.pin, key: nil, whole: true, records: records) != nil)
            store.hasCodeError = CLIError(errorDescription: "locked")
            #expect(UnattendedLock.blocker(Self.pin, key: "Fake", whole: true, records: records) != nil)
            store.hasCodeError = nil
            try ledger.record(UnlockAttemptRecord(outcome: .rejected, at: nil, credential: "pin"), for: "Fake")
            #expect(UnattendedLock.blocker(Self.pin, key: "Fake", whole: true, records: records) != nil)
        }
    }

    private final class AndroidSession: InputSession {
        let device = UnattendedLockTests.emulator
        private(set) var events: [InputEvent] = []

        func perform(_ event: InputEvent) async throws { events.append(event) }
        func performPhysicalTap(at point: (x: Double, y: Double), preDelay: Double?, postDelay: Double?) async throws {}
        func close() async {}
    }

    @Test("a lock press is held to it wherever input is sent, so a batch step or a long press cannot slip past, and other buttons read nothing", arguments: [
        InputEvent.shortButtonPress(.lock), .button(direction: .down, button: .lock),
        .composite([.delay(0.1), .button(direction: .down, button: .lock), .delay(1), .button(direction: .up, button: .lock)]),
    ])
    func lockPressIsGated(_ event: InputEvent) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let backend = WakeCommandTests.backend(Self.pin)
            let base = AndroidSession()
            let session = TrackedInputSession.wrapping(base, backend: backend)
            let error = await #expect(throws: CLIError.self) { try await Self.bound(ledger: ledger) { try await session.perform(event) } }
            #expect(error?.reason == .personRequired)
            #expect(error?.ask?.contains("`offsider button lock --device emulator-5554`") == true)
            #expect(base.events.isEmpty)

            let reads = backend.stateCalls.count
            try await Self.bound(ledger: ledger) { try await session.perform(.shortButtonPress(.home)) }
            #expect(base.events == [.shortButtonPress(.home)] && backend.stateCalls.count == reads)
        }
    }
}
