import Foundation

/// What the wait loop reads and how it passes time, injected so tests need no device and no real clock.
public struct WaitSources {
    public var tree: @MainActor () async throws -> UITree
    /// The region, or the whole screen, as the caller prepares it.
    public var fingerprint: @MainActor () async throws -> ImageFingerprint
    public var sleep: @MainActor (Duration) async throws -> Void
    public var now: @MainActor () -> TimeInterval
    /// Read once when an element condition is not met, on the last tree, to explain the miss; nil never reads.
    public var probe: (@MainActor (UITree) async -> PresentationFinding?)?
    /// Called once, the first time another app in front holds a wait up.
    public var onOtherApp: (@MainActor () -> Void)?
    /// Asks, at a selector wait's timeout and before a `--gone` passes, whether the app it began on stopped; nil never asks.
    public var appExit: AppExitCheck?
    /// The app before the wait, as the tree cache saw it, read only when the check runs; nil takes the wait's first read.
    public var appBefore: (@MainActor () async -> ShownApp?)?

    public init(
        tree: @escaping @MainActor () async throws -> UITree,
        fingerprint: @escaping @MainActor () async throws -> ImageFingerprint,
        sleep: @escaping @MainActor (Duration) async throws -> Void,
        now: @escaping @MainActor () -> TimeInterval,
        probe: (@MainActor (UITree) async -> PresentationFinding?)? = nil,
        onOtherApp: (@MainActor () -> Void)? = nil
    ) {
        self.tree = tree
        self.fingerprint = fingerprint
        self.sleep = sleep
        self.now = now
        self.probe = probe
        self.onOtherApp = onOtherApp
    }
}

/// One look for an element: the node only when exactly one candidate qualifies.
public enum ElementProbe: Equatable, Sendable {
    case present(UINode?)
    case absent(reason: String)
    /// Nothing that shows matched, but a mask hides text on the front page that could, so the miss proves nothing gone; `note` says to select by `--id`.
    case masked(note: String)
    /// Nothing matched while the LogBox inspector hides the app, so nothing can until it closes.
    case blocked(LogBoxBlock)
    /// The check would compare text Offsider never compares, such as a password field's, so it is refused whatever the text.
    case refused(SelectorRefusal)
}

/// A selector check refused before any compare, so it answers neither match nor no match.
public struct SelectorRefusal: OffsiderFailure, LocalizedError, Equatable, Sendable {
    public let failureMessage: String
    public let hint: String?

    public init(_ message: String, hint: String? = nil) {
        failureMessage = message
        self.hint = hint
    }

    public var reason: FailureReason { .secureFieldArgument }
    public var errorDescription: String? { failureMessage }
}

public enum SettleSource: String, CaseIterable, Sendable {
    case tree
    case screen
    case both
}

public enum RegionMode: Sendable {
    case changed
    case stable
}

/// What a selector that found nothing came closest to: a phrase for the failure line and the elements behind it.
public struct WaitNearMiss: Equatable, Sendable {
    public let summary: String
    public let candidates: [FailureCandidate]

    public init(summary: String, candidates: [FailureCandidate]) {
        self.summary = summary
        self.candidates = candidates
    }
}

extension ElementProbe {
    /// The reason a probe gives when nothing matched the selector at all.
    public static let notFound = "not found"

    private static let hiddenTextClause = "selectors never match hidden text"

    /// Said when a mask hides the field a selector reads on an element of the front page that could match by the hidden text's shape, so it tells nothing of the text.
    public static func maskedFieldNote(kind: String) -> String {
        let field = kind == "--value" ? "values" : "labels"
        return "A mask hides \(field) here that could match, and \(hiddenTextClause): select those by --id"
    }

    /// The reason for a `--gone` read a mask left unanswered.
    public static func notProvedGone(_ note: String) -> String {
        "not proved gone; \(note)"
    }

    /// How a probe ends the reason for a match a touch would not reach.
    public static let notReached = ", so a tap would not reach it"

    /// True for `notFound`, alone or with a note after it such as `; LogBox inspector open`.
    static func foundNothing(_ reason: String) -> Bool {
        reason == notFound || reason.hasPrefix(notFound + ";")
    }

    /// Why a `--gone` read proves nothing: a tree with no element under its roots, as after a crash or on a blank screen.
    public static let readEmpty = "the screen read empty"
    /// A read the source or the limits cut short, so an element missing from it may simply not have been reached.
    public static let readCut = "the read was cut"
}

