import ArgumentParser
import Foundation
import OffsiderCore

enum AXCachePolicy: String, CaseIterable, ExpressibleByArgument {
    /// Reuses the latest tree until a step sends input or sleeps.
    case perBatch
    case perStep
    /// An alias of `perStep`, kept for existing scripts.
    case none
}

enum TypeSubmissionMode: String, CaseIterable, ExpressibleByArgument {
    case chunked
    case composite
}

@MainActor
final class BatchContext {
    let backend: any DeviceBackend
    let device: DeviceID
    let axCachePolicy: AXCachePolicy
    let typeSubmissionMode: TypeSubmissionMode
    let typeChunkSize: Int
    let tapStyle: TapStyle
    let waitTimeout: TimeInterval
    let pollInterval: TimeInterval
    /// Armed for the batch's setup, then around each wait and assert step as the standalone commands arm it.
    let watchdog: DeviceWatchdog
    /// `batch --mask-secure` or `--no-mask-secure`; nil leaves each screenshot step to its own flag, the environment and the default.
    let maskSecure: Bool?
    /// `batch --no-settle`: tap steps skip the transition guard and read steps the draw gap.
    let noSettle: Bool
    /// The device's cached record from before the batch, for the guard and the draw gap until a step sends input.
    let cachedRecord: TreeCacheRecord?

    private var cachedTree: UITree?
    private var cachedTreeAt: Date?
    /// True while the cached tree is a tap's change read, which may show a screen still moving.
    private var cachedFromCheck = false
    /// The latest tree any step read, kept when the cache is dropped so the guard can compare against it; a tap's change check never sets it.
    private var lastTree: UITree?
    private var lastTreeAt: Date?
    private var lastInputAt: Date?
    /// The latest selector tap step's change check, for the step to report.
    private var tapCheck: TapCheck?
    /// Selector tap steps that changed nothing, until a later tap proves they missed or the screen moves on.
    var misses = TapMissLedger()
    /// A step's `--screenshot-on-fail` captured, so no later step captures again.
    var failureScreenshotTaken = false
    /// That capture went to the private `captures/` folder, which deletes files over a day old.
    var failureScreenshotKeptOneDay = false

    init(
        backend: any DeviceBackend,
        device: DeviceID,
        axCachePolicy: AXCachePolicy,
        typeSubmissionMode: TypeSubmissionMode,
        typeChunkSize: Int,
        tapStyle: TapStyle = .automatic,
        waitTimeout: TimeInterval = 0,
        pollInterval: TimeInterval = 0.25,
        watchdog: DeviceWatchdog = DeviceWatchdog(),
        maskSecure: Bool? = nil,
        noSettle: Bool = false,
        cachedRecord: TreeCacheRecord? = nil
    ) {
        self.backend = backend
        self.device = device
        self.axCachePolicy = axCachePolicy
        self.typeSubmissionMode = typeSubmissionMode
        self.typeChunkSize = typeChunkSize
        self.tapStyle = tapStyle
        self.waitTimeout = waitTimeout
        self.pollInterval = pollInterval
        self.watchdog = watchdog
        self.maskSecure = maskSecure
        self.noSettle = noSettle
        self.cachedRecord = cachedRecord
    }

    func accessibilityTree(forceRefresh: Bool = false) async throws -> UITree {
        try await timedTree(forceRefresh: forceRefresh).tree
    }

    /// The tree and when it was read, which for a cached tree is when its read ended.
    func timedTree(forceRefresh: Bool = false) async throws -> (tree: UITree, readAt: Date) {
        if axCachePolicy == .perBatch, !forceRefresh, let cachedTree {
            let readAt = cachedTreeAt ?? TreeCacheEnvironment.current.now()
            lastTree = cachedTree
            lastTreeAt = readAt
            return (cachedTree, readAt)
        }
        let tree = try await backend.accessibilityTree(for: device)
        let readAt = TreeCacheEnvironment.current.now()
        if axCachePolicy == .perBatch { cache(tree, readAt: readAt) }
        lastTree = tree
        lastTreeAt = readAt
        return (tree, readAt)
    }

    private func cache(_ tree: UITree, readAt: Date, fromCheck: Bool = false) {
        // Only describe-ui and screenshot may read under a system window, so no later step gets this tree from the cache.
        cachedTree = tree.systemWindow == nil ? tree : nil
        cachedTreeAt = readAt
        cachedFromCheck = fromCheck
    }

    /// A screenshot's mask tree: never a tap's change read, so its frames describe the pixels about to be captured.
    func maskTree() async throws -> UITree {
        try await accessibilityTree(forceRefresh: cachedFromCheck)
    }

    /// Reads for one polling step: the first read may reuse the cache, later reads are fresh and become the cache.
    func pollingTreeSource() -> Wait.TreeSource {
        let source = timedTreeSource()
        return { try await source().tree }
    }

