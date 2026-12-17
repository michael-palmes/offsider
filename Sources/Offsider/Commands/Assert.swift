import ArgumentParser
import Foundation
import OffsiderCore

struct Assert: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "assert",
        abstract: "Check once that an element is on screen (optionally with a value, enabled or disabled) or gone; exits 5 when it is not",
        discussion: """
        Reads the accessibility tree once. Only on-screen matches count unless --allow-offscreen; several matches still pass. \
        To wait for the state instead, use offsider wait with the same selector. Exits 1 (logbox_inspector_open) when \
        React Native's LogBox inspector hides the app on Android. --gone does not pass on a read with nothing under the app \
        (exit 1, tree_read_failed) or one cut short (exit 5); on an iOS simulator or Android, one that shows another app than \
        the last command saw exits 1 (app_crashed or app_stopped) when that app stopped.
        """
    )

    @OptionGroup
    var selector: ElementSelectorOptions

    @Flag(name: .customLong("gone"), help: "Pass when no matching element is on screen.")
    var gone = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    @Flag(name: .customLong("screenshot-on-fail"), help: ArgumentHelp(FailureScreenshot.help))
    var screenshotOnFail = false

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    func validate() throws {
        try selector.validateCount(allowingSeveral: false)
        guard selector.query != nil else {
            throw ValidationError("Provide --id, --label, --label-contains or --value to choose the element to check.")
        }
        if gone, selector.requiredEnabled != nil {
            throw ValidationError("--gone does not take --enabled or --disabled.")
        }
    }

    func run() async throws {
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        // An Android tree read locks the device, so the claim (and any --wait-lock) comes before the watchdog's bound.
        let locking = DeviceIDClassifier.classify(deviceOption.id).platform == .android
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog, locking: locking)
        let outcome = try await FailureScreenshot.onThrow(screenshotOnFail, on: route) {
            try await Console.current.progress("Checking \(subject)") {
                try await watchdog.guardingTreeStart(on: route)
                return try await watchdog.guarding(setupThen: 0, of: route.device) { ready in
                    try await evaluate(on: route, logger: logger, probesOnMiss: true, onPrepared: ready)
                }
            }
        }
        try await show(outcome, on: route)
    }

    /// Prints `outcome` with what the masks hide on `route` hidden; exits 5 when it was not met.
    @MainActor
    func show(_ outcome: WaitOutcome, on route: DeviceRouter.Route, console: Console = .current) async throws {
        let mask = try await AmbientMasks.shownMask(on: route)
        let shot = screenshotOnFail && !WaitReport(outcome).ok ? await FailureScreenshot.take(on: route) : nil
        try Wait.report(
            outcome, success: successLine(outcome), failure: failureLine(Wait.shown(outcome, mask: mask)), json: json, checked: selector, mask: mask, screenshot: shot, person: personOutcome,
            console: console
        )
    }

    /// One read on `route` without printing; a batch step or a test reports the outcome itself. `tree` replaces the device's tree read; `probesOnMiss` reads the screen's centre once when the check fails.
    @MainActor
    func evaluate(
        on route: DeviceRouter.Route, logger: OffsiderLogger, tree: Wait.TreeSource? = nil, probesOnMiss: Bool = false, onPrepared: @Sendable () -> Void = {}
    ) async throws -> WaitOutcome {
        guard let query = selector.query else {
            throw CLIError(errorDescription: "Unexpected state: no element query.", reason: .internalError)
        }
        appOption.apply(to: route)
        try await route.backend.prepare()
        onPrepared()
        var sources = Wait.sources(on: route, tree: tree)
        sources.tree = selector.judging(sources.tree, queries: [query], on: route)
        if probesOnMiss {
            sources.probe = Wait.presentationProbe(on: route)
        }
        // One read has nothing of its own to compare, so the app before it is the cached tree's.
        if let check = Wait.appExit(on: route) {
            sources.appExit = check
            sources.appBefore = { check.app(in: await TreeCache.load(for: route.device, backend: route.backend)?.tree) }
        }
        let revealed = selector.hasValue == nil ? nil : await TreeCache.revealedSecrets(for: route.device, backend: route.backend)
        return try await WaitLoop.run(
            .element(probe: selector.probe(for: query, revealed: revealed), gone: gone, explain: SelectorQuery.explain(query)),
            timeout: 0,
            interval: 0,
            sources: sources
        )
    }

    /// `✓ --id 'count' is on screen with value '3'` or `✓ --id 'banner' is gone`.
    func successLine(_ outcome: WaitOutcome) -> String {
        "✓ \(metState(outcome))"
    }

    /// `--id 'count' is on screen with value '3'`, `--id 'banner' is gone`, or for one the app still holds, `--id 'row' is not on screen: under ...`.
    private func metState(_ outcome: WaitOutcome) -> String {
        if gone, let hidden = outcome.goneBecause { return "\(subject) is not on screen: \(LogRedactor.redactValue(hidden).text)" }
        return "\(subject) is \(gone ? "gone" : selector.presentState)"
    }

    /// `✗ Assertion failed: --id 'count' has value '2', expected '3'.`, or for a miss `... was not found (nearest: ...).`
    func failureLine(_ outcome: WaitOutcome) -> String {
        let nearest = outcome.nearMiss.map { " (nearest: \($0.summary))" } ?? ""
        return "✗ Assertion failed: \(subject) \(Self.predicate(outcome.reason))\(nearest)."
    }

    /// A person's ✅ naming the state that held, or ❌ with what was there instead and the nearest element; `shown` is already redacted.
    func personOutcome(_ shown: WaitOutcome, note: String?) -> Outcome {
        guard shown.met else {
            return .failed("\(subject) \(Self.predicate(shown.reason))", details: shown.nearMiss.map { ["Nearest  \($0.summary)"] } ?? [])
        }
        return .done(metState(shown), details: note.map { [$0] } ?? [])
    }

    private var subject: String {
        selector.query?.selectorDescription ?? ""
    }

    /// Turns a loop reason such as "not found" into the end of a sentence: "was not found".
    static func predicate(_ reason: String) -> String {
        if reason == "not found" || reason.hasPrefix("not found;") { return "was \(reason)" }
        if reason == ElementProbe.readCut { return "is not proved gone: \(reason), so it may be further down; scroll to it and check again" }
        if ["off screen", "still", "under ", "beneath ", "not proved gone"].contains(where: reason.hasPrefix) { return "is \(reason)" }
        return reason
    }
}