extension WaitCondition {
    var looksForElements: Bool {
        switch self {
        case .element, .anyElement: true
        case .settled, .region, .duration, .toast: false
        }
    }

    /// A `--region --changed` wait compares with its first capture, however long another app was in front.
    var keepsBaseline: Bool {
        if case .region(.changed, _, _) = self { return true }
        return false
    }

    var explain: ((UITree) -> WaitNearMiss?)? {
        switch self {
        case .element(_, _, _, let explain, _), .anyElement(_, _, let explain, _): explain
        case .settled, .region, .duration, .toast: nil
        }
    }
}

public enum WaitCondition {
    /// `stableFor` is how long the element must stay present (or gone) across reads before the wait is met; `explain` reads the last tree once when a wait for it times out not found.
    /// With `holdsStill`, a present element is met only once two reads agree on its frame.
    case element(probe: (UITree) -> ElementProbe, gone: Bool, stableFor: TimeInterval = 0, explain: ((UITree) -> WaitNearMiss?)? = nil, holdsStill: Bool = false)
    /// Met when the first of several selectors, in order, is present; each entry names its selector for the report.
    case anyElement([(selector: WaitMatch, probe: (UITree) -> ElementProbe)], stableFor: TimeInterval = 0, explain: ((UITree) -> WaitNearMiss?)? = nil, holdsStill: Bool = false)
    /// With `ignoreValues`, label and value changes do not count; with `gate`, a pass waits for a recent input's effect; `leaveOut` does not count at all.
    /// With `drawHold`, a tree-only wait whose input changed the tree also waits for the pixels to hold still, for at most that long after the tree last changed.
    case settled(by: SettleSource, quiet: TimeInterval, ignoreValues: Bool = false, gate: SettleGate? = nil, leaveOut: SettleLeaveOut = .none, drawHold: TimeInterval? = nil)
    case region(mode: RegionMode, quiet: TimeInterval, threshold: Double)
    case duration(TimeInterval)
    /// Met when a read lists an Android toast whose whole text is `text`, as `--label` matches a label.
    case toast(text: String)
}

/// One selector of a `wait --any`, as the report names it: `by` is `id`, `label` or `value`.
public struct WaitMatch: Equatable, Sendable {
    public let by: String
    public let text: String
    /// Its place among the selectors, from 1.
    public let position: Int
    public let of: Int

    public init(by: String, text: String, position: Int, of: Int) {
        self.by = by
        self.text = text
        self.position = position
        self.of = of
    }
}

public struct WaitOutcome: Equatable, Sendable {
    public let met: Bool
    public let elapsed: TimeInterval
    /// Why it was met, or the last reason it was not.
    public let reason: String
    public let match: UINode?
    /// Which selector of a `wait --any` was met.
    public let matched: WaitMatch?
    /// For `--settled`: every change the tree showed was to text, which `--ignore-values` leaves out.
    public var onlyTextMoved = false
    /// For a selector that timed out not found: the closest elements on the last read.
    public var nearMiss: WaitNearMiss?
    /// For `--settled`: the part of the screen that kept moving, which `--ignore-id` or `--ignore-region` leaves out.
    public var movingPart: MovingPart?
    /// For `--settled`: all of what kept moving is off screen or beneath the page, so the pixels do not show it.
    public var movingUnseen = false
    /// For `--settled`: something kept moving and no flag leaves it out with anything left to wait for.
    public var movedPastFlags = false
    /// For `--gone`: what hides the element, when the app still holds it, such as `under button "Buy" (16, 790) 370x44`.
    public var goneBecause: String?
    /// For `--settled`: it passed on a tree of fewer than `WaitLoop.sparseNodes` elements, as a splash screen holds.
    public var sparse = false
    /// For `--gone`: the last read could not prove it gone, as a mask hides text on the front page an element could match it by.
    public var maskUnprovable = false

    public init(met: Bool, elapsed: TimeInterval, reason: String, match: UINode? = nil, matched: WaitMatch? = nil) {
        self.met = met
        self.elapsed = elapsed
        self.reason = reason
        self.match = match
        self.matched = matched
    }
}

/// Holds a `--settled` pass after an input until a read differs from the screen before it, `hold` passes, or `floor` with no screen from before.
public struct SettleGate: Equatable, Sendable {
    public static let hold: TimeInterval = 2
    public static let floor: TimeInterval = 1