    func timedTreeSource() -> @MainActor () async throws -> (tree: UITree, readAt: Date) {
        var isFirstFetch = true
        return { [self] in
            let forceRefresh = !isFirstFetch
            isFirstFetch = false
            return try await timedTree(forceRefresh: forceRefresh)
        }
    }

    /// Waits out the rest of `drawGap` after the last input, a step's or else the command's before the batch, so a read sees what it drew; `--no-settle` reads at once.
    func awaitInputDrawn() async throws {
        guard !noSettle, let lastInputAt = lastInputAt ?? cachedRecord?.lastInputAt else { return }
        let environment = TreeCacheEnvironment.current
        let elapsed = max(0, environment.now().timeIntervalSince(lastInputAt))
        let remaining = TransitionGuard.seconds(Self.drawGap) - elapsed
        guard remaining > 0 else { return }
        try await Timings.measure("draw-gap") {
            try await environment.sleep(.milliseconds(Int((remaining * 1000).rounded(.up))))
        }
    }

    /// How long a read step gives an earlier input to reach the screen: over three times the slowest draw measured on an emulator.
    static let drawGap: Duration = .milliseconds(100)

    /// Drops the cached tree; a step that sent input or slept may have changed the screen.
    func invalidateTree(sentInput: Bool = false) {
        cachedTree = nil
        if sentInput {
            lastInputAt = TreeCacheEnvironment.current.now()
        }
    }

    /// After a step that may have changed the screen: a tap whose check read after it keeps that read's input time and, in `perBatch`, the read that showed its change.
    func endInputStep(sentInput: Bool) {
        guard let check = tapCheck, let tappedAt = check.tappedAt else {
            invalidateTree(sentInput: sentInput)
            return
        }
        cachedTree = nil
        lastInputAt = tappedAt
        if axCachePolicy == .perBatch, check.changed == true, let shown = check.after {
            cache(shown.tree, readAt: shown.readAt, fromCheck: true)
        }
    }

    /// Runs a selector tap step's change check, unless `--no-settle` turns it off.
    func checkTap(_ check: TapCheck, stepOptedOut: Bool) async throws {
        guard !noSettle, !stepOptedOut, DispatchTracker.current.state == .yes else { return }
        var check = check
        try await Timings.measure("change-check") {
            try await check.watch(environment: TreeCacheEnvironment.current) { try await backend.accessibilityTree(for: device) }
        }
        tapCheck = check
    }

    /// The change check the step that just ran made, if any.
    func takeTapCheck() -> TapCheck? {
        defer { tapCheck = nil }
        return tapCheck
    }

    /// What a tap step's target must show on already to act at once: this batch's latest earlier read, else the record from before it; nil roots (none, or a cut read) show nothing.
    func holdBaseline(stepOptedOut: Bool) -> HoldBaseline? {
        guard !noSettle, !stepOptedOut else { return nil }
        if let lastTree { return HoldBaseline(roots: lastTree.sourceTruncated ? nil : lastTree.roots) }
        return HoldBaseline(roots: cachedRecord.flatMap { $0.truncated ? nil : $0.roots })
    }

    struct HoldBaseline {
        let roots: [UINode]?
    }

    /// A step's `--app` stays for later steps, as for later commands; trees read for another app are dropped.
    func applyApp(of step: Any) {
        guard let option = (step as? AppTargeting)?.appOption, option.apply(to: route) else { return }
        cachedTree = nil
        lastTree = nil
    }

    /// The guard's baseline: this batch's latest tree, with its last input or else the disk record's.
    /// How long a step's refused cover is read again, as a page the last input left can stay in the tree over its successor.
    func coverSettle(stepOptedOut: Bool) -> TimeInterval {
        noSettle || stepOptedOut ? 0 : TapCover.coverSettle(lastInput: lastInputAt ?? cachedRecord?.lastInputAt)
    }

    func settlePolicy(stepOptedOut: Bool) -> SettlePolicy {
        guard !noSettle, !stepOptedOut else { return .off }
        guard let lastTree else { return .guarded(record: lastInputAt == nil ? cachedRecord : record(lastInputAt: lastInputAt, tree: nil)) }
        if let lastInputAt {
            return .guarded(record: record(lastInputAt: lastInputAt, tree: lastTree))
        }
        if let cachedRecord {
            return .guarded(record: record(lastInputAt: cachedRecord.lastInputAt, tree: lastTree))
        }
        return .guarded(record: record(lastInputAt: TreeCacheEnvironment.current.now(), tree: lastTree))
    }

    private func record(lastInputAt: Date?, tree: UITree?) -> TreeCacheRecord {
        TreeCacheRecord(
            platform: device.platform,
            device: device.rawValue,
            command: "batch",
            writtenAt: TreeCacheEnvironment.current.now(),
            treeReadAt: tree == nil ? nil : lastTreeAt,
            lastInputAt: lastInputAt,
            treeRole: tree == nil ? nil : .read,
            appFrame: tree?.applicationFrame,
            roots: tree?.roots
        )
    }
}

