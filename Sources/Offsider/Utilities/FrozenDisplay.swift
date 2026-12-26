import Foundation
import OffsiderCore

/// Finds an iOS simulator's screenshot that repeats the last one while its tree changed, and recovers that display once by itself.
@MainActor
enum FrozenDisplay {
    /// A frozen display still moves its status bar's clock and its bottom edge, so both are left out of the picture and the tree alike.
    static let bands = (top: IOSBackend.statusBarHeight, bottom: 34.0)
    /// One recovery per device in this time, so a display that freezes again keeps the warning instead of pressing Lock in a loop.
    static let recoveryInterval: TimeInterval = 600
    /// How long the picture and the tree must both hold, over at least `stillShots` captures, before the screen counts as still.
    static let stillTime: TimeInterval = 0.5
    static let stillShots = 3
    /// How long to wait for a still screen; with the reads before it, well inside the 30 s limit on one capture.
    nonisolated static let settleLimit: TimeInterval = 5
    static let settlePoll: Duration = .milliseconds(50)
    /// How often a tree that only lost elements is read again before no two agreeing counts as cut short.
    static let rereads = 3
    /// The `maskUnproven` reason for a picture the display may have kept from an earlier screen.
    static let unprovenReason = "frozen"

    /// A capture and the tree its masks are placed from, read just before it.
    struct Shot {
        let capture: CapturedScreen
        let tree: UITree
    }

    /// What the screenshot goes on with.
    struct Outcome {
        let shot: Shot
        /// True for a capture taken after Lock and Home, once the screen was still.
        var recovered = false
        /// True when the picture may be of an earlier screen than the tree, so no mask on it is proved.
        var unproven = false
    }

    /// A capture that repeats the last picture over another tree than the one first read with it, which stays on record until the picture changes.
    struct Frozen {
        let record: FrozenDisplayRecord
        let previous: FrozenDisplayRecord
        let file: RecordFile
    }

    /// One simulator's saved record.
    struct RecordFile {
        let name: String
        let directory: String

        /// nil with the tree cache off, and for any device that is not a simulator.
        @MainActor
        init?(_ device: DeviceID, environment: TreeCacheEnvironment) {
            guard environment.cacheOn, case .iosSimulator = DeviceIDClassifier.classify(device.rawValue), let directory = environment.directory() else { return nil }
            (name, self.directory) = (FrozenDisplayRecord.fileName(device: device.rawValue), directory)
        }

        func read() -> FrozenDisplayRecord? {
            (try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: FrozenDisplayRecord.maximumBytes)).flatMap { $0 }.flatMap(FrozenDisplayRecord.init(data:))
        }

        @discardableResult
        func save(_ record: FrozenDisplayRecord, recoveredAt: Date?, recovering: Bool = false, stuck: Bool = false) -> Bool {
            var record = record
            (record.recoveredAt, record.recovering, record.stuck) = (recoveredAt, recovering, stuck)
            return (try? OffsiderPrivateDirectory.writeAtomically(record.encoded(), named: name, in: directory)) != nil
        }