    /// Seconds from the input to the start of the wait.
    public let sinceInput: TimeInterval
    /// The screen before the input, when a read of it was kept.
    public let before: AccessibilitySnapshot?

    /// Nil when the input is already older than the gate would hold.
    public init?(sinceInput: TimeInterval, before: UITree?) {
        let snapshot = before.map { AccessibilitySnapshot(tree: $0, native: false) }.flatMap { $0.isKnown ? $0 : nil }
        let limit = snapshot == nil ? Self.floor : Self.hold
        guard sinceInput < limit else { return nil }
        self.sinceInput = max(0, sinceInput)
        self.before = snapshot
    }

    /// How long after the input the gate opens by itself.
    public var limit: TimeInterval { before == nil ? Self.floor : Self.hold }

    /// True when `tree`, masked as the cache masks it, differs from the screen before the input, compared without native types; `leaveOut` counts on neither side.
    public func showsEffect(in tree: UITree, ignoreValues: Bool, leaveOut: SettleLeaveOut = .none) -> Bool {
        guard let before else { return false }
        let detector = ChangeDetector(options: .init(ignoredIdentifiers: leaveOut.detectorIDs, ignoreText: ignoreValues))
        let masked = tree.redacted(OutputMasks.current.base, scope: .cache)
        let now = AccessibilitySnapshot(tree: masked, native: false).leavingOut(leaveOut.regions)
        if case .changed = detector.compare(before.leavingOut(leaveOut.regions), now) {
            return true
        }
        return false
    }

    /// The gate for a record's last input; none without one, when it is old, or when its command read the screen after it (a verified input).
    public static func after(_ record: TreeCacheRecord?, now: Date) -> SettleGate? {
        guard let record, let input = record.lastInputAt else { return nil }
        let since = now.timeIntervalSince(input)
        switch record.treeRole {
        case .postAction?:
            return nil
        case .preAction?:
            return SettleGate(sinceInput: since, before: record.tree)
        case .read?, nil:
            return SettleGate(sinceInput: since, before: nil)
        }
    }
}

/// What a `--settled` wait does not count: elements by id and rectangles, each with everything under it.
public struct SettleLeaveOut: Equatable, Sendable {
    public var ids: Set<String>
    public var regions: [PointRegion]

    public init(ids: Set<String> = [], regions: [PointRegion] = []) {
        self.ids = ids
        self.regions = regions
    }

    public static let none = SettleLeaveOut()

    /// The flag to name when these leave nothing to watch.
    var flagName: String {
        ids.isEmpty ? "--ignore-region" : regions.isEmpty ? "--ignore-id" : "--ignore-id and --ignore-region"
    }

    /// As the detector's keys write them, with a UUID in an id reduced to `<uuid>`.
    var detectorIDs: Set<String> {
        Set(ids.compactMap(ChangeDetector.normalisedIdentifier))
    }
}

/// A wait that could never be met because every read it compared was unreadable.
public struct WaitUnreadableError: LocalizedError, CustomStringConvertible, Equatable, Sendable {
    public let message: String

    public var errorDescription: String? { message }
    public var description: String { message }

    /// A command to run next, such as `offsider doctor --device <id>`.
    public var hint: String?

    static let settledTree = WaitUnreadableError(
        message: "--settled could not read the accessibility tree: every read was empty or unreadable, so it cannot tell when the screen settles. Use --settle-by screen to compare screenshots instead."
    )

    static func goneEmpty(device: String) -> WaitUnreadableError {
        WaitUnreadableError(message: "Could not confirm gone: the screen read empty.", hint: "offsider doctor --device \(device)")
    }
}

/// A `--settled` wait whose flags leave nothing on the screen to watch, so a pass would prove nothing.
public struct WaitLeftNothingError: LocalizedError, CustomStringConvertible, Equatable, Sendable {
    public let flag: String

    public init(flag: String) {
        self.flag = flag
    }

    public var message: String { "\(flag) leaves nothing to watch. Use a smaller one." }
    public var errorDescription: String? { message }
    public var description: String { message }
}

