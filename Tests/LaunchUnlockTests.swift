import ArgumentParser
import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

@Suite("--unlock on app launch, app open and rn open")
@MainActor
struct LaunchUnlockTests {
    static let emulator = DeviceID(rawValue: "emulator-5598", platform: .android)
    static let app = "com.example.app"
    /// The fake emulator's AVD name, which its code is saved under.
    static let avd = "Fake"
    static let locked = AwakeReading(screen: .on, lockScreen: .secure, credential: "pin")
    static let usable = AwakeReading(screen: .on, lockScreen: .hidden, credential: "pin")

    /// Records what had been typed when each start arrived.
    final class Phone: FakeDeviceBackend, AppLifecycleControlling {
        private(set) var codesAtStart: [Int] = []
        /// Runs as each start arrives.
        var onStart: (() -> Void)?

        func began() {
            codesAtStart.append(enteredCodes.count)
            onStart?()
        }

        /// What a start `am start` never finished comes back with.
        var unfinished: AppLifecycleError?

        func start(_ app: String) -> AppLaunch {
            let ready = awake.isUsable
            began()
            return AppLaunch(app: app, start: .cold, restarted: false, linkHandled: true, screenReady: unfinished == nil ? awake.isUsable : ready, unfinished: unfinished)
        }

        func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo { AppInfo(app: app) }
        func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { start(app) }
        func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop { AppStop(app: app, wasRunning: nil) }
        func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch { start(app) }
    }

    enum Start: String, CaseIterable, Sendable {
        case launch = "app launch"
        case open = "app open"
        case rnOpen = "rn open"

        func parse(_ options: [String], device: DeviceID) throws -> any UnlocksBeforeStart & ParsableCommand {
            let options = options + ["--device", device.rawValue]
            switch self {
            case .launch: return try AppLaunchCommand.parse(["--app", LaunchUnlockTests.app] + options)
            case .open: return try AppOpenCommand.parse(["example://home", "--app", LaunchUnlockTests.app] + options)
            case .rnOpen: return try RNOpen.parse(["--port", "8742", "--bundle-id", LaunchUnlockTests.app] + options)
            }
        }

        @MainActor
        func run(_ backend: Phone, unlock: Bool = true, device: DeviceID = emulator, allowance: DeviceAllowance? = nil) async throws {
            let route = DeviceRouter.Route(backend: backend, device: device, allowance: allowance)
            switch try parse(unlock ? ["--unlock"] : [], device: device) {
            case let command as AppLaunchCommand: _ = try await command.start(LaunchUnlockTests.app, inputs: AppLaunchInputs.parse(arguments: [], extras: []), on: route)
            case let command as AppOpenCommand: _ = try await command.start(LaunchUnlockTests.app, on: route)
            case let command as RNOpen: _ = try await command.open(on: route, metro: RNOpenCommandTests.running, clock: ScriptedClock().poll, gate: .current)
            default: Issue.record("no start for \(rawValue)")
            }
        }
    }

    static func phone(_ awake: AwakeReading = locked, afterCode: AwakeReading = usable) -> Phone {
        let backend = Phone(platform: .android, trees: [RNOpenCommandTests.app])
        backend.awake = awake
        backend.afterCode = afterCode
        backend.onOpenURL = { [unowned backend] in backend.began() }
        return backend
    }

