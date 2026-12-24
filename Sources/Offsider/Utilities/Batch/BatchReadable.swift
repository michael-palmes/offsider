import ArgumentParser
import Foundation
import OffsiderCore

/// What a read step leaves behind: its record detail, its human output, and whether its condition was not met.
struct BatchReadResult {
    var detail: BatchStepRecord.Detail
    /// Printed to stdout without `batch --json`; dropped with it, since the record carries the same data.
    var output: String?
    /// A status line: stdout without `batch --json`, stderr with it.
    var note: String?
    /// Why the condition was not met; the step then fails with exit 5, or 64 when a mask left a `--gone` unproved.
    var unmet: String?
    var unmetReason = FailureReason.conditionNotMet

    init(detail: BatchStepRecord.Detail, output: String? = nil, note: String? = nil, unmet: String? = nil) {
        self.detail = detail
        self.output = output
        self.note = note
        self.unmet = unmet
    }

    init(_ outcome: WaitOutcome, success: String, failure: String) {
        self.init(detail: .wait(outcome))
        if outcome.met {
            note = success
        } else {
            unmet = failure.hasPrefix("✗ ") ? String(failure.dropFirst(2)) : failure
            if outcome.maskUnprovable { unmetReason = .maskUnprovable }
        }
    }

    /// The outcome as `Wait.report` shows it: screen text redacted, with the note when the check matched on hidden text.
    @MainActor
    static func redacted(
        _ outcome: WaitOutcome, on route: DeviceRouter.Route, success: String, failure: (WaitOutcome) -> String, checked: ElementSelectorOptions?
    ) async throws -> BatchReadResult {
        let mask = try await AmbientMasks.shownMask(on: route)
        let shown = Wait.shown(outcome, mask: mask)
        return BatchReadResult(
            shown,
            success: success + Wait.redactionNote(outcome, checked: checked, mask: mask),
            failure: mask.redactedText(failure(shown))
        )
    }
}

/// A command that can run as a batch step after the previous step's input has been sent.
@MainActor
protocol BatchReadable {
    /// Whether the step first waits out `BatchContext.drawGap` after an input step, so it sees what the input drew.
    var awaitsInputDrawn: Bool { get }
    /// Whether the batch saves a capture when the step's check is not met or stops with an error.
    var screenshotOnFail: Bool { get }
    func runInBatch(context: BatchContext, logger: OffsiderLogger) async throws -> BatchReadResult
}

extension BatchReadable {
    var awaitsInputDrawn: Bool { true }
    var screenshotOnFail: Bool { false }
}

extension BatchContext {
    var route: DeviceRouter.Route {
        DeviceRouter.Route(backend: backend, device: device)
    }
}

extension Wait: BatchReadable {
    /// Selector waits only: `--settled` has its own input gate, `--region --changed` must see the change happen, and `--seconds` reads nothing.
    var awaitsInputDrawn: Bool { selector.query != nil }

    func runInBatch(context: BatchContext, logger: OffsiderLogger) async throws -> BatchReadResult {
        // A cached read dates its toasts from before the wait, which would make an old one look young enough to count.
        let source: TreeSource = toast == nil ? context.pollingTreeSource() : { try await context.accessibilityTree(forceRefresh: true) }
        let outcome = try await context.watchdog.guarding(bound: watchdogBound, of: context.device) {
            try await evaluate(on: context.route, logger: logger, tree: source, settles: !context.noSettle)
        }
        if !readsTree {
            // Time passed without a tree read, so the cached tree may be stale.
            context.invalidateTree()
        }
        let sparse = outcome.sparse ? " (nearly empty screen; it may still be loading)" : ""
        return try await BatchReadResult.redacted(outcome, on: context.route, success: successLine(outcome) + sparse, failure: { failureLine($0) }, checked: selector.query == nil ? nil : selector)
    }
}

extension Assert: BatchReadable {
    func runInBatch(context: BatchContext, logger: OffsiderLogger) async throws -> BatchReadResult {
        let outcome = try await context.watchdog.guarding(bound: 0, of: context.device) {
            try await evaluate(on: context.route, logger: logger, tree: context.pollingTreeSource())
        }
        return try await BatchReadResult.redacted(outcome, on: context.route, success: successLine(outcome), failure: failureLine, checked: selector)
    }
}