@MainActor
public enum WaitLoop {
    /// Reads at least once; with `timeout` 0 exactly once. Transient read failures count as not yet met.
    public static func run(
        _ condition: WaitCondition,
        timeout: TimeInterval,
        interval: TimeInterval,
        sources: WaitSources
    ) async throws -> WaitOutcome {
        let start = sources.now()
        if case .duration(let seconds) = condition {
            try await sources.sleep(.milliseconds(Int((seconds * 1000).rounded())))
            return WaitOutcome(met: true, elapsed: sources.now() - start, reason: "waited")
        }

        let deadline = start + timeout
        var state = State()
        state.start = start
        state.deadline = deadline
        var lastReason = "not checked"
        var lastTransient: Error?
        var otherApp: Error?
        var succeededOnce = false
        var lastBlock: LogBoxBlock?
        var lastMasked = false
        let gone = if case .element(_, let isGone, _, _, _) = condition { isGone } else { false }

        while true {
            do {
                let step = try await evaluate(condition, state: &state, sources: sources)
                succeededOnce = true
                otherApp = nil
                if step.met {
                    if gone { try await checkApp(state, latest: state.lastTree, exiting: true, sources: sources) }
                    var outcome = WaitOutcome(met: true, elapsed: sources.now() - start, reason: step.reason, match: step.match, matched: step.matched)
                    outcome.goneBecause = state.goneBecause
                    outcome.sparse = state.sparse
                    return outcome
                }
                lastReason = step.reason
                lastMasked = step.masked
                lastBlock = try holdBlock(step.block, gone: gone, state: &state, sources: sources)
            } catch where error.isOtherAppInFront {
                if otherApp == nil, timeout > 0, !state.notedOtherApp {
                    state.notedOtherApp = true
                    sources.onOtherApp?()
                }
                otherApp = error
                state.forgetReads(keepingBaseline: condition.keepsBaseline, now: sources.now())
                lastBlock = nil
                lastMasked = false
                lastReason = error.localizedDescription
            } catch where error.isTransientFailure {
                state.metSince = nil
                state.metReads = 0
                state.stillFrame = nil
                state.blockedSince = nil
                state.blockedReads = 0
                lastBlock = nil
                state.missed = false
                otherApp = nil
                lastMasked = false
                lastTransient = error
                lastReason = error.localizedDescription
            }

            let remaining = deadline - sources.now()
            guard remaining >= 0.000_5 else { break }
            let gap = state.stillCheckDue ? Self.stillGap : interval
            state.stillCheckDue = false
            try await sources.sleep(.milliseconds(Int((min(gap, remaining) * 1000).rounded())))
        }

        if condition.looksForElements {
            // Another app in front was never read, so it says nothing about the app.
            try await checkApp(state, latest: otherApp == nil ? state.lastTree : nil, sources: sources)
        }
        if let otherApp {
            throw otherApp
        }
        if !succeededOnce, let lastTransient {
            throw lastTransient
        }
        if let lastBlock {
            throw WaitBlockedError(block: lastBlock, gone: gone)
        }
        if state.treeReads >= 2, !state.readableTree {
            throw WaitUnreadableError.settledTree
        }
        if gone, state.goneReads > 0, !state.goneReadable, let tree = state.lastTree {
            throw WaitUnreadableError.goneEmpty(device: tree.device)
        }
        let elapsed = sources.now() - start
        if condition.looksForElements, let probe = sources.probe, let tree = state.lastTree, let finding = await probe(tree) {
            lastReason = finding.explaining(lastReason)
        }
        var moving: MovingReport?
        if case .settled(_, _, let ignoreValues, _, let leaveOut, _) = condition, state.moves.count >= 2 {
            moving = ChangeDetector(options: .init(ignoredIdentifiers: leaveOut.detectorIDs, ignoreText: ignoreValues)).moving(state.moves)
        }
        var outcome = WaitOutcome(met: false, elapsed: elapsed, reason: moving.map { "\(lastReason); moving: \($0.named)" } ?? lastReason)
        outcome.onlyTextMoved = state.treeChanges > 0 && !state.structureMoved
        outcome.movingPart = moving?.part
        outcome.movingUnseen = moving?.unseen == true
        outcome.movedPastFlags = moving != nil && moving?.part == nil
        outcome.maskUnprovable = gone && lastMasked
        if state.missed, let tree = state.lastTree {
            outcome.nearMiss = condition.explain?(tree)
        }
        return outcome
    }

    /// A settled tree with fewer elements than this may still be loading.
    nonisolated public static let sparseNodes = 5

