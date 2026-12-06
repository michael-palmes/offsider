import ArgumentParser
import Foundation
import OffsiderCore

struct Keyboard: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hide the on-screen keyboard and say whether it went away.",
        discussion: """
        `hide` sends only the keyboard's own way out: on iOS its hide key (an iPad has one) or Done in the bar on top \
        of the keys, on Android Back while docked keys are up. It never presses Return, whatever it reads (done, \
        search, go, send, next), which can submit a form. After each try it reads the screen for up to 1.5 s and \
        reports `hidden` and what worked; with no keyboard up it reports `absent` and sends nothing. On an iOS \
        simulator, a keyboard with no way out of its own (an iPhone's plain keys), or one still up after it, gets up \
        to three taps on empty space instead, each spot hit-tested first so the tap lands on no control, field, text \
        or row, and a note on stderr says so; not while a sheet or page lies over another screen, as its backdrop \
        reads as empty space. Exit 1 (state_not_reached) when the keyboard has no way out it can \
        safely use, or stays up, listing what was tried.

        --tap-outside also tries up to three taps on empty space clear of the keys and of every text field, as \
        `login` does (hit-tested on a simulator), then on iOS one slow drag up on the form or list, which may scroll \
        it. Leave it off over a sheet or dialog that closes when its backdrop is tapped.

        Examples:
          offsider keyboard hide --device DEVICE_ID
          offsider keyboard hide --tap-outside --json --device DEVICE_ID
        """
    )

    enum Action: String, ExpressibleByArgument, CaseIterable {
        case hide
    }

    @Argument(help: "hide.")
    var action: Action

    @Flag(name: .customLong("tap-outside"), help: "When the keyboard's own way out is missing or fails, tap empty space up to three times, then drag up once on iOS.")
    var tapOutside = false

    @OptionGroup
    var jsonOption: InputJSONOption

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    /// How long the keys may take to slide away, by the clock and whatever a read costs, and the pause between reads.
    static let settle: TimeInterval = 1.5
    static let poll: Duration = .milliseconds(250)

    func run() async throws {
        try await InputOutput.reporting(command: "keyboard", target: "hide", json: jsonOption.json) { details in
            let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger())
            await appOption.apply(to: route)
            try await route.backend.prepare()
            _ = try await route.backend.requireBootedDevice(route.device)
            let outcome = try await Self.hide(
                tapOutside: tapOutside, device: deviceOption.id,
                read: { try await route.backend.accessibilityTree(for: route.device) },
                ownWayOut: { tree in try await LoginCommand.hideKeyboard(in: tree, on: route) },
                tap: { point, tree in
                    let physical = try await route.backend.deviceCoordinates(for: [(x: point.x, y: point.y)], tree: tree, on: route.device)[0]
                    try await route.backend.performTracked(.tapAt(x: physical.x, y: physical.y), on: route.device)
                },
                drag: { path, tree in
                    let physical = try await route.backend.deviceCoordinates(for: [(x: path.start.x, y: path.start.y), (x: path.end.x, y: path.end.y)], tree: tree, on: route.device)
                    try await route.backend.performTracked(try Self.dragEvent(from: physical[0], to: physical[1]), on: route.device)
                },
                lands: Self.landing(on: route),
                details: details
            )
            switch outcome {
            case .absent:
                Console.current.show(InputPersonView.receipt("No keyboard is up", agent: "No keyboard is up; nothing sent\n"))
            case .hidden(let worked, let earlier):
                let line = KeyboardHide.hidden(by: worked, after: earlier)
                Console.current.show(InputPersonView.receipt("Keyboard hidden", aside: worked.done, details: worked.scrolled.map { [$0] } ?? [], agent: "Keyboard hidden: \(line)\n"))
            }
        }
    }

    enum Outcome: Equatable {
        case absent
        /// Gone after `worked`, the last of the tries.
        case hidden(KeyboardHide.Attempt, after: [KeyboardHide.Attempt])
    }

    /// The drag's pace: as slow as `drag`'s default, then still before the lift, so a list stops rather than flings.
    static let dragDuration: TimeInterval = 0.6
    static let dragHoldEnd: TimeInterval = 0.2

    static func dragEvent(from start: (x: Double, y: Double), to end: (x: Double, y: Double)) throws -> InputEvent {
        try InputEvent.compositeDrag(
            from: start, to: end, duration: dragDuration, steps: Drag.defaultSteps,
            initialHold: Double(Drag.defaultHoldMilliseconds) / 1000, finalHold: dragHoldEnd, settling: true
        )
    }

    /// How many empty spots a hide hit-tests at most before it gives up on tapping.
    static let pointChecks = 8

    /// Where the device can hit-test (a simulator), whether a tap at a point lands on nothing the app acts on; nil elsewhere.
    @MainActor
    static func landing(on route: DeviceRouter.Route) -> ((UIPoint, UIFrame?) async -> Bool)? {
        guard route.device.platform == .ios, !route.device.isPhysicalIOSDevice, let hitter = route.backend as? any PointHitTesting else { return nil }
        let device = route.device
        return { point, viewport in KeyboardHide.landsOnNothing((try? await hitter.hitTest(at: point, on: device)) ?? nil, viewport: viewport) }
    }

    /// The keyboard's own way out, then taps on empty space and with `tapOutside` a drag, reading after each until the keyboard is gone.
    /// `lands` hit-tests each empty spot before a tap; with it, an iOS keyboard with no way out of its own falls back to those taps without `tapOutside`.
    @MainActor
    static func hide(
        tapOutside: Bool,
        device: String,
        read: () async throws -> UITree,
        ownWayOut: (UITree) async throws -> Void,
        tap: (UIPoint, UITree) async throws -> Void,
        drag: (KeyboardHide.Drag, UITree) async throws -> Void,
        lands: ((UIPoint, UIFrame?) async -> Bool)? = nil,
        details: InputDetails = InputDetails(),
        clock: PollClock = .live
    ) async throws -> Outcome {
        var tree = try await read()
        let step = KeyboardHide.step(in: tree)
        if step == .absent {
            details.value = "absent"
            return .absent
        }
        func settled() async throws -> UITree {
            let deadline = clock.now() + settle
            while true {
                let next = try await read()
                if !KeyboardHide.isUp(next) || clock.now() >= deadline { return next }
                try await clock.sleep(poll)
            }
        }
        var tried: [KeyboardHide.Attempt] = []
        func attempt(_ way: KeyboardHide.Attempt, _ send: () async throws -> Void) async throws -> Outcome? {
            tried.append(way)
            details.tried.append(way.name)
            try await send()
            tree = try await settled()
            guard !KeyboardHide.isUp(tree) else { return nil }
            details.value = "hidden"
            details.worked = way.name
            return .hidden(way, after: Array(tried.dropLast()))
        }
        var avoided: [UIPoint] = []
        if let own = KeyboardHide.attempt(for: step, in: tree) {
            if case .control(let point) = step { avoided.append(point) }
            if let hidden = try await attempt(own, { try await ownWayOut(tree) }) { return hidden }
        }
        // A backdrop around a sheet reads as empty space, and a tap there closes the sheet.
        let fallsBack = !tapOutside && lands != nil && tree.platform == .ios && ScreenStack.build(roots: tree.roots, viewport: tree.viewport).beneath.isEmpty
        let more = tree.platform == .android ? "empty space" : "empty space and a drag"
        let tryHint = "offsider keyboard hide --tap-outside\(CommandScope.current.appArgument(device: device)) --device \(device)"
        guard tapOutside || fallsBack else {
            throw CLIError(
                errorDescription: tried.isEmpty
                    ? "This keyboard has no hide key or Done bar, so nothing was sent. Pass --tap-outside to try \(more), or close it in the app."
                    : "The keyboard is still up after \(KeyboardHide.list(tried)). Pass --tap-outside to try \(more), or close it in the app.",
                reason: .stateNotReached, hint: tryHint
            )
        }
        let ownFailed = !tried.isEmpty
        var taps = 0
        var checked = 0
        while taps < KeyboardDismiss.attempts, checked < Self.pointChecks, let point = KeyboardHide.outsidePoint(in: tree, tried: avoided) {
            avoided.append(point)
            checked += 1
            if let lands, !(await lands(point, tree.viewport)) { continue }
            taps += 1
            if fallsBack, taps == 1 {
                Console.current.notice(.note(ownFailed
                    ? "The keyboard's own way out did not close it, so Offsider tapped empty space."
                    : "This keyboard has no hide key, so Offsider tapped empty space."))
            }
            if let hidden = try await attempt(.tap, { try await tap(point, tree) }) { return hidden }
        }
        if fallsBack {
            throw CLIError(
                errorDescription: taps == 0
                    ? (ownFailed
                        ? "The keyboard is still up after \(KeyboardHide.list(tried)), and no empty space clear of every control was found to tap. Pass --tap-outside to also try a drag, or close it in the app."
                        : "This keyboard has no hide key or Done bar, and no empty space clear of every control was found, so nothing was sent. Pass --tap-outside to also try a drag, or close it in the app.")
                    : "The keyboard is still up after \(KeyboardHide.list(tried)). Pass --tap-outside to also try a drag, or close it in the app.",
                reason: .stateNotReached, hint: tryHint
            )
        }
        if let path = KeyboardHide.drag(in: tree) {
            if let hidden = try await attempt(.drag(path.surface), { try await drag(path, tree) }) { return hidden }
        }
        throw CLIError(
            errorDescription: tried.isEmpty
                ? "Nothing was sent: this keyboard has no hide key or Done bar, and no empty space or list clear of the keys and fields. Close it in the app."
                : "The keyboard is still up after \(KeyboardHide.list(tried)). Close it in the app.",
            reason: .stateNotReached, hint: CommandScope.current.describeHint(device: device)
        )
    }
}
