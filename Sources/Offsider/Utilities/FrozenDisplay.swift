import Foundation
import OffsiderCore

/// Finds an iOS simulator's screenshot that repeats the last one while its tree changed, and recovers that display once by itself.
@MainActor
enum FrozenDisplay {
    /// A frozen display still moves its status bar's clock and its bottom edge, so both are left out of the picture and the tree alike.
    static let bands = (top: IOSBackend.statusBarHeight, bottom: 34.0)
    /// One recovery per device in this time, so a display that freezes again keeps the warning instead of pressing Lock in a loop.
    static let recoveryInterval: TimeInterval = 600

    /// A capture that repeats the last picture over a changed tree, already recorded.
    struct Frozen {
        let record: FrozenDisplayRecord
        let name: String
        let directory: String
    }

    /// What a recovery hands back: the capture and tree taken after it, which the screenshot then masks and writes.
    struct Recovered {
        let capture: CapturedScreen
        let tree: UITree
    }

    /// Records this capture; returns it when it looks frozen. Off with the tree cache, and for any device that is not a simulator; a failed read or write only skips the check.
    static func check(_ capture: CapturedScreen, tree: UITree, device: DeviceID, environment: TreeCacheEnvironment = .current) -> Frozen? {
        guard environment.cacheOn, case .iosSimulator = DeviceIDClassifier.classify(device.rawValue), let directory = environment.directory(),
              var current = record(capture, tree: tree) else { return nil }
        let name = FrozenDisplayRecord.fileName(device: device.rawValue)
        let previous = (try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: FrozenDisplayRecord.maximumBytes)).flatMap { $0 }.flatMap(FrozenDisplayRecord.init(data:))
        current.recoveredAt = previous?.recoveredAt
        try? OffsiderPrivateDirectory.writeAtomically(current.encoded(), named: name, in: directory)
        guard current.looksFrozen(after: previous) else { return nil }
        return Frozen(record: current, name: name, directory: directory)
    }

    /// The whole step for one screenshot: on a frozen display, `restart` (Lock, then wake) and `recapture` once per device per `recoveryInterval`.
    /// Returns the new capture when the picture moved; nil keeps the first, with a warning when it looked frozen.
    static func screen(
        _ capture: CapturedScreen,
        tree: UITree,
        device: DeviceID,
        environment: TreeCacheEnvironment = .current,
        restart: (@MainActor () async throws -> Void)?,
        recapture: @MainActor () async throws -> Recovered
    ) async -> Recovered? {
        guard let frozen = check(capture, tree: tree, device: device, environment: environment) else { return nil }
        let now = environment.now()
        guard let restart, frozen.record.mayRecover(now: now, interval: recoveryInterval) else {
            Console.current.notice(frozenNotice(device, recentlyRecovered: restart != nil))
            return nil
        }
        var attempt = frozen.record
        attempt.recoveredAt = now
        guard (try? OffsiderPrivateDirectory.writeAtomically(attempt.encoded(), named: frozen.name, in: frozen.directory)) != nil else {
            Console.current.notice(frozenNotice(device, recentlyRecovered: false))
            return nil
        }
        let again: Recovered
        do {
            try await restart()
            again = try await recapture()
        } catch {
            Console.current.notice(notRecoveredNotice(device, detail: OffsiderCommand.message(for: error)))
            return nil
        }
        guard var after = record(again.capture, tree: again.tree) else {
            Console.current.notice(notRecoveredNotice(device, detail: "the new capture could not be read"))
            return nil
        }
        after.recoveredAt = now
        try? OffsiderPrivateDirectory.writeAtomically(after.encoded(), named: frozen.name, in: frozen.directory)
        guard after.image != frozen.record.image else {
            Console.current.notice(notRecoveredNotice(device, detail: nil))
            return nil
        }
        Console.current.notice(.note(
            "Recovered a frozen display: pressed Lock, then Home",
            agent: "The display looked frozen (same picture, new elements), so Offsider pressed Lock, then Home, and captured again; the picture now moves (recovered: display)."
        ))
        return again
    }

    /// Lock, a wait for the lock screen, then `wake`'s Home presses, under the device's lock; nil where that cannot be sent.
    static func restart(on backend: any DeviceBackend, device: DeviceID, claims: DeviceClaims = .current) -> (@MainActor () async throws -> Void)? {
        guard case .iosSimulator = DeviceIDClassifier.classify(device.rawValue), let reader = backend as? any SimulatorLockReading else { return nil }
        return {
            try await claims.claim(device)
            try await backend.performTracked(.shortButtonPress(ButtonType.lock.hardwareButton), on: device)
            let clock = { ProcessInfo.processInfo.systemUptime }
            _ = await SimulatorWake.awaitLocked(read: { try await reader.lockScreen(on: device) }, sleep: { try await Task.sleep(for: $0) }, now: clock)
            _ = try await Wake.wakeSimulator(on: reader, device: device)
        }
    }

    static func frozenNotice(_ device: DeviceID, recentlyRecovered: Bool) -> Notice {
        let lock = "offsider button lock --device \(device.rawValue)"
        let wake = "offsider wake --device \(device.rawValue)"
        let why = recentlyRecovered ? " Offsider recovers a display by itself at most once in 10 minutes." : ""
        return .warning(
            "The display looks frozen: same picture, new elements",
            agent: "This screenshot matches the last one, though the elements on screen changed, so the simulator's display may be frozen.\(why) Run `\(lock)`, then `\(wake)`.",
            try: lock
        )
    }

    static func notRecoveredNotice(_ device: DeviceID, detail: String?) -> Notice {
        let doctor = "offsider doctor --device \(device.rawValue)"
        let wake = "offsider wake --device \(device.rawValue)"
        let cause = detail.map { ", but recovery stopped: \(TerminalText.line($0, cap: 200))" } ?? ", and after Lock, then Home, the picture still does not move"
        return .warning(
            "The display looks frozen, and recovery did not help",
            agent: "This screenshot matches the last one, though the elements on screen changed, so the simulator's display may be frozen\(cause). Run `\(wake)` if its lock screen shows, then `\(doctor)`.",
            try: doctor
        )
    }

    /// This capture's digests; nil when its pixels cannot be read.
    static func record(_ capture: CapturedScreen, tree: UITree) -> FrozenDisplayRecord? {
        guard let pixels = capture.image.dataProvider?.data as Data? else { return nil }
        return FrozenDisplayRecord(image: digest(pixels, of: capture), tree: FrozenDisplayRecord.digest(tree: tree, leavingOut: bands))
    }

    /// The rows between the bands; the whole picture when its scale is unknown.
    static func digest(_ pixels: Data, of capture: CapturedScreen) -> String {
        let image = capture.image
        guard let scale = capture.pixelsPerPoint, image.bytesPerRow > 0, pixels.count >= image.bytesPerRow * image.height else {
            return FrozenDisplayRecord.digest(pixels: pixels)
        }
        let first = min(image.height, Int((bands.top * scale).rounded()))
        let end = max(first, image.height - Int((bands.bottom * scale).rounded()))
        return FrozenDisplayRecord.digest(pixels: pixels.subdata(in: (pixels.startIndex + first * image.bytesPerRow)..<(pixels.startIndex + end * image.bytesPerRow)))
    }
}