    /// "1.2 s" style: whole seconds without a fraction, others to one decimal.
    nonisolated public static func seconds(_ value: TimeInterval) -> String {
        let tenths = (value * 10).rounded() / 10
        if tenths == tenths.rounded() {
            return "\(Int(tenths)) s"
        }
        return unsafe String(format: "%.1f s", tenths)
    }

    private struct Step {
        let met: Bool
        let reason: String
        var match: UINode? = nil
        var matched: WaitMatch? = nil
        var block: LogBoxBlock? = nil
        /// A mask left this read unanswered.
        var masked = false
    }

    /// The previous read and when the current quiet window began.
    private struct State {
        var snapshot: AccessibilitySnapshot?
        var fingerprint: ImageFingerprint?
        var quietSince: TimeInterval?
        var reads = 0
        var treeReads = 0
        var readableTree = false
        /// What hides a `--gone` element on the latest read, when it is still in the tree.
        var goneBecause: String?
        /// When an element condition began to hold, and the reads since; a miss resets both.
        var metSince: TimeInterval?
        var metReads = 0
        var metSelector: WaitMatch?
        var start: TimeInterval = 0
        /// A settle gate's state: set once a read showed the input's effect.
        var gateOpen = false
        var treeChanges = 0
        var structureMoved = false
        /// When the tree last changed, and whether the gate's before read shows the input changed it.
        var treeChangedAt: TimeInterval?
        var inputChangedTree = false
        var deadline: TimeInterval = 0
        /// What reads saw move.
        var moves = MoveLog()
        var notedOtherApp = false
        /// When the LogBox inspector began to hide the app, and the reads since.
        var blockedSince: TimeInterval?
        var blockedReads = 0
        /// The last tree an element condition read, and whether a selector found nothing on it.
        var lastTree: UITree?
        var missed = false
        /// `--gone` reads, and whether any held an element under its roots.
        var goneReads = 0
        var goneReadable = false
        /// `--settled`: the latest tree held fewer than `sparseNodes` elements.
        var sparse = false
        /// The app the wait began on, from the tree cache or the first read.
        var firstApp: ShownApp?
        var appNoted = false
        /// `holdsStill`: the frame the last read found the element at, whether two reads ever disagreed, and whether the next read comes after `stillGap`.
        var stillFrame: UIFrame?
        var sawMotion = false
        var stillCheckDue = false

        @MainActor mutating func noteApp(_ tree: UITree, sources: WaitSources) {
            guard !appNoted, sources.appBefore == nil, let check = sources.appExit else { return }
            appNoted = true
            firstApp = check.app(in: tree)
        }

        /// Another app was in front, so what the earlier reads saw no longer counts; a `--changed` wait keeps its first capture.
        mutating func forgetReads(keepingBaseline: Bool, now: TimeInterval) {
            snapshot = nil
            if !keepingBaseline { fingerprint = nil }
            quietSince = nil
            treeChangedAt = now
            reads = 0
            metSince = nil
            metReads = 0
            blockedSince = nil
            blockedReads = 0
            missed = false
            stillFrame = nil
        }
    }

    /// How soon a wait that has just found its element reads again to see whether it holds still.
    nonisolated public static let stillGap: TimeInterval = 0.1
    nonisolated public static let stillChecking = "on screen; checking it holds still"
    nonisolated public static let stillMoving = "on screen but still moving"

    /// A slide moves the origin, the centre and the far corner; a frame that only grows or shrinks, such as a filling bar or ticking text, keeps one of them.
    nonisolated public static func heldStill(_ previous: UIFrame, _ current: UIFrame) -> Bool {
        ElementMotion.hasSettled(previous: previous.center, current: current.center)
            || ElementMotion.hasSettled(previous: UIPoint(x: previous.x, y: previous.y), current: UIPoint(x: current.x, y: current.y))
            || ElementMotion.hasSettled(
                previous: UIPoint(x: previous.x + previous.width, y: previous.y + previous.height),
                current: UIPoint(x: current.x + current.width, y: current.y + current.height)
            )
    }

