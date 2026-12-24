import Foundation
import OffsiderCore

/// Refuses `sleep` and `button lock` on an Android device only a person could unlock again, or whose lock Offsider cannot read, while the session is unattended or a run records the device.
enum UnattendedLock {
    /// The gate `TrackedInputSession` runs, so a `batch` step is held to it too.
    @MainActor
    static func check(_ event: InputEvent, backend: any DeviceBackend, device: DeviceID) async throws {
        guard device.platform == .android, event.presses(.lock) else { return }
        try await check("button lock", backend: backend, device: device)
    }

    @MainActor
    static func check(_ command: String, backend: any DeviceBackend, device: DeviceID) async throws {
        guard device.platform == .android, let backend = backend as? any AwakeControlling else { return }
        let why: String
        if Unattended.isOn {
            why = UnattendedMode.because
        } else if let runs = PersonStepQueue.current.environment, try RunRegistry.covers(RunDevice(device), in: runs) {
            why = "A run is recording this device"
        } else {
            return
        }
        let reading = try await backend.awakeState(on: device)
        // A screen already dark or behind its lock screen has nothing left to lose.
        guard reading.hasCredential || reading.lockUnread, reading.lockScreen != .secure, reading.screen == .on || reading.screen == .dreaming else { return }
        let booted = try await backend.requireBootedDevice(device)
        let allowance = CommandScope.current.routes.last { $0.device == device }?.allowance
        let whole = allowance.map { DevicePolicyGate.current.policy().drivesWhole($0) } ?? !device.isPhysicalAndroidDevice
        let serial = device.rawValue
        let name = DeviceName.android(serial: serial, listed: booted.name, maker: reading.maker)
        let risk: String
        if reading.lockUnread {
            risk = "Offsider could not read whether \(name) has a PIN, pattern or password, so once locked it may stay locked"
        } else if let blocker = blocker(reading, key: StableDeviceKey.of(booted), whole: whole, records: .current) {
            risk = "\(name) has a \(reading.credentialName) \(blocker), so once locked it would stay locked"
        } else {
            return
        }
        ErrorReporter.noteDeviceName(name)
        throw CLIError.personRequired(
            "\(why), and \(risk) until someone unlocks it by hand. Nothing was sent. Leave the screen on until the work is done.",
            hint: "offsider stay-awake on --device \(serial)",
            ask: "Can you run `offsider \(command) --device \(serial)` at the Mac, and unlock \(name) when it is needed again?"
        )
    }

    /// Why `wake --unlock` could not clear this lock by itself, to follow "has a PIN"; nil when it could.
    static func blocker(_ reading: AwakeReading, key: String?, whole: Bool, records: UnlockRecords) -> String? {
        if reading.credential == "pattern" { return "Offsider never draws" }
        guard let key, (try? records.store.hasCode(for: key)) == true else { return "with no saved code Offsider can use" }
        if records.ledger.lastAttempt(key) != nil { return "whose saved code did not unlock it last time" }
        if ManagedGate.refusal(.allowUnlockCodes) != nil { return "that managed policy stops Offsider typing" }
        return whole ? nil : "whose saved code needs a person's Touch ID"
    }
}

extension InputEvent {
    /// Whether any part of the event presses `button`.
    func presses(_ button: HardwareButton) -> Bool {
        switch self {
        case .shortButtonPress(let pressed), .button(_, let pressed): return pressed == button
        case .composite(let events): return events.contains { $0.presses(button) }
        case .tapAt, .touch, .twoFingerTouch, .swipe, .keyboard, .shortKeyPress, .delay: return false
        }
    }
}

extension RunRegistry {
    /// Whether a run of the caller's covers `device`, for a guard: the session's own records count whatever `OFFSIDER_RUN` says, so no prefix hides a run, and a folder it names that still records counts too.
    static func covers(_ device: RunDevice, in environment: EvidenceRunEnvironment) throws -> Bool {
        var own = environment
        own.variables[EvidenceRunEnvironment.variable] = nil
        if try active(in: own, device: device) != nil { return true }
        guard case .folder = environment.override else { return false }
        return try active(in: environment, device: device) != nil
    }
}
