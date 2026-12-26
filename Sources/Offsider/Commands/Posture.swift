import ArgumentParser
import Foundation
import OffsiderCore

struct PostureCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "posture",
        abstract: "Read or set a foldable's posture, waiting until the device reports it.",
        discussion: """
        Postures: closed (the cover display is active), half-opened, open (the inner display is active). Without \
        a value, prints the current posture and the active display. A device with one display is not foldable. \
        On an iOS simulator Offsider moves the hinge as Device Hub's slider does (closed 0, half-opened 120, open \
        180 degrees); --angle sets another angle. Telling half-opened from open needs a hinge reading, which takes \
        a moment. Folding one held on its side waits until its screen has finished turning. On an Android emulator without gRPC, and on an allowed USB foldable phone, a posture is a \
        `cmd device_state` override that stays until `posture reset` (or a reboot) drops it and the hinge decides \
        again; on a phone Offsider records it, and `session stop` and `devices remove` take it off.

        Examples:
          offsider posture --device DEVICE_ID
          offsider posture open --device DEVICE_ID
          offsider posture --angle 90 --device DEVICE_ID
          offsider posture reset --device DEVICE_ID
        """
    )

    @Argument(help: ArgumentHelp("The posture to set, or reset to drop an Android override; omit to read the current one.", valueName: "closed|half-opened|open|reset"))
    var value: String?

    @Option(help: ArgumentHelp("The hinge angle to move to, from 0 (closed) to 180 (open); iOS simulators only.", valueName: "degrees"))
    var angle: Int?

    @Option(help: ArgumentHelp("Seconds to wait for the posture, from 0.5 to 60.", valueName: "seconds"))
    var timeout: Double = 10

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    static let settable: [Posture] = [.closed, .halfOpened, .open]
    /// How long a refused request waits for the device to read the posture anyway.
    static let refusedRequestWindow: TimeInterval = 3

    var isReset: Bool { value?.trimmingCharacters(in: .whitespaces).lowercased() == "reset" }

    func validate() throws {
        if isReset {
            guard angle == nil else { throw ValidationError("Give reset or --angle, not both.") }
            guard timeout == 10 else { throw ValidationError("posture reset takes no --timeout: it drops the override and reads the posture once.") }
            return
        }
        _ = try target()
        guard (0.5...60).contains(timeout) else {
            throw ValidationError("--timeout must be from 0.5 to 60 seconds; got \(DeviceSettingsReport.number(timeout)).")
        }
    }

    func target() throws -> Posture? {
        if let angle {
            guard value == nil else {
                throw ValidationError("Give a posture or --angle, not both.")
            }
            guard HingeControl.range.contains(angle) else {
                throw ValidationError("--angle must be from 0 to 180 degrees; got \(angle).")
            }
            return nil
        }
        guard let value else { return nil }
        guard let posture = Posture(rawValue: value.trimmingCharacters(in: .whitespaces).lowercased()), Self.settable.contains(posture) else {
            throw ValidationError("Unknown posture '\(value)'. Use one of: \(Self.settable.map(\.rawValue).joined(separator: ", ")).")
        }
        return posture
    }

    func run() async throws {
        if isReset { return try await reset() }
        let target = try target()
        let watchdog = DeviceWatchdog()
        let logger = OffsiderLogger()
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog, locking: target != nil || angle != nil)
        let console = Console.current
        let label = target.map { "Moving to \($0.rawValue)" } ?? angle.map { "Moving the hinge to \($0) degrees" } ?? "Reading the posture"
        let result = try await console.progress(label) {
            try await watchdog.guarding(bound: DeviceWatchdog.setupBound, device: deviceOption.id) {
                try await route.backend.prepare()
                let device = try await route.backend.requireBootedDevice(route.device).id
                watchdog.arm(bound: timeout + 10 + Self.turnTimeout, device: deviceOption.id)
                return try await Self.apply(
                    target, angle: angle, timeout: timeout, on: device, backend: route.backend, deviceName: deviceOption.id,
                    sleep: { try await Task.sleep(for: $0) }, now: { Date().timeIntervalSinceReferenceDate }
                )
            }
        }
        let person = DevicePersonView.posture(
            result.current, previous: result.previous, screen: result.screen, platform: result.platform, state: result.state, angle: angle,
            setting: target != nil || angle != nil
        )
        DevicePersonView.emit(result.text(json: json), json: json, person: person, notices: Self.notices(result, set: target != nil, on: route.device), console: console)
    }

    /// Reads that disagree; and after folding an allowed phone, how a person takes the override off; it outlives the command, unless this posture was the hinge's own and left none.
    static func notices(_ result: Result, set: Bool, on device: DeviceID) -> [Notice] {
        var notices: [Notice] = []
        if let reads = result.reads, reads.disagree {
            notices.append(.warning("\(reads.sentence) Read again with `offsider posture --device \(device.rawValue)` before relying on either."))
        }
        guard set, device.isPhysicalAndroidDevice, result.overrideLeft == true, result.previous != result.current else { return notices }
        let undo = "offsider posture reset --device \(device.rawValue)"
        return notices + [DevicePersonView.lasting("The fold stays until reset", undo: undo, label: "Reset", agent: "Note: the posture stays \(result.current.rawValue) on \(device.rawValue) until `\(undo)` or a reboot; `session stop` also resets it.")]
    }

    /// Drops an Android device-state override, then reads the posture the hinge gives.
    private func reset() async throws {
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: OffsiderLogger())
        let console = Console.current
        let (dropped, current, state) = try await console.progress("Resetting the posture") {
            guard route.device.platform == .android, let folder = route.backend as? any PostureResetting else {
                throw CLIError(errorDescription: "posture reset is Android only: an iOS simulator's hinge has no override. Set a posture instead.", reason: .notSupported)
            }
            try await route.backend.prepare()
            let device = try await route.backend.requireBootedDevice(route.device).id
            let dropped = try await folder.resetPosture(on: device)
            let current = try await folder.posture(of: device) ?? .unknown
            return (dropped, current, await (folder as? any PostureStateNaming)?.postureStateName(of: device))
        }
        let headline = dropped ? "Posture reset, now \(current.rawValue)" : "No posture override was set"
        let detail = state.map { "device state \($0)" }
        let text = json
            ? DisplayReport.postureResetJSON(reset: dropped, current: current, state: state, on: route.device)
            : "\(headline) on \(route.device.rawValue)" + (detail.map { " (\($0))" } ?? "") + "."
        DevicePersonView.emit(text, json: json, person: DevicePersonView.receipt(headline, aside: detail), console: console)
    }

    /// The posture after the command, and what the device read beside it; `previous` only when the command set one.
    struct Result {
        let current: Posture
        let previous: Posture?
        let screen: UIScreenInfo?
        let platform: DevicePlatform
        let state: String?
        /// Whether the device reads an override that stays until a reset.
        var overrideLeft: Bool? = nil
        var reads: PostureReads?

        func text(json: Bool) -> String {
            json
                ? DisplayReport.postureJSON(current, previous: previous, screen: screen, platform: platform, state: state, reads: reads)
                : DisplayReport.postureLine(current, screen: screen, platform: platform, state: state)
        }
    }

    @MainActor
    static func report(
        _ target: Posture?,
        angle: Int? = nil,
        json: Bool,
        timeout: TimeInterval,
        on device: DeviceID,
        backend: any DeviceBackend,
        deviceName: String,
        sleep: @MainActor (Duration) async throws -> Void,
        now: @MainActor () -> TimeInterval
    ) async throws -> String {
        try await apply(target, angle: angle, timeout: timeout, on: device, backend: backend, deviceName: deviceName, sleep: sleep, now: now).text(json: json)
    }

    @MainActor
    static func apply(
        _ target: Posture?,
        angle: Int? = nil,
        timeout: TimeInterval,
        on device: DeviceID,
        backend: any DeviceBackend,
        deviceName: String,
        sleep: @MainActor (Duration) async throws -> Void,
        now: @MainActor () -> TimeInterval
    ) async throws -> Result {
        guard let folder = backend as? any PostureControlling else {
            throw CLIError(errorDescription: "posture is not available for \(deviceName) yet.", reason: .notSupported)
        }
        guard let previous = try await folder.posture(of: device) else {
            throw CLIError(errorDescription: DisplayReport.notFoldable(device: deviceName), reason: .notSupported)
        }
        var current = previous
        if let angle {
            current = try await moveHinge(to: angle, from: previous, timeout: timeout, on: device, folder: folder, deviceName: deviceName, sleep: sleep, now: now)
        } else if let target, target != previous {
            let before = try? await backend.screenInfo(for: device)
            do {
                try await folder.requestPosture(target, on: device)
            } catch {
                // The hinge service can refuse a link while the device is moving, so what the device reads decides.
                let confirmed = try? await StateWait.run(
                    target: target, timeout: Self.refusedRequestWindow, read: { try await folder.posture(of: device) }, request: {}, sleep: sleep, now: now
                )
                guard confirmed == .reached else { throw error }
            }
            let outcome = try await StateWait.run(
                target: target,
                timeout: timeout,
                read: { try await folder.posture(of: device) },
                request: { try? await folder.requestPosture(target, on: device) },
                sleep: sleep,
                now: now
            )
            guard outcome == .reached else {
                let reads = await (folder as? any PostureReading)?.postureReads(of: device, fresh: true)
                throw CLIError(errorDescription: timeoutMessage(target: target, timeout: timeout, platform: device.platform, device: deviceName, reads: reads), reason: .stateNotReached)
            }
            current = target
            // The device state commits before the panel swap, so read the screen afresh until it follows it.
            let swapDeadline = now() + min(timeout, 10)
            while now() < swapDeadline {
                let screen = try? await backend.screenInfo(for: device)
                if screen.map({ Self.panelChanged(from: before, to: $0, target: target) }) ?? true { break }
                folder.forgetScreen(of: device)
                try await sleep(.milliseconds(250))
            }
            if target == .closed, device.platform == .ios, try await !turnSettles(from: before, on: device, backend: backend, sleep: sleep, now: now) {
                throw CLIError(errorDescription: stillTurningMessage(device: deviceName), reason: .stateNotReached)
            }
        }
        let screen = try? await backend.screenInfo(for: device)
        let named = folder as? any PostureStateNaming
        let state = await named?.postureStateName(of: device)
        let reads = await (folder as? any PostureReading)?.postureReads(of: device, fresh: false)
        return Result(current: current, previous: target == nil && angle == nil ? nil : previous, screen: screen, platform: device.platform, state: state, overrideLeft: await named?.postureIsOverridden(on: device), reads: reads)
    }

    /// How long the cover must read the turn the device was held in before the fold; iOS animates its last turn for about this long.
    static let heldTurnTime: TimeInterval = 0.5
    /// How long any other turn must hold, as an app the cover shows upright gives: longer than the opposite landscape shows on the way.
    static let otherTurnTime: TimeInterval = 1.2
    static let turnTimeout: TimeInterval = 3

    /// Waits for a fold to finish turning the cover: held sideways, it shows the opposite landscape first, and a tap mapped or sent then lands elsewhere. False when it is still turning after `turnTimeout`; a device held upright folds with no turn to wait for.
    @MainActor
    static func turnSettles(
        from before: UIScreenInfo?,
        on device: DeviceID,
        backend: any DeviceBackend,
        sleep: @MainActor (Duration) async throws -> Void,
        now: @MainActor () -> TimeInterval
    ) async throws -> Bool {
        let held = before?.rotationDegrees
        guard held != 0 else { return true }
        let start = now()
        var last: Int?
        var since = start
        while true {
            let turn = try? await backend.screenInfo(for: device)?.rotationDegrees
            if held == nil, turn == nil { return true }
            let time = now()
            if turn != last { (last, since) = (turn, time) }
            if let turn, time - since >= (turn == held ? heldTurnTime : otherTurnTime) { return true }
            guard time - start < turnTimeout else { return false }
            try await sleep(.milliseconds(50))
        }
    }

    static func stillTurningMessage(device: String) -> String {
        "The simulator folded, but its screen was still turning after \(DeviceSettingsReport.number(turnTimeout)) s, so a tap now could land in the wrong place. Run `offsider orientation --device \(device)` until it reads the same twice, then carry on."
    }

    /// Waits for the hinge to read `angle`, then for the posture to settle: which panel shows depends on the way the hinge moved, not only where it stops. A hinge already there with its panel showing is not moved.
    @MainActor
    static func moveHinge(
        to angle: Int,
        from previous: Posture,
        timeout: TimeInterval,
        on device: DeviceID,
        folder: any PostureControlling,
        deviceName: String,
        sleep: @MainActor (Duration) async throws -> Void,
        now: @MainActor () -> TimeInterval
    ) async throws -> Posture {
        guard let hinge = folder as? any HingeControlling else {
            throw CLIError(errorDescription: "posture --angle is not available for \(deviceName); set a posture by name instead.", reason: .notSupported)
        }
        let readAngle: @MainActor () async throws -> Int? = { try await hinge.hingeAngle(of: device).map { Int($0.rounded()) } }
        if try await readAngle() == angle, HingeControl.panelMatches(previous, angle: angle) { return previous }
        do {
            try await hinge.requestHingeAngle(angle, on: device)
        } catch {
            let confirmed = try? await StateWait.run(target: angle, timeout: refusedRequestWindow, read: readAngle, request: {}, sleep: sleep, now: now)
            guard confirmed == .reached else { throw error }
        }
        let outcome = try await StateWait.run(
            target: angle,
            timeout: timeout,
            read: readAngle,
            request: { try? await hinge.requestHingeAngle(angle, on: device) },
            sleep: sleep,
            now: now
        )
        guard outcome == .reached else {
            let check = "Check with `offsider posture --device \(deviceName)`."
            guard try await readAngle() != nil else {
                throw CLIError(errorDescription: "The hinge moved, but Offsider could not read its angle to confirm \(angle) degrees. \(check)", reason: .postureFailed)
            }
            let reads = await (folder as? any PostureReading)?.postureReads(of: device, fresh: true)
            throw CLIError(errorDescription: "The hinge did not reach \(angle) degrees within \(DeviceSettingsReport.number(timeout)) s. \(reads.map { $0.sentence + " " } ?? "")\(check)", reason: .postureFailed)
        }
        var current = try await folder.posture(of: device) ?? previous
        let settleDeadline = now() + min(timeout, 5)
        while now() < settleDeadline {
            // At least the iOS catalog's one-second reading window, so each pass reads the device afresh.
            try await sleep(.seconds(1))
            let next = try await folder.posture(of: device) ?? current
            if next == current { break }
            current = next
        }
        return current
    }

    /// Also true once the target's own panel is active, as opening to half-opened keeps the inner display.
    static func panelChanged(from before: UIScreenInfo?, to after: UIScreenInfo, target: Posture) -> Bool {
        guard let before else { return true }
        if let role = after.display?.id, role == (target == .closed ? DisplayRole.cover : DisplayRole.inner).rawValue { return true }
        return before.display?.id != after.display?.id || before.width != after.width || before.height != after.height
    }

    static func timeoutMessage(target: Posture, timeout: TimeInterval, platform: DevicePlatform, device: String, reads: PostureReads? = nil) -> String {
        let noun = platform == .ios ? "simulator" : DeviceID(rawValue: device, platform: .android).isPhysicalAndroidDevice ? "phone" : "emulator"
        let readings = reads.map { $0.sentence.isEmpty ? "" : $0.sentence + " " } ?? ""
        return "The \(noun) did not report \(target.rawValue) within \(DeviceSettingsReport.number(timeout)) s. \(readings)Check with `offsider posture --device \(device)`."
    }
}