    /// Holds a found element back until two reads agree on where it is; one read is enough with no time left and no movement seen, so `--timeout 0` still answers.
    private static func holdStill(_ step: Step, state: inout State, sources: WaitSources) -> Step {
        guard step.met else {
            state.stillFrame = nil
            return step
        }
        guard let frame = step.match?.frame else { return step }
        let previous = state.stillFrame
        state.stillFrame = frame
        if let previous, Self.heldStill(previous, frame) { return step }
        if previous != nil { state.sawMotion = true }
        guard sources.now() < state.deadline || state.sawMotion else { return step }
        state.stillCheckDue = true
        return Step(met: false, reason: previous == nil ? stillChecking : stillMoving)
    }

    private static func evaluate(_ condition: WaitCondition, state: inout State, sources: WaitSources) async throws -> Step {
        switch condition {
        case .toast(let text):
            let tree = try await sources.tree()
            state.lastTree = tree
            state.noteApp(tree, sources: sources)
            let toasts = tree.toasts ?? []
            // A toast counts when raised after the wait began, or so shortly before that it could still be on screen.
            let waitedMs = Int(((sources.now() - state.start) * 1000).rounded())
            let matching = toasts.filter { $0.matches(text) }
            if matching.contains(where: { $0.ageMs - waitedMs <= UIToast.onScreenMs }) { return Step(met: true, reason: "toast shown") }
            if let old = matching.last {
                return Step(met: false, reason: "the matching toast is \(old.ageMs / 1000) s old, from before the wait began")
            }
            // Counts only: another toast's text is never quoted here, so no mask is needed for the reason.
            return Step(met: false, reason: toasts.isEmpty ? "no toast yet" : "\(toasts.count) other toast\(toasts.count == 1 ? "" : "s"), none matching")

        case .element(let probe, let gone, let stableFor, _, let holdsStill):
            var step: Step
            let tree = try await sources.tree()
            state.lastTree = tree
            state.noteApp(tree, sources: sources)
            state.missed = false
            if gone {
                state.goneReads += 1
                guard tree.roots.contains(where: { !$0.children.isEmpty }) else {
                    state.goneBecause = nil
                    return dwell(Step(met: false, reason: ElementProbe.readEmpty), stableFor: stableFor, gone: gone, state: &state, sources: sources)
                }
                state.goneReadable = true
            }
            switch probe(tree) {
            case .present(let node):
                step = gone ? Step(met: false, reason: "still on screen") : Step(met: true, reason: "on screen", match: node)
            case .absent where gone && (tree.sourceTruncated || tree.truncated != nil):
                step = Step(met: false, reason: ElementProbe.readCut)
                state.goneBecause = nil
            case .absent(let reason):
                step = Step(met: gone, reason: reason)
                state.missed = ElementProbe.foundNothing(reason)
                state.goneBecause = gone && reason.hasSuffix(ElementProbe.notReached) ? String(reason.dropLast(ElementProbe.notReached.count)) : nil
            case .masked(let note):
                step = Step(met: false, reason: gone ? ElementProbe.notProvedGone(note) : "\(ElementProbe.notFound); \(note)", masked: true)
                state.missed = true
                state.goneBecause = nil
            case .blocked(let block):
                step = Step(met: false, reason: LogBoxBlock.reason, block: block)
            case .refused(let refusal):
                throw refusal
            }
            if holdsStill, !gone { step = holdStill(step, state: &state, sources: sources) }
            return dwell(step, stableFor: stableFor, gone: gone, state: &state, sources: sources)

        case .anyElement(let selectors, let stableFor, _, let holdsStill):
            let tree = try await sources.tree()
            state.lastTree = tree
            state.noteApp(tree, sources: sources)
            state.missed = false
            var reasons: [String] = []
            var blocks: [LogBoxBlock] = []
            var step = Step(met: false, reason: "")
            for selector in selectors {
                switch selector.probe(tree) {
                case .present(let node):
                    step = Step(met: true, reason: "on screen", match: node, matched: selector.selector)
                case .absent(let reason):
                    reasons.append("--\(selector.selector.by) '\(selector.selector.text)' \(reason)")
                    state.missed = state.missed || ElementProbe.foundNothing(reason)
                    continue
                case .masked(let note):
                    reasons.append("--\(selector.selector.by) '\(selector.selector.text)' \(ElementProbe.notFound); \(note)")
                    state.missed = true
                    continue
                case .blocked(let block):
                    blocks.append(block)
                    reasons.append("--\(selector.selector.by) '\(selector.selector.text)' \(LogBoxBlock.reason)")
                    continue
                case .refused(let refusal):
                    throw refusal
                }
                break
            }
            if !step.met {
                step = Step(met: false, reason: reasons.joined(separator: "; "))
                if blocks.count == selectors.count, let first = blocks.first {
                    step.block = LogBoxBlock(subject: blocks.map(\.subject).joined(separator: " or "), minimize: first.minimize)
                }
            } else if state.metSelector != step.matched {
                state.metSince = nil
                state.metReads = 0
                state.stillFrame = nil
            }
            state.metSelector = step.matched
            if holdsStill { step = holdStill(step, state: &state, sources: sources) }
            return dwell(step, stableFor: stableFor, gone: false, state: &state, sources: sources)

        case .settled(let source, let quiet, let ignoreValues, let gate, let leaveOut, let drawHold):
            var change: String?
            let detector = ChangeDetector(options: .init(ignoredIdentifiers: leaveOut.detectorIDs, ignoreText: ignoreValues))
            if source != .screen {
                let tree = try await sources.tree()
                let whole = AccessibilitySnapshot(tree: tree)
                let snapshot = whole.leavingOut(leaveOut.regions)
                state.treeReads += 1
                state.readableTree = state.readableTree || whole.isKnown
                state.sparse = whole.isKnown && holdsFewer(than: sparseNodes, tree)
                let coverage = whole.isKnown ? detector.coverage(snapshot) : (roots: true, elements: true)
                if !coverage.roots { throw WaitLeftNothingError(flag: leaveOut.flagName) }
                if !coverage.elements {
                    // A splash screen can hold only what is left out for a moment, so this reads again until the timeout.
                    change = "\(leaveOut.flagName) leaves nothing to watch on this screen"
                } else if let previous = state.snapshot {
                    switch detector.compare(previous, snapshot) {
                    case .unchanged: break
                    case .unknown: change = "accessibility tree not readable"
                    case .changed(let summary):
                        change = "tree still changing (\(summary))"
                        state.treeChanges += 1
                        state.treeChangedAt = sources.now()
                        if ChangeDetector(options: .init(ignoredIdentifiers: leaveOut.detectorIDs, ignoreText: true)).compare(previous, snapshot) != .unchanged {
                            state.structureMoved = true
                            detector.note(previous, snapshot, in: &state.moves)
                        }
                    }
                }
                if let gate, !state.gateOpen, gate.showsEffect(in: tree, ignoreValues: ignoreValues, leaveOut: leaveOut) {
                    state.gateOpen = true
                    state.inputChangedTree = true
                }
                state.snapshot = snapshot
            }
            // With no read from before the input, its effect may already have landed, so a tree that looks still proves nothing.
            let watchesDraw = source == .tree && drawHold != nil && (state.inputChangedTree || gate?.before == nil)
            var drawing = false
            if source != .tree {
                let fingerprint = try await sources.fingerprint()
                if change == nil, let previous = state.fingerprint, previous.changedTiles(comparedTo: fingerprint)?.isEmpty != true {
                    change = "screen still changing"
                }
                state.fingerprint = fingerprint
            } else if watchesDraw {
                // A frame taken while the tree moves proves nothing, and a capture is the slow part on a phone.
                let fingerprint = change == nil ? try await drawnFrame(sources) : nil
                if let fingerprint, let previous = state.fingerprint, previous.changedTiles(comparedTo: fingerprint)?.isEmpty != true {
                    drawing = true
                }
                state.fingerprint = fingerprint
            }
            if watchesDraw, change == nil, let drawHold {
                let now = sources.now()
                let treeQuietSince = state.treeChangedAt ?? state.start
                // Pixels never fail a tree wait: a chart or a caret never stops, so past the hold, or at the deadline, the tree alone decides.
                if now - treeQuietSince + 1e-9 >= drawHold || now + 1e-9 >= state.deadline {
                    state.quietSince = treeQuietSince
                } else if drawing {
                    change = "screen still drawing"
                }
            }
            let step = quietStep(change: change, quiet: quiet, met: "settled", state: &state, sources: sources)
            guard step.met, let gate, !state.gateOpen else { return step }
            let sinceInput = gate.sinceInput + sources.now() - state.start
            if sinceInput + 1e-9 >= gate.limit {
                state.gateOpen = true
                return step
            }
            return Step(met: false, reason: "waiting for the last input's effect (\(seconds(sinceInput)) of \(seconds(gate.limit)) since it)")

        case .region(let mode, let quiet, let threshold):
            let fingerprint = try await sources.fingerprint()
            switch mode {
            case .changed:
                guard let baseline = state.fingerprint else {
                    state.fingerprint = fingerprint
                    return Step(met: false, reason: "region unchanged")
                }
                guard let result = ScreenCompare.compare(baseline, fingerprint, threshold: threshold) else {
                    return Step(met: true, reason: "region changed size")
                }
                return result.outcome == .changed
                    ? Step(met: true, reason: result.summary)
                    : Step(met: false, reason: "region unchanged")
            case .stable:
                var change: String?
                if let previous = state.fingerprint,
                   ScreenCompare.compare(previous, fingerprint, threshold: threshold)?.outcome != .unchanged {
                    change = "region still changing"
                }
                state.fingerprint = fingerprint
                return quietStep(change: change, quiet: quiet, met: "region stable", state: &state, sources: sources)
            }

        case .duration:
            return Step(met: true, reason: "waited")
        }
    }

