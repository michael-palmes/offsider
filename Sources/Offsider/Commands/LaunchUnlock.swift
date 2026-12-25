import ArgumentParser
import Foundation
import OffsiderCore

/// `--unlock` on the commands that start an app: `wake --unlock`'s own path, once, before the start.
struct LaunchUnlockOption: ParsableArguments {
    @Flag(name: .customLong("unlock"), help: "Android emulators and test devices: first turn the screen on and unlock it, typing the code saved with `offsider unlock-code set` once, as `wake --unlock` does.")
    var unlock = false

    /// The first unlock since a device started up opens its apps a moment later.
    static let settlePolls = 20
    static let settlePoll: Duration = .milliseconds(500)

    /// For a command's `validate`, before any device is reached.
    func validate(for device: String) throws {
        if unlock { try Wake.requireUnlockable(device) }
    }

    /// Managed policy, then the device: a phone in personal use is refused before anything is sent, as its code needs its owner's Touch ID.
    @MainActor
    func authorise(on route: DeviceRouter.Route, gate: DevicePolicyGate = .current) throws {
        guard unlock else { return }
        let device = route.device.rawValue
        try CLIError.requireManaged(.allowUnlockCodes, outcome: "Nothing was sent to \(device).")
        let wake = "offsider wake --unlock --device \(device)"
        try AppReinstall.requireTestDevice(
            route, action: "--unlock", why: "types a saved code with nobody asked", otherwise: " Run `\(wake)`, which asks for Touch ID first, then the same command without --unlock.",
            hint: wake, ask: "Can you unlock \(PersonAsk.devicePlaceholder)?", gate: gate
        )
    }

    /// Unlocks the screen, or fails as `wake --unlock` does with nothing started; sends nothing to one already on and unlocked, bar closing an open notification shade. `then` is what the command does next.
    @MainActor
    func unlockFirst(
        _ command: String, _ booted: BootedDevice, on route: DeviceRouter.Route, then doing: String, records: UnlockRecords = .current,
        recordingLive: (DeviceLockKey) -> Bool = { RecordingMarker.isLive($0) }, sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        guard unlock else { return }
        guard let backend = route.backend as? any AwakeControlling else { throw CLIError.notSupported("--unlock is not available for \(booted.id.rawValue).") }
        let woken = try await Wake.result(
            unlock: true, json: false, booted: booted, backend: backend, store: records.store, ledger: records.ledger, command: command,
            whole: route.isWhole, confirm: Wake.unlockConsent(whole: route.isWhole), recordingLive: recordingLive
        )
        guard !woken.sent.isEmpty else { return }
        Console.current.notice(.note(woken.text))
        if woken.sent.contains("code"), let reader = backend as? any FirstUnlockReading {
            for _ in 1...Self.settlePolls {
                guard let reading = try? await reader.firstUnlockState(on: booted.id), reading.userUnlocked == false else { break }
                try await sleep(Self.settlePoll)
            }
        }
        Console.current.relabel(doing)
    }

    /// The name a command holds the device under: a recording refuses to start while one that may type a code holds it.
    static func lockName(_ command: any ParsableCommand, path: String) -> String {
        (command as? any UnlocksBeforeStart)?.unlockOption.unlock == true ? path + RecordingMarker.unlockSuffix : path
    }
}

/// A command that starts an app and takes `--unlock`; a physical device's audit record names the option.
protocol UnlocksBeforeStart: AuditsAction {
    var unlockOption: LaunchUnlockOption { get }
}

extension UnlocksBeforeStart {
    var auditedAction: String? { unlockOption.unlock ? "unlock" : nil }
}

extension DeviceRouter.Route {
    /// An emulator, a simulator or a test device: a saved code is typed there with no person asked.
    var isWhole: Bool {
        allowance.map { DevicePolicyGate.current.policy().drivesWhole($0) } ?? !device.isPhysicalAndroidDevice
    }
}