    /// A saved code and an empty ledger, kept in memory and a scratch folder.
    static func withCode(_ code: String? = "2580", for key: String = avd, _ body: (MemoryUnlockCodeStore, UnlockAttemptLedger) async throws -> Void) async throws {
        try await WakeCommandTests.withLedger { (ledger: UnlockAttemptLedger) async throws in
            let store = MemoryUnlockCodeStore()
            if let code { store.codes[key] = try #require(UnlockCode(code)) }
            try await UnlockRecords.$current.withValue(UnlockRecords(store: store, ledger: ledger)) { try await body(store, ledger) }
        }
    }

    @Test("types the saved code once, before the start", arguments: Start.allCases)
    func typesOnceThenStarts(_ start: Start) async throws {
        try await Self.withCode { store, _ in
            let backend = Self.phone()
            try await start.run(backend)
            #expect(backend.enteredCodes.count == 1)
            #expect(backend.codesAtStart == [1])
            #expect(store.reads == 1)
        }
    }

    @Test("a screen already on and unlocked is typed nothing, and its saved code is not read", arguments: Start.allCases)
    func unlockedTypesNothing(_ start: Start) async throws {
        try await Self.withCode { store, _ in
            let backend = Self.phone(Self.usable)
            try await start.run(backend)
            #expect(backend.codesAtStart == [0])
            #expect(store.reads == 0)
        }
    }

    @Test("a wrong code starts nothing, and the next run never types it again", arguments: Start.allCases)
    func wrongCodeOnce(_ start: Start) async throws {
        try await Self.withCode { store, ledger in
            let backend = Self.phone(afterCode: Self.locked)
            for _ in 1...2 {
                let error = await #expect(throws: CLIError.self) { try await start.run(backend) }
                #expect(error?.reason == .deviceLocked && error?.ask != nil)
                #expect(error?.hint == "offsider unlock-code set --device \(Self.avd)")
            }
            #expect(backend.enteredCodes.count == 1 && store.reads == 1)
            #expect(backend.codesAtStart.isEmpty)
            #expect(ledger.lastAttempt(Self.avd)?.outcome == .rejected)
        }
    }

    @Test("a lock screen that comes back after the code is device_locked, and rn open does not type the code again for it", arguments: Start.allCases)
    func locksAgain(_ start: Start) async throws {
        try await Self.withCode { _, _ in
            let backend = Self.phone()
            backend.onStart = { [unowned backend] in backend.awake = Self.locked }
            let error = await #expect(throws: CLIError.self) { try await start.run(backend) }
            #expect(error?.reason == .deviceLocked)
            #expect(backend.enteredCodes.count == 1)
        }
    }

    @Test("an alarm over the lock screen starts nothing, types nothing and names what to look at", arguments: Start.allCases)
    func alarmStartsNothing(_ start: Start) async throws {
        try await Self.withCode { store, _ in
            let backend = Self.phone(AwakeReading(screen: .on, lockScreen: .hidden, credential: "pin", coveredLock: .secure))
            backend.foregrounds = [ForegroundActivities(top: "com.example.clock/.Alarm", home: nil)]
            let error = await #expect(throws: CLIError.self) { try await start.run(backend) }
            #expect(error?.reason == .deviceLocked && error?.ask == nil)
            #expect(error?.hint == "offsider describe-ui --device emulator-5598")
            #expect(error?.userFacingDescription.contains("Close com.example.clock first.") == true)
            #expect(backend.codesAtStart.isEmpty && backend.enteredCodes.isEmpty && store.reads == 0)
        }
    }

    @Test("with no saved code nothing starts, and the step is saving one", arguments: Start.allCases)
    func noSavedCode(_ start: Start) async throws {
        try await Self.withCode(nil) { _, _ in
            let backend = Self.phone()
            let error = await #expect(throws: CLIError.self) { try await start.run(backend) }
            #expect(error?.reason == .deviceLocked && error?.hint == "offsider unlock-code set --device \(Self.avd)")
            #expect(backend.enteredCodes.isEmpty && backend.codesAtStart.isEmpty)
        }
    }

    @Test("a start Android never answered is never called launched or opened: the screen in its way is named, or once that has cleared, the wait that ran out", arguments: [
        (Start.launch, "Sent the start of \(app), but "), (Start.open, "Sent the link to \(app), but "),
    ])
    func unansweredStart(_ start: Start, says: String) async throws {
        try await Self.withCode { _, _ in
            let unanswered = AppLifecycleError(.failed, "no answer within 30 s")
            let backend = Self.phone(AwakeReading(screen: .off, lockScreen: .hidden, credential: "pin"))
            backend.unfinished = unanswered
            let dark = await #expect(throws: CLIError.self) { try await start.run(backend, unlock: false) }
            #expect(dark?.reason == .deviceLocked && dark?.hint == "offsider wake --device \(Self.emulator.rawValue)")
            #expect(dark?.userFacingDescription.hasPrefix(says) == true && dark?.userFacingDescription.contains(" is off, ") == true)
            backend.onStart = { [unowned backend] in backend.awake = Self.usable }
            await #expect(throws: unanswered) { try await start.run(backend, unlock: false) }
            #expect(backend.codesAtStart.count == 2)
        }
    }

    // MARK: Where it is refused

    @Test("a phone in personal use is sent nothing: the error asks a person and names the wake that asks for Touch ID", arguments: Start.allCases)
    func personalPhone(_ start: Start) async throws {
        let phone = AppReinstallTests.phone
        let allowance = DeviceAllowance(platform: .android, key: phone.rawValue, name: "Test Pixel", added: Date(), expires: nil, apps: [Self.app], testDevice: false)
        try await Self.withCode(for: phone.rawValue) { store, _ in
            let backend = Self.phone()
            let error = try await DevicePolicyGate.$current.withValue(AppArgumentTests.gate(allowance)) {
                await #expect(throws: CLIError.self) { try await start.run(backend, device: phone, allowance: allowance) }
            }
            #expect(error?.reason == .notSupported)
            #expect(error?.userFacingDescription.contains("is in personal use") == true && error?.userFacingDescription.contains("Nothing was sent.") == true)
            #expect(error?.ask == "Can you unlock \(PersonAsk.devicePlaceholder)?")
            #expect(error?.hint == "offsider wake --unlock --device \(phone.rawValue)")
            #expect(backend.stateCalls.isEmpty && backend.codesAtStart.isEmpty && store.reads == 0)
        }
    }

    @Test("a test phone is unlocked with nobody asked")
    func testPhone() async throws {
        let phone = AppReinstallTests.phone
        let allowance = AppReinstallTests.allowance(testDevice: true)
        let presence = RecordingPresence()
        try await Self.withCode(for: phone.rawValue) { _, _ in
            let backend = Self.phone()
            try await PersonPresence.$current.withValue(presence) {
                try await DevicePolicyGate.$current.withValue(AppArgumentTests.gate(allowance)) {
                    try await Start.launch.run(backend, device: phone, allowance: allowance)
                }
            }
            #expect(backend.codesAtStart == [1])
            #expect(presence.reasons.isEmpty)
        }
    }

    @Test("managed policy that turns saved codes off refuses before anything is sent", arguments: Start.allCases)
    func managedPolicy(_ start: Start) async throws {
        try await Self.withCode { _, _ in
            let backend = Self.phone()
            let error = try await ManagedGate.$sourceOverride.withValue(ManagedGateCommandTests.forced(.allowUnlockCodes)) {
                await #expect(throws: CLIError.self) { try await start.run(backend) }
            }
            #expect(error?.userFacingDescription.contains("allowUnlockCodes") == true)
            #expect(backend.stateCalls.isEmpty && backend.codesAtStart.isEmpty)
        }
    }

    @Test("an iPhone and a simulator refuse --unlock as a bad argument", arguments: Start.allCases)
    func iosRefused(_ start: Start) {
        for id in [AppCommandTests.simulator.rawValue, PolicyFixtures.phone] {
            #expect(throws: (any Error).self) { try start.parse(["--unlock"], device: DeviceID(rawValue: id, platform: .ios)) }
            #expect(throws: Never.self) { _ = try start.parse([], device: DeviceID(rawValue: id, platform: .ios)) }
        }
    }

    // MARK: Recordings

    @Test("while a recording runs nothing is typed or read from the Keychain, and the refusal names the command")
    func recordingHoldsItBack() async throws {
        try await Self.withCode { store, _ in
            let backend = Self.phone()
            let error = await #expect(throws: CLIError.self) {
                try await LaunchUnlockOption.parse(["--unlock"]).unlockFirst(
                    "app launch", BootedDevice(id: Self.emulator, name: Self.avd), on: DeviceRouter.Route(backend: backend, device: Self.emulator), then: "Launching", recordingLive: { _ in true }
                )
            }
            #expect(error?.reason == .deviceBusy && error?.exitCode.rawValue == 8)
            #expect(error?.userFacingDescription.contains("so app launch will not type its unlock code") == true)
            #expect(backend.enteredCodes.isEmpty && store.reads == 0)
        }
    }