    /// Whether `tree` holds fewer than `limit` elements, walking no further once it knows.
    nonisolated static func holdsFewer(than limit: Int, _ tree: UITree) -> Bool {
        var left = limit
        func walk(_ node: UINode) -> Bool {
            left -= 1
            return left > 0 && node.children.allSatisfy(walk)
        }
        return tree.roots.allSatisfy(walk)
    }

    /// Throws when the app the wait began on stopped; see `AppExitCheck`.
    private static func checkApp(_ state: State, latest: UITree?, exiting: Bool = false, sources: WaitSources) async throws {
        guard let check = sources.appExit else { return }
        let first = if let before = sources.appBefore { await before() } else { state.firstApp }
        try await check.check(first, latest: latest, exiting: exiting)
    }

    /// One frame for the draw hold; nil when it cannot be read, since pixels never fail a tree wait. Another app in front still counts as that.
    private static func drawnFrame(_ sources: WaitSources) async throws -> ImageFingerprint? {
        do {
            return try await sources.fingerprint()
        } catch where !error.isOtherAppInFront {
            return nil
        }
    }

    /// Throws once the LogBox inspector has hidden the app for `WaitBlockedError.grace` over two reads or more; the step's block otherwise.
    private static func holdBlock(_ block: LogBoxBlock?, gone: Bool, state: inout State, sources: WaitSources) throws -> LogBoxBlock? {
        guard let block else {
            state.blockedSince = nil
            state.blockedReads = 0
            return nil
        }
        let now = sources.now()
        let since = state.blockedSince ?? now
        state.blockedSince = since
        state.blockedReads += 1
        if state.blockedReads >= 2, now - since + 1e-9 >= WaitBlockedError.grace {
            throw WaitBlockedError(block: block, gone: gone)
        }
        return block
    }

