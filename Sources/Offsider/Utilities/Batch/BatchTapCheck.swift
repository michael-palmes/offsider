import Foundation
import OffsiderCore

/// A selector tap step's screen before the tap and whether it changed in the 500 ms after, judged as `--verify` judges a tree change.
@MainActor
struct TapCheck {
    /// The longest a check reads for after its tap; it never sends anything again.
    static let window: Duration = TransitionGuard.window
    /// Before each read, so the first sees what the tap drew.
    static let gap: Duration = BatchContext.drawGap

    /// One read as the check compares it: LogBox toasts left out, and what lies beneath a page unless the target is there.
    struct Compared {
        let tree: UITree
        let snapshot: AccessibilitySnapshot

        init(_ tree: UITree, keepingBeneath: Bool) {
            self.tree = tree
            let stripped = LiveText.withoutLogBoxToasts(tree).tree
            snapshot = AccessibilitySnapshot(tree: keepingBeneath ? stripped : LiveText.withoutBeneath(stripped))
        }
    }

    let target: UINode
    let before: Compared
    /// Keys that changed between the step's reads before the tap, with no input between, which every comparison leaves out.
    let volatile: Set<String>
    private let keepsBeneath: Bool
    private(set) var tappedAt: Date?
    /// Nil until a read could be compared with `before`.
    private(set) var changed: Bool?
    /// The read that showed the change.
    private(set) var after: (tree: UITree, readAt: Date)?

    /// `before` is the read the tap was resolved on; `earlier` the step's first read, when it was another.
    init(target: UINode, before: UITree, earlier: UITree? = nil) {
        self.target = target
        let beneath = ScreenStack.build(roots: before.roots, viewport: before.viewport).isBeneath(target, in: before.roots)
        let compared = Compared(before, keepingBeneath: beneath)
        let first = earlier.map { Compared($0, keepingBeneath: beneath).snapshot }
        keepsBeneath = beneath
        self.before = compared
        volatile = first.map { first in
            first.isKnown && compared.snapshot.isKnown ? ChangeDetector().volatileKeys(first, compared.snapshot) : []
        } ?? []
    }

    /// Reads `gap` apart until one differs from `before`, for at most `window` after the tap; a failed read says nothing.
    mutating func watch(environment: TreeCacheEnvironment, read: () async throws -> UITree) async throws {
        let start = environment.now()
        tappedAt = start
        let detector = ChangeDetector()
        var slept = Duration.zero
        while true {
            let elapsed = max(slept, .milliseconds(Int(max(0, environment.now().timeIntervalSince(start)) * 1000)))
            guard elapsed < Self.window else { return }
            let pause = min(Self.gap, Self.window - elapsed)
            try await environment.sleep(pause)
            slept += pause
            guard let tree = try? await read() else { continue }
            switch detector.compare(before.snapshot, Compared(tree, keepingBeneath: keepsBeneath).snapshot, ignoring: volatile) {
            case .changed:
                changed = true
                after = (tree, environment.now())
                return
            case .unchanged:
                changed = false
            case .unknown:
                break
            }
        }
    }
}

/// Selector tap steps that changed nothing, held while the screen stays as they left it, until a later tap on that screen changes it and so shows they missed.
@MainActor
struct TapMissLedger {
    struct Unchanged {
        let step: Int
        /// The step's line as its record shows it, selectors masked.
        let line: String
        let before: TapCheck.Compared
        let volatile: Set<String>
        let target: UINode
    }

    /// How far apart two keys of one keypad may be in size.
    static let likeTolerance = 4.0

    /// A control like `other`, as a keypad's keys are: the same role and about the same size; a checkbox and a submit button are not.
    static func isLike(_ node: UINode, _ other: UINode) -> Bool {
        guard node.role == other.role, let one = node.frame, let two = other.frame else { return false }
        return abs(one.width - two.width) <= likeTolerance && abs(one.height - two.height) <= likeTolerance
    }

    private(set) var pending: [Unchanged] = []

    /// Notes one tap step's check; returns the earlier steps its change shows missed, oldest first.
    mutating func note(step: Int, line: String, check: TapCheck) -> [Unchanged] {
        let detector = ChangeDetector()
        // A screen that moved on since an unchanged tap, by its late effect or another step, says nothing of that tap.
        pending.removeAll { held in
            detector.compare(held.before.snapshot, check.before.snapshot, ignoring: held.volatile.union(check.volatile)) != .unchanged
        }
        switch check.changed {
        case true?:
            let missed = pending.filter { TransitionGuard.shows(check.target, in: $0.before.tree.roots) && Self.isLike(check.target, $0.target) }
            pending.removeAll()
            return missed
        case false?:
            pending.append(Unchanged(step: step, line: line, before: check.before, volatile: check.volatile, target: check.target))
            return []
        case nil:
            return []
        }
    }

    /// The failure a later tap's change raises for the steps it shows missed.
    static func failure(_ missed: [Unchanged], provedBy step: Int) -> ErrorPayload {
        let numbers = missed.map { String($0.step) }
        let named = numbers.count == 1 ? "Step \(numbers[0])" : "Steps \(numbers.dropLast().joined(separator: ", ")) and \(numbers[numbers.count - 1])"
        let lines = missed.map(\.line).joined(separator: "; ")
        let subject = missed.count == 1 ? "step \(numbers[0])" : "they"
        return ErrorPayload(
            reason: .notVerified,
            message: "\(named) (\(lines)) changed nothing, but step \(step) on the same screen did, so \(subject) likely missed. Input was sent; the batch resent nothing.",
            hint: "Check the screen with describe-ui, then send what is missing. A tap meant to change nothing takes --no-settle.",
            dispatched: .yes
        )
    }
}

/// Every read a tap step took, oldest first, so its hold dates from the read that first showed the target.
@MainActor
final class BatchReadLog {
    private(set) var reads: [(tree: UITree, readAt: Date)] = []

    func add(_ read: (tree: UITree, readAt: Date)) {
        reads.append(read)
    }

    var first: UITree? { reads.first?.tree }

    /// When the latest unbroken run of reads showing `target` on screen began; nil when the latest read does not show it.
    func shownSince(_ target: UINode) -> Date? {
        var since: Date?
        for read in reads {
            since = TransitionGuard.shows(target, in: read.tree.roots) ? since ?? read.readAt : nil
        }
        return since
    }
}