    @Test("a recording refuses to start while a start with --unlock holds the device, and only then", arguments: Start.allCases)
    func recordingRefusedMeanwhile(_ start: Start) throws {
        func holder(_ options: [String]) throws -> DeviceLockHolder {
            DeviceLockHolder(pid: 4242, command: LaunchUnlockOption.lockName(try start.parse(options, device: Self.emulator), path: start.rawValue), startedAt: nil)
        }
        let key = DeviceLockKey(platform: .android, id: Self.emulator.rawValue)
        let unlocking = try holder(["--unlock"])
        let error = #expect(throws: DeviceBusy.self) { try RecordVideo.refuseDuringSignIn(key, device: Self.emulator.rawValue, holder: { _ in unlocking }) }
        #expect(error?.failureMessage.contains("offsider \(start.rawValue) --unlock") == true)
        let plain = try holder([])
        #expect(plain.command == start.rawValue)
        try RecordVideo.refuseDuringSignIn(key, device: Self.emulator.rawValue, holder: { _ in plain })
    }

    // MARK: After the code

    @Test("after the first unlock since a device started up, the start waits for Android to open its apps, and for no longer than 10 s")
    func waitsForFirstUnlock() async throws {
        func waits(opensAfter polls: Int) async throws -> Int {
            var sleeps = 0
            try await Self.withCode { _, _ in
                var opening = Self.usable
                opening.userUnlocked = false
                let backend = Self.phone(afterCode: opening)
                try await LaunchUnlockOption.parse(["--unlock"]).unlockFirst(
                    "app launch", BootedDevice(id: Self.emulator, name: Self.avd), on: DeviceRouter.Route(backend: backend, device: Self.emulator), then: "Launching", recordingLive: { _ in false }
                ) { _ in
                    sleeps += 1
                    if sleeps == polls { backend.awake.userUnlocked = true }
                }
            }
            return sleeps
        }
        #expect(try await waits(opensAfter: 3) == 3)
        #expect(try await waits(opensAfter: .max) == 20)
    }

    // MARK: Every command

    @Test("a physical device's audit record names the option", arguments: Start.allCases)
    func audited(_ start: Start) throws {
        #expect(try start.parse(["--unlock"], device: Self.emulator).auditedAction == "unlock")
        #expect(try start.parse([], device: Self.emulator).auditedAction == nil)
    }

    @Test("every command that starts an app or sends it a link takes --unlock, and asks where it may before it unlocks")
    func everyStartUnlocks() throws {
        let starters = try LaunchBehindLockScreenTests.files(calling: [".launchApp(", ".openLink(", ".openURL("])
        #expect(!starters.isEmpty)
        #expect(try starters.subtracting(LaunchBehindLockScreenTests.files(calling: ["unlockOption.validate(for:"])).isEmpty)
        #expect(try starters.subtracting(LaunchBehindLockScreenTests.files(calling: ["unlockOption.authorise("])).isEmpty)
        #expect(try starters.subtracting(LaunchBehindLockScreenTests.files(calling: ["unlockOption.unlockFirst("])).isEmpty)
    }
}