        /// Saves a record made over several captures since `earlier`, keeping what another command's recovery wrote meanwhile; true when one did, so the screen may have been moving.
        func saveKeepingSigns(_ record: FrozenDisplayRecord, since earlier: FrozenDisplayRecord) -> Bool {
            let now = read()
            save(record, recoveredAt: now?.recoveredAt, recovering: now?.recovering ?? false, stuck: now?.stuck == true && now?.image == record.image)
            return now.map { $0.recovering || $0.recoveredAt != earlier.recoveredAt } ?? false
        }
    }

    /// Records a new picture; returns one that looks frozen. Off with the tree cache, and for any device that is not a simulator; a failed read or write only skips the check.
    static func check(_ capture: CapturedScreen, tree: UITree, device: DeviceID, environment: TreeCacheEnvironment = .current) -> Frozen? {
        guard let file = RecordFile(device, environment: environment), let current = record(capture, tree: tree) else { return nil }
        let previous = file.read()
        guard let previous, previous.image == current.image else {
            file.save(current, recoveredAt: previous?.recoveredAt, recovering: previous?.recovering ?? false)
            return nil
        }
        // Written again unchanged, as the tree cache's sweep deletes a file 10 minutes after its last write.
        file.save(previous, recoveredAt: previous.recoveredAt, recovering: previous.recovering, stuck: previous.stuck)
        return current.looksFrozen(after: previous) ? Frozen(record: current, previous: previous, file: file) : nil
    }

    /// Runs `restart` (Lock, then wake), once per device per `recoveryInterval`, only when a fresh capture agrees that this one is frozen; throws when the screen is never still after it, as masks cannot be placed on a moving one.
    static func screen(
        _ capture: CapturedScreen,
        tree: UITree,
        device: DeviceID,
        environment: TreeCacheEnvironment = .current,
        restart: (@MainActor () async throws -> Void)?,
        recapture: @MainActor () async throws -> Shot
    ) async throws -> Outcome {
        var first = Shot(capture: capture, tree: tree)
        if let file = RecordFile(device, environment: environment), let cut = file.read(), cut.recovering {
            // A capture that may press nothing, as of a failure or a hold, does not wait either, and leaves the sign for the next one that does.
            guard restart != nil else {
                Console.current.notice(cutShortNotice(device, still: false))
                return Outcome(shot: first, unproven: true)
            }
            // The app may still be sliding in, or another command may be in the middle of that recovery.
            guard let still = try await settled(environment: environment, recapture: recapture) else {
                file.save(cut, recoveredAt: cut.recoveredAt)
                Console.current.notice(cutShortNotice(device, still: false))
                return Outcome(shot: first, unproven: true)
            }
            file.save(cut, recoveredAt: cut.recoveredAt)
            first = still
            if record(still.capture, tree: still.tree)?.image != cut.image { Console.current.notice(cutShortNotice(device, still: true)) }
        }
        let earlier = RecordFile(device, environment: environment)?.read()
        guard let frozen = check(first.capture, tree: first.tree, device: device, environment: environment) else {
            // A capture that may press nothing can be of a held finger, which each further read keeps down longer.
            return await whole(first, since: earlier, rereads: restart == nil ? 1 : rereads, device: device, environment: environment, recapture: recapture)
        }
        let last = frozen.previous.recoveredAt
        guard let fresh = try? await recapture(), let again = record(fresh.capture, tree: fresh.tree) else {
            Console.current.notice(frozenNotice(device, recentlyRecovered: false))
            return Outcome(shot: first, unproven: true)
        }
        guard again.image == frozen.record.image else {
            let still = (try? await settled(environment: environment, recapture: recapture)) ?? fresh
            if let record = record(still.capture, tree: still.tree) { frozen.file.save(record, recoveredAt: last) }
            return Outcome(shot: still)
        }

        let changes = (first: frozen.record.change(since: frozen.previous), again: again.change(since: frozen.previous))
        // Both pictures are the same, so the tree that lists more is the one no read cut short, unless the screen went back to the last one.
        let keepsFirst = !(changes.first == .certain && changes.again == .none) && count(first.tree) > count(fresh.tree)
        let kept = keepsFirst ? first : fresh
        guard changes.again != .none else { return Outcome(shot: kept) }
        // A first read that was cut short clears itself here: two whole ones that agree and still list all of it miss no mask.
        if again.tree == frozen.record.tree, frozen.previous.isListed(in: kept.tree, leavingOut: bands) { frozen.file.save(again, recoveredAt: last) }
        let now = environment.now()
        let mayRecover = !frozen.previous.stuck && frozen.previous.mayRecover(now: now, interval: recoveryInterval)
        guard let restart, mayRecover, changes == (.certain, .certain), frozen.file.save(frozen.previous, recoveredAt: now, recovering: true) else {
            Console.current.notice(frozen.previous.stuck ? notRecoveredNotice(device, detail: nil) : frozenNotice(device, recentlyRecovered: restart != nil && !mayRecover))
            return Outcome(shot: kept, unproven: true)
        }

        let after: Shot?
        do {
            try await restart()
            after = try await settled(over: kept.tree, environment: environment, recapture: recapture)
        } catch {
            Console.current.notice(notRecoveredNotice(device, detail: OffsiderCommand.message(for: error)))
            return Outcome(shot: kept, unproven: true)
        }
        guard let after, let settledRecord = self.record(after.capture, tree: after.tree) else { throw neverStill(device) }
        let moved = settledRecord.image != frozen.record.image
        frozen.file.save(moved ? settledRecord : frozen.previous, recoveredAt: now, stuck: !moved)
        guard moved else {
            Console.current.notice(notRecoveredNotice(device, detail: nil))
            return Outcome(shot: kept, unproven: true)
        }
        Console.current.notice(.note(
            "Recovered a frozen display: pressed Lock, then Home",
            agent: "The display looked frozen (same picture, new elements), so Offsider pressed Lock, then Home, and captured again once the screen was still; the picture now moves (recovered: display)."
        ))
        return Outcome(shot: after, recovered: true)
    }

    /// A changed picture over a tree that only lost elements is a closed view, or a read that something outside Offsider's turns cut short: it is read again until two reads list as many, and one that never does proves no mask.
    private static func whole(
        _ first: Shot, since earlier: FrozenDisplayRecord?, rereads: Int, device: DeviceID, environment: TreeCacheEnvironment, recapture: @MainActor () async throws -> Shot
    ) async -> Outcome {
        guard let earlier, let file = RecordFile(device, environment: environment),
              var latest = record(first.capture, tree: first.tree), latest.onlyLost(since: earlier) else { return Outcome(shot: first) }
        var shot = first
        for _ in 0..<rereads {
            guard let next = try? await recapture(), let read = record(next.capture, tree: next.tree) else { break }
            let agrees = read.elements?.frames.count == latest.elements?.frames.count
            (shot, latest) = (next, read)
            if agrees {
                let moving = file.saveKeepingSigns(read, since: earlier)
                if moving { Console.current.notice(cutShortNotice(device, still: false)) }
                return Outcome(shot: next, unproven: moving)
            }
        }
        _ = file.saveKeepingSigns(latest, since: earlier)
        return Outcome(shot: Shot(capture: shot.capture, tree: shot.tree.overlapping()))
    }

    /// Captures until the screen is still and hands back the last capture, whose tree was read after the screen stopped; nil when it never is within `limit`, or while an app other than `app`'s is in front.
    static func settled(over app: UITree? = nil, within limit: TimeInterval = settleLimit, environment: TreeCacheEnvironment, recapture: @MainActor () async throws -> Shot) async throws -> Shot? {
        let end = environment.now().addingTimeInterval(limit)
        let process = app.map(SimulatorAppLiveness.applicationPID(in:))
        var last: Look?
        var since = environment.now()
        var held = 0
        // Bounded by count as well, so a clock that does not move cannot hold the loop.
        for _ in 0..<Int(limit / 0.05) {
            let look = Look(try await recapture())
            let now = environment.now()
            if let last, look.holds(last) {
                held += 1
            } else {
                (held, since) = (1, now)
            }
            if held >= stillShots, now.timeIntervalSince(since) >= stillTime, process.map({ $0 == SimulatorAppLiveness.applicationPID(in: look.shot.tree) }) ?? true {
                return look.shot
            }
            last = look
            guard now < end else { return nil }
            try await environment.sleep(settlePoll)
        }
        return nil
    }

    /// One capture as `settled` compares it: exact pixels by tile between the bands, and every element's role, id, label and frame.
    @MainActor
    private struct Look {
        let shot: Shot
        private let pixels: ImageFingerprint?
        private let elements: [String]

        init(_ shot: Shot) {
            self.shot = shot
            let scale = shot.capture.pixelsPerPoint ?? 0
            pixels = ImageFingerprint(
                image: shot.capture.image,
                excludingTopPixels: Int((FrozenDisplay.bands.top * scale).rounded()),
                excludingBottomPixels: Int((FrozenDisplay.bands.bottom * scale).rounded())
            )
            elements = shot.tree.roots.flatMap { $0.flattened() }.map { node in
                let frame = node.frame.map { "\($0.x),\($0.y),\($0.width),\($0.height)" } ?? ""
                return [node.role.rawValue, node.id ?? "", node.label ?? "", frame].joined(separator: "\u{1F}")
            }
        }

        func holds(_ earlier: Look) -> Bool {
            guard elements == earlier.elements, let pixels, let changed = earlier.pixels.flatMap({ pixels.changedTiles(comparedTo: $0) }) else { return false }
            return changed.isSubset(of: caretTiles(of: pixels))
        }

        /// The focused text field's tiles, where a caret blinks on a still screen; none when they cover half the picture, as too little would be left to compare.
        private func caretTiles(of pixels: ImageFingerprint) -> Set<Int> {
            guard let scale = shot.capture.pixelsPerPoint else { return [] }
            let fields = shot.tree.roots.flatMap { $0.flattened() }.filter { $0.role.isTextInput && $0.state.focused == true }.compactMap(\.frame)
            let rects = (try? SecureMask.pixelRects(frames: fields, pixelsPerPoint: scale, imageWidth: pixels.width, imageHeight: pixels.height)) ?? []
            let tiles = pixels.tiles(intersecting: rects.map { PixelRect(x: Int($0.minX), y: Int($0.minY), width: Int($0.width), height: Int($0.height)) })
            return tiles.count * 2 < pixels.comparedTileCount ? tiles : []
        }
    }

    private static func count(_ tree: UITree) -> Int {
        tree.roots.reduce(0) { $0 + $1.flattened().count }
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
            agent: "This screenshot matches the last one, though the elements on screen changed, so the simulator's display may be frozen, with masks placed for a screen it does not show (maskUnproven); another command reading the screen at the same time can look the same.\(why) Run `\(lock)`, then `\(wake)`. Every screenshot has this mark until the picture changes, which one of the lock screen in between shows.",
            try: lock
        )
    }

    static func notRecoveredNotice(_ device: DeviceID, detail: String?) -> Notice {
        let doctor = "offsider doctor --device \(device.rawValue)"
        let wake = "offsider wake --device \(device.rawValue)"
        let cause = detail.map { ", but recovery stopped: \(TerminalText.line($0, cap: 200))" } ?? ", and after Lock, then Home, the picture still does not move"
        return .warning(
            "The display looks frozen, and recovery did not help",
            agent: "This screenshot matches the last one, though the elements on screen changed, so the simulator's display may be frozen\(cause). Its masks may be placed for a screen it does not show (maskUnproven). Run `\(wake)` if its lock screen shows, then `\(doctor)`.",
            try: doctor
        )
    }

    /// For the first screenshot after a recovery that stopped part way.
    static func cutShortNotice(_ device: DeviceID, still: Bool) -> Notice {
        let earlier = "An earlier screenshot stopped part way through recovering this simulator's frozen display"
        let wake = "offsider wake --device \(device.rawValue)"
        guard still else {
            return .warning(
                "The screen may be moving after a display recovery",
                agent: "\(earlier), and this one cannot tell that the screen has been still since, so its masks may be out of place (maskUnproven). Run `\(wake)` if it shows the lock screen, then take it again.",
                try: wake
            )
        }
        return .note(
            "An earlier display recovery was cut short",
            agent: "\(earlier), so this one waited for a still screen. If it shows the lock screen, run `\(wake)`."
        )
    }

    static func neverStill(_ device: DeviceID) -> CLIError {
        let again = "offsider screenshot --device \(device.rawValue)"
        return CLIError(
            errorDescription: "The display looked frozen, so Offsider pressed Lock, then Home, but the same app was not back and still within \(Int(settleLimit)) s, so its masks cannot be placed. The screenshot was withheld and no file was written. Take it again: `\(again)`.",
            reason: .maskUnproven, hint: again
        )
    }

    /// This capture's digests and element positions; nil when its pixels cannot be read.
    static func record(_ capture: CapturedScreen, tree: UITree) -> FrozenDisplayRecord? {
        guard let pixels = capture.image.dataProvider?.data as Data? else { return nil }
        return FrozenDisplayRecord(image: digest(pixels, of: capture), tree: tree, leavingOut: bands)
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