extension BatchContext {
    /// A failed step's `--screenshot-on-fail` capture, once per batch and pressing nothing: masked as a screenshot step masks; nil, with a warning, when none can be written.
    func failureScreenshot() async -> String? {
        guard !failureScreenshotTaken else { return nil }
        failureScreenshotTaken = true
        // The cached tree may be from before the error, and masks must sit where the fields are now.
        invalidateTree()
        do {
            let step = try Screenshot.parse(["--device", device.rawValue, "--mask-secure"])
            try await watchdog.guardingTreeStart(on: route)
            let shot = try await watchdog.guardingRead(of: device, extra: DeviceClaims.current.longestWait) { try await step.runInBatch(context: self, recover: false) }
            guard case .screenshot(let report) = shot.detail, let path = report.path else { return nil }
            CommandScope.current.audit.noteFailureScreenshot()
            failureScreenshotKeptOneDay = report.keptOneDay
            return path
        } catch {
            let reason = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
            Console.current.notice(.warning("No failure screenshot: \(reason)", agent: "No failure screenshot was saved: \(reason)"))
            return nil
        }
    }
}

extension DescribeUI: BatchReadable {
    func runInBatch(context: BatchContext, logger: OffsiderLogger) async throws -> BatchReadResult {
        if diff {
            throw ValidationError("Batch describe-ui steps do not take --diff. Run describe-ui --diff after the batch.")
        }
        return try await PhoneRead.$overSystemWindow.withValue(true) { try await read(context: context) }
    }

    @MainActor
    private func read(context: BatchContext) async throws -> BatchReadResult {
        try await Self.requireActive(displayOption, on: context.route, deviceName: context.device.rawValue)
        var tree: UITree
        if let point = try parsedPoint() {
            tree = try await context.backend.accessibilityTree(for: context.device, point: point)
        } else {
            tree = await context.backend.withGapsFilled(try await context.accessibilityTree(), on: context.device)
            tree.systemPrompt = await SystemPromptProbe.find(in: tree, backend: context.backend, device: context.device)
        }
        let options = try output.renderOptions()
        if try parsedPoint() == nil, options.filter.onScreen {
            await FrontJudge.read(Self.listed(tree, filter: options.filter), in: &tree, backend: context.backend, device: context.device)
        }
        let described = try await Self.shown(await Self.withScreen(tree, on: context.route), on: context.route)
        let rendered = String(decoding: try output.render(described), as: UTF8.self)
        return BatchReadResult(detail: .describe(described, try output.renderOptions()), output: rendered)
    }
}

extension Screenshot: BatchReadable {
    func runInBatch(context: BatchContext, logger: OffsiderLogger) async throws -> BatchReadResult {
        try await runInBatch(context: context, recover: true)
    }

    @MainActor
    func runInBatch(context: BatchContext, recover: Bool) async throws -> BatchReadResult {
        let masks = try masksWithRunDefaults(try maskPlan(batchDefault: context.maskSecure), device: context.device)
        var reads = 0
        let report = try await PhoneRead.$overSystemWindow.withValue(true) {
            try await take(try request(), on: context.route, masks: masks, recover: recover) {
                reads += 1
                guard let reader = context.backend as? any MaskTreeReading else {
                    let again = reads > 1
                    return try await context.backend.readingWithGaps(on: context.device) {
                        again ? try await context.accessibilityTree(forceRefresh: true) : try await context.maskTree()
                    }
                }
                return try await reader.maskTree(for: context.device)
            }
        }
        guard let comparison = report.comparison else {
            return BatchReadResult(detail: .screenshot(report), output: report.path.map { $0 + "\n" })
        }
        if !comparison.met {
            return BatchReadResult(detail: .screenshot(report), unmet: comparison.summary)
        }
        return BatchReadResult(detail: .screenshot(report), note: comparison.summary)
    }
}