    /// Holds a met step back until it has held on every read for `stableFor`, over two reads or more.
    private static func dwell(_ step: Step, stableFor: TimeInterval, gone: Bool, state: inout State, sources: WaitSources) -> Step {
        guard step.met else {
            state.metSince = nil
            state.metReads = 0
            return step
        }
        guard stableFor > 0 else { return step }
        let now = sources.now()
        let since = state.metSince ?? now
        state.metSince = since
        state.metReads += 1
        let heldFor = now - since
        let place = gone ? "gone" : "on screen"
        if state.metReads >= 2, heldFor + 1e-9 >= stableFor {
            let hidden = state.goneBecause.map { ": \($0)" } ?? ""
            return Step(met: true, reason: "\(place) for \(seconds(heldFor))\(hidden)", match: step.match, matched: step.matched)
        }
        return Step(met: false, reason: "\(place) for \(seconds(heldFor)) of \(seconds(stableFor))")
    }

    /// Met once two reads exist and nothing has changed for `quiet`; a change restarts the window.
    private static func quietStep(change: String?, quiet: TimeInterval, met: String, state: inout State, sources: WaitSources) -> Step {
        state.reads += 1
        let now = sources.now()
        if change != nil || state.quietSince == nil {
            state.quietSince = now
        }
        if let change {
            return Step(met: false, reason: change)
        }
        let quietFor = now - (state.quietSince ?? now)
        if state.reads >= 2, quietFor + 1e-9 >= quiet {
            return Step(met: true, reason: met)
        }
        return Step(met: false, reason: "quiet for \(seconds(quietFor)) of \(seconds(quiet))")
    }
}
