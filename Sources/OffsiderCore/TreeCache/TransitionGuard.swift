import Foundation

public enum TransitionDecision: Equatable, Sendable {
    public enum Reason: String, Sendable {
        /// The last input was 500 ms or more ago, or there was none, and the target did not come up in the last 500 ms.
        case noRecentInput
        /// The target sits within 1 pt of where the cached tree had it.
        case sameFrame
        /// Two agreeing reads already showed the target at rest.
        case alreadySettled
        /// `--no-settle`.
        case optedOut
    }

    case actNow(Reason)
    /// Wait this long, read once more and resolve again.
    case recheck(after: Duration)
    /// A batch tap's target its baseline did not show: wait out the rest of 500 ms since the read that first showed it, read once more and resolve again.
    case hold(after: Duration)

    /// How long to wait before the read that resolves again; nil to act at once.
    public var delay: Duration? {
        switch self {
        case .actNow: nil
        case .recheck(let delay), .hold(let delay): delay
        }
    }
}

/// Whether a selector's target may still be moving from an earlier input, judged from the cached tree.
public enum TransitionGuard {
    public static let window: Duration = .milliseconds(500)
    public static let noRecordGap: Duration = .milliseconds(150)
    /// How long a target missing from the settled read gets before one last read.
    public static let goneGap: Duration = .milliseconds(150)
    public static let frameTolerance = 1.0
    /// After the recheck, how long apart reads go while the target still moves, and for how long in all.
    public static let movingGap: Duration = .milliseconds(100)
    public static let movingLimit: Duration = .milliseconds(1500)

    /// A clock that stepped back counts as no time passed; a keyboard that came or went since the cached read voids the same frame, as the layout may not have moved yet.
    public static func decide(target: UINode, record: TreeCacheRecord?, now: Date, keyboardShowing: @autoclosure () -> Bool = false) -> TransitionDecision {
        guard let record else {
            return .recheck(after: noRecordGap)
        }
        let windowSeconds = seconds(window)
        guard let lastInput = record.lastInputAt, max(0, now.timeIntervalSince(lastInput)) < windowSeconds else {
            return appeared(target, since: record, now: now) ?? .actNow(.noRecentInput)
        }
        let elapsed = max(0, now.timeIntervalSince(lastInput))
        if let roots = record.roots, hasSameFrame(target, in: roots),
           keyboardShowing() == record.tree.map(TextFocus.hasKeyboard) {
            return .actNow(.sameFrame)
        }
        return .recheck(after: .milliseconds(Int(((windowSeconds - elapsed) * 1000).rounded())))
    }

    /// A target a whole cached read under 500 ms ago lacked came up since, in a window that may still slide in with its frames already final.
    static func appeared(_ target: UINode, since record: TreeCacheRecord, now: Date) -> TransitionDecision? {
        guard let roots = record.roots, !record.truncated, let readAt = record.treeReadAt else { return nil }
        let since = max(0, now.timeIntervalSince(readAt))
        let windowSeconds = seconds(window)
        guard since < windowSeconds, !roots.contains(where: { $0.flattened().contains { NodeIdentity.isGuardMatch($0, target) } }) else { return nil }
        return .recheck(after: .milliseconds(Int(((windowSeconds - since) * 1000).rounded())))
    }

    /// In a batch, a target `baseline` did not show (nil, as for a missing or cut read, shows nothing) waits until 500 ms after `shownAt`, the read that first showed it.
    public static func held(_ target: UINode, baseline: [UINode]?, shownAt: Date?, now: Date) -> TransitionDecision? {
        guard let shownAt, !(baseline.map { shows(target, in: $0) } ?? false) else { return nil }
        let since = max(0, now.timeIntervalSince(shownAt))
        let windowSeconds = seconds(window)
        guard since < windowSeconds else { return nil }
        return .hold(after: .milliseconds(Int(((windowSeconds - since) * 1000).rounded())))
    }

    /// The one that waits longer, the hold on a tie, so the read after it settles both.
    public static func longer(_ decision: TransitionDecision, _ hold: TransitionDecision?) -> TransitionDecision {
        guard let hold, let held = hold.delay else { return decision }
        guard let waited = decision.delay, waited > held else { return hold }
        return decision
    }

    /// Whether `roots` list `target` on screen, or anywhere when they have no viewport.
    public static func shows(_ target: UINode, in roots: [UINode]) -> Bool {
        let viewport = UITree.viewport(in: roots)
        return roots.contains { root in
            root.flattened().contains { node in
                guard NodeIdentity.isGuardMatch(node, target) else { return false }
                guard let viewport else { return true }
                return node.frame?.isVisible(in: viewport) == true
            }
        }
    }

    /// How long after the first read a target with no recent input is read again; the read's own time makes the two about 100 ms apart.
    public static let stillGap: Duration = .milliseconds(50)

    /// With no recent input, a target the cached read showed at the same frame is at rest; any other is read once more after `stillGap`, so one still sliding in waits.
    public static func confirmingStill(_ decision: TransitionDecision, target: UINode, record: TreeCacheRecord?) -> TransitionDecision {
        guard decision == .actNow(.noRecentInput) else { return decision }
        if let roots = record?.roots, hasSameFrame(target, in: roots) { return decision }
        return .recheck(after: stillGap)
    }

    public static let pixelGap: Duration = .milliseconds(33)

    /// No read since an input under 1.5 s ago listed the target, so it may have come up with that input and still be sliding in.
    public static func unproven(_ target: UINode, since record: TreeCacheRecord, now: Date) -> Bool {
        guard let lastInput = record.lastInputAt, max(0, now.timeIntervalSince(lastInput)) < seconds(movingLimit) else { return false }
        guard let readAt = record.treeReadAt, readAt >= lastInput, let roots = record.roots else { return true }
        return !roots.contains { $0.flattened().contains { NodeIdentity.isGuardMatch($0, target) } }
    }

    /// Samples the target's pixels `gap` apart until two in a row match, for at most `limit`; false when they never did or could not be read.
    @MainActor
    public static func pixelsStill(
        gap: Duration = pixelGap, limit: Duration = window, elapsed: () -> Duration, sleep: (Duration) async throws -> Void, sample: () -> ImageFingerprint?
    ) async throws -> Bool {
        guard var last = sample() else { return false }
        while elapsed() < limit {
            try await sleep(gap)
            guard let next = sample() else { return false }
            if next.changedTiles(comparedTo: last)?.isEmpty == true { return true }
            last = next
        }
        return false
    }

    static func hasSameFrame(_ target: UINode, in roots: [UINode]) -> Bool {
        guard let frame = target.frame else { return false }
        return roots.contains { root in
            root.flattened().contains { node in
                guard NodeIdentity.isGuardMatch(node, target), let old = node.frame else { return false }
                return abs(old.x - frame.x) <= frameTolerance && abs(old.y - frame.y) <= frameTolerance
                    && abs(old.width - frame.width) <= frameTolerance && abs(old.height - frame.height) <= frameTolerance
            }
        }
    }

    public static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
