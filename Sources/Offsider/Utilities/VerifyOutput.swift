import ArgumentParser
import Foundation
import OffsiderCore

/// `subject` starts the human lines; `target` goes in the JSON report.
struct VerifyRequest {
    let command: String
    let subject: String
    let target: String
    let backend: any DeviceBackend
    let device: DeviceID
    let options: VerificationOptions
    let styles: [TapDeliveryStyle?]
    /// The tree a selector was resolved on, so the verifier reads one tree fewer.
    var initialTree: UITree? = nil
    /// The element a selector resolved to: a LogBox toast may open the inspector, and a switch needs no baseline capture.
    var targetNode: UINode? = nil
    /// Sees the verifier's last read before the action, so a target that moved since it was resolved is acted on where it is now.
    var beforeAction: (UITree) async throws -> Void = { _ in }
    /// Whether the target is still where the input aimed; a retry is held when it is not.
    var targetStays: ((UITree) async -> Bool)? = nil
    /// From the read before the input, whether it aims at the dev menu; nil when the menu opening says nothing.
    var expectsDevMenu: ((UITree) -> Bool)? = nil
    /// What a person reads in place of `subject`, which for `type` counts the characters.
    var personSubject: String? = nil
    /// A selector tap on a control that is not a keyboard's own: closing the keyboard alone does not verify it.
    var keyboardOnlyFails = false
    /// Where the input aims, in points: the target's frame, or a coordinate tap's point with no size; pixels changed near it prove the input.
    var targetArea: @MainActor () -> UIFrame? = { nil }
    /// `type`: the text and field to read back once a change is seen.
    var typed: TypedExpectation? = nil
}

/// Tracks how far a verified command got, so a failure under --json reports it.
@MainActor
final class VerifyProgress {
    /// Whether input may have reached the device, from every send since the command began.
    var dispatched: DispatchState { DispatchTracker.current.state }
    var attempts = 0
    var style: TapDeliveryStyle?
    /// When the command began, so the report's time and its resolve phase count from there.
    let startedAt: TimeInterval
    var phases = VerifyPhases()

    init(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        startedAt = now
    }

    var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - startedAt }
}

@MainActor
enum VerifyOutput {
    /// With --json, the screen check runs before the report is written, so its error carries any off or locked screen too.
    static func reportingFailures(
        command: String,
        target: String,
        options: VerificationOptions,
        scope: CommandScope = .current,
        write: (Data) -> Void = writeOutput,
        _ body: (VerifyProgress) async throws -> Void
    ) async throws {
        let progress = VerifyProgress()
        do {
            try await body(progress)
        } catch let exit as ExitCode {
            throw exit
        } catch {
            if options.screenshotOnFail { _ = await FailureScreenshot.take(scope: scope) }
            guard options.json else { throw error }
            let error = await scope.screenHint(for: error)
            let failed = VerifyReport(
                command: command,
                target: target,
                dispatched: progress.dispatched,
                verified: false,
                attempts: progress.attempts,
                change: .none,
                style: progress.style,
                elapsed: progress.elapsed,
                phases: progress.phases,
                error: ErrorReporter.payload(for: error, dispatched: progress.dispatched)
            )
            write(try failed.jsonData() + Data("\n".utf8))
            throw ReportedFailure(underlying: error, exitCode: failed.exitCode)
        }
    }

    static func perform(
        _ request: VerifyRequest,
        progress: VerifyProgress,
        action: (Verifier.Attempt, any InputSession) async throws -> Void
    ) async throws {
        let resolve = ProcessInfo.processInfo.systemUptime - progress.startedAt
        progress.phases.resolve = resolve
        Timings.record("resolve", seconds: resolve)
        let session = try await request.backend.openTrackedSession(for: request.device)
        var outcome: Verifier.Outcome
        do {
            outcome = try await Console.current.progress(checkingLabel(request.options)) {
                try await Verifier.run(
                    styles: request.styles,
                    timeout: .milliseconds(Int((request.options.resolvedTimeout * 1000).rounded())),
                    dependencies: .live(backend: request.backend, device: request.device),
                    mode: request.options.mode,
                    initialTree: request.initialTree,
                    target: request.targetNode,
                    targetStays: request.targetStays,
                    expectsDevMenu: request.expectsDevMenu,
                    keyboardOnlyFails: request.keyboardOnlyFails,
                    targetArea: request.targetArea,
                    typed: request.typed,
                    beforeAction: request.beforeAction,
                    onRetry: { failed, next in
                        Console.current.line(retryLine(failed: failed, next: next), person: .warning(personRetry(failed: failed, next: next)))
                    },
                    onHold: { attempt in
                        Console.current.line(holdLine(attempt, request: request), person: .warning(personHold(request: request)))
                    },
                    action: { attempt in
                        progress.attempts = attempt.number
                        progress.style = attempt.style
                        try await action(attempt, session)
                    }
                )
            }
        } catch {
            await session.close()
            throw error
        }
        await session.close()
        outcome.phases.resolve = resolve
        progress.phases = outcome.phases
        let shot = !outcome.verified && request.options.screenshotOnFail
            ? await FailureScreenshot.take(on: DeviceRouter.Route(backend: request.backend, device: request.device))
            : nil
        try report(outcome, for: request, elapsed: progress.elapsed, screenshot: shot)
    }

    static func report(_ outcome: Verifier.Outcome, for request: VerifyRequest, elapsed: TimeInterval = 0, screenshot: String? = nil) throws {
        let json = request.options.json
        let console = Console.current
        if outcome.verified {
            let line = verifiedLine(outcome, for: request)
            if json {
                console.data(line + "\n", to: .err)
            } else {
                console.show(Page([.person([.outcome(personVerified(outcome, for: request))]), .agent(line + "\n")]))
            }
        } else {
            console.line(unverifiedLine(outcome, for: request), person: personUnverified(outcome, for: request))
        }
        var failure = outcome.verified ? nil : unverifiedPayload(outcome, for: request)
        failure?.screenshot = screenshot
        let result = VerifyReport(
            command: request.command,
            target: request.target,
            dispatched: .yes,
            verified: outcome.verified,
            attempts: outcome.attempts,
            change: outcome.change,
            changes: outcome.changes,
            changesTruncated: outcome.changesTruncated,
            ignored: outcome.ignored,
            note: outcome.note,
            textCheck: outcome.textCheck,
            style: outcome.style,
            elapsed: elapsed,
            phases: outcome.phases,
            error: failure
        )
        if json {
            writeOutput(try result.jsonData() + Data("\n".utf8))
        }
        if result.exitCode != .success {
            throw ExitCode(result.exitCode.rawValue)
        }
    }

    static func verifiedLine(_ outcome: Verifier.Outcome, for request: VerifyRequest) -> String {
        let change: String
        switch outcome.change {
        case .accessibilityTree:
            let listed = changeList(outcome)
            change = "accessibility tree changed" + ((listed ?? outcome.summary).map { " (\($0))" } ?? "")
        case .screenshot:
            change = "screen changed"
        case .activity:
            change = "the launcher came to the front"
        case .element:
            change = outcome.summary ?? "element on screen"
        case .toast:
            change = outcome.summary.map { "a \($0) showed" } ?? "a toast showed"
        case .none:
            change = "no change"
        }
        let style = outcome.style.map { ", sent as \($0.shown)" } ?? ""
        let note = outcome.note == .keyboardClosed
            ? "; only the keyboard closed: the input may have been spent closing it; repeat it if the control shows no effect"
            : ""
        return "✓ \(request.subject) verified: \(change), attempt \(outcome.attempts) of \(max(request.styles.count, 1))\(style)\(note) "
            + outcome.phases.suffix(input: request.command)
    }

    static let listedChanges = 3

    static let keyboardOnlyLine = "Only the keyboard closed. Tap again if the control shows no effect."

    /// Up to three changes, `value of text id=count "0" to "1"; button "Save" added`, and how many more; nil with none listed.
    static func changeList(_ outcome: Verifier.Outcome) -> String? {
        guard !outcome.changes.isEmpty else { return nil }
        let shown = outcome.changes.prefix(listedChanges).map { change -> String in
            switch change.kind {
            case .added: return "\(change.node) added"
            case .removed: return "\(change.node) removed"
            case .changed where change.field == "frame": return "\(change.node) moved"
            case .changed: return "\(change.field ?? "state") of \(change.node) \(quoted(change.old)) to \(quoted(change.new))"
            }
        }
        let more = outcome.changes.count - shown.count + outcome.changesTruncated
        return shown.joined(separator: "; ") + (more > 0 ? "; and \(more) more" : "")
    }

    private static func quoted(_ text: String?) -> String {
        text.map { TerminalText.quoted($0) } ?? "nothing"
    }

    /// `; ignored as live: price, orders` and the like, for a failure.
    static func ignoredText(_ ignored: [VerifyIgnored]) -> String {
        let groups: [(VerifyIgnored.Reason, String)] = [(.live, "live"), (.volatile, "already changing before the input"), (.toast, "LogBox toasts")]
        let parts = groups.compactMap { reason, name -> String? in
            let nodes = ignored.filter { $0.reason == reason }.map(\.node)
            guard !nodes.isEmpty else { return nil }
            return reason == .toast ? "a \(name) change" : "\(name): \(nodes.prefix(listedChanges).joined(separator: ", "))\(nodes.count > listedChanges ? " and \(nodes.count - listedChanges) more" : "")"
        }
        guard !parts.isEmpty else { return "" }
        return " Ignored \(parts.joined(separator: "; ")), which changed without the input\(ignored.contains { $0.reason == .live } ? "; not retried" : "")."
    }

    /// The `error` object an unverified input's JSON carries: exit 5 with the line's words and a read to check the screen.
    static func unverifiedPayload(_ outcome: Verifier.Outcome, for request: VerifyRequest) -> ErrorPayload {
        let line = unverifiedLine(outcome, for: request)
        let message = line.hasPrefix("✗ ") ? String(line.dropFirst(2)) : line
        return ErrorPayload(
            reason: outcome.note == .textDiffers ? .textNotAccepted : .notVerified, message: message,
            hint: CommandScope.current.describeHint(device: request.device.rawValue), dispatched: .yes
        )
    }

    static func unverifiedLine(_ outcome: Verifier.Outcome, for request: VerifyRequest) -> String {
        let plural = outcome.attempts == 1 ? "attempt" : "attempts"
        let styles = request.styles.prefix(outcome.attempts).compactMap { $0?.shown }
        let styleText = styles.isEmpty ? "" : " (\(styles.joined(separator: ", then ")))"
        if outcome.note == .logBoxOpened {
            return "✗ \(request.subject) was dispatched but the React Native LogBox inspector opened over the app, so its effect cannot be seen. Read the log, then close it with offsider rn logbox dismiss\(CommandScope.current.appArgument(device: request.device.rawValue)) --device \(request.device.rawValue)."
        }
        if outcome.note == .devMenuOpened {
            return "✗ \(request.subject) was dispatched but the dev menu opened, so the tap reached its floating button rather than the target. Close it with offsider rn devmenu close\(CommandScope.current.appArgument(device: request.device.rawValue)) --device \(request.device.rawValue), then drag the button clear."
        }
        if outcome.note == .unreadable {
            return "✗ \(request.subject) was dispatched once, but nothing could be read before it, so Offsider cannot tell what it changed. It was not sent again. Check the screen with a screenshot."
        }
        if outcome.note == .keyboardClosed {
            return "✗ \(request.subject) was dispatched once, and it was not sent again. \(keyboardOnlyLine)"
        }
        if outcome.note == .textDiffers {
            let read = request.typed?.masked == true ? Type.maskedCheck : "Read the field with describe-ui, then set it with type --replace."
            return "✗ \(request.subject) was dispatched, but the field does not hold the text sent, so it was not sent again. \(read)"
        }
        if let id = request.options.verifyID {
            let whereabouts = outcome.summary.map { ": \($0)" } ?? ""
            let unchanged = outcome.note == .screenUnchanged ? ", and nothing on screen changed, so the input may not have landed" : ""
            return "✗ \(request.subject) was dispatched but --verify-id '\(id)' did not come on screen within \(request.options.resolvedTimeout.formatted()) s after \(outcome.attempts) \(plural)\(whereabouts)\(unchanged). Check the screen with describe-ui --summary."
        }
        if outcome.note == .unsettled {
            return "✗ \(request.subject) was dispatched but the screen did not settle, so it was not sent again. Check the screen with describe-ui --summary."
        }
        if request.command == "tap", VerificationOptions.retriesUndo(request.targetNode), let node = request.targetNode {
            return "✗ \(request.subject) was dispatched but nothing observable changed after \(outcome.attempts) \(plural)\(styleText).\(ignoredText(outcome.ignored)) "
                + lateStateHint(node, selector: request.target, device: request.device, retried: outcome.attempts > 1)
        }
        return "✗ \(request.subject) was dispatched but nothing observable changed after \(outcome.attempts) \(plural)\(styleText).\(ignoredText(outcome.ignored)) "
            + (pressedOnce(request) ? "\(onePressNote) " : "")
            + (request.device.platform == .ios
                ? "Check the target with describe-ui, or run offsider doctor --device \(request.device.rawValue)."
                : "Check the target with describe-ui.")
    }

    static let onePressNote = "It was not tapped again: a second press could submit twice. Check for its effect first; --retries 1 allows one more press."

    /// A button, link or menu item tapped once by default, whose effect may be hidden rather than missing.
    static func pressedOnce(_ request: VerifyRequest) -> Bool {
        request.command == "tap" && request.options.retries == nil && request.styles.count == 1 && VerificationOptions.retriesRepeat(request.targetNode)
    }

    /// A switch, checkbox or radio button may change late, after the app hears back, and another tap would undo the first.
    static func lateStateHint(_ node: UINode, selector: String, device: DeviceID, retried: Bool, includingWait: Bool = true) -> String {
        let kind = node.role == .switch ? "switch" : node.role == .checkbox ? "checkbox" : "radio button"
        let retry = retried ? "Later taps may have undone the first." : "Offsider did not tap again: a second tap would undo the first."
        guard includingWait else { return "A \(kind) may change late, after the app hears back. \(retry) Wait for its new state before tapping again." }
        let wait = waitCommand(node, selector: selector, device: device) ?? "offsider wait with its selector and --has-value \(flippedValue(node))"
        return "A \(kind) may change late, after the app hears back. \(retry) Wait for its new state with \(wait) before tapping again."
    }

    /// The `wait` that sees a switch, checkbox or radio button reach its other value; nil when its selector cannot be pasted back.
    static func waitCommand(_ node: UINode, selector: String, device: DeviceID) -> String? {
        waitSelector(selector, node: node).map { "offsider wait \($0) --has-value \(flippedValue(node)) --timeout 10 --device \(device.rawValue)" }
    }

    private static func flippedValue(_ node: UINode) -> String {
        ["0": "1", "1": "0"][node.value ?? ""] ?? "<new value>"
    }

    /// The tap's own selector as `wait` flags; a value selector stops matching once the value changes, so the element's label stands in.
    private static func waitSelector(_ selector: String, node: UINode) -> String? {
        for flag in ["id", "label", "label-contains"] where selector.hasPrefix(flag + "=") {
            return "--\(flag) \(shellWord(String(selector.dropFirst(flag.count + 1))))"
        }
        // A label that needs escaping cannot be pasted back as a selector.
        return node.label.flatMap { TerminalText.line($0, cap: nil, keepsTab: false) == $0 ? "--label \(shellWord($0))" : nil }
    }

    nonisolated static func shellWord(_ text: String) -> String {
        DeviceLeaseRules.shellWord(text)
    }

    static func holdLine(_ attempt: Verifier.Attempt, request: VerifyRequest) -> String {
        let state = request.options.verifyID.map { "--verify-id '\($0)' is not in front" } ?? "The screen has not settled"
        return "! \(state) after attempt \(attempt.number); watching instead of \(resending(request.command))"
    }

    /// `tapping again`, or `sending it again` for other input.
    private static func resending(_ command: String) -> String {
        command == "tap" ? "tapping again" : "sending it again"
    }

    static func retryLine(failed: Verifier.Attempt, next: Verifier.Attempt) -> String {
        if let failedStyle = failed.style, let nextStyle = next.style {
            return "! No observable change after attempt \(failed.number) (\(failedStyle.shown)); retrying with \(nextStyle.shown)"
        }
        return "! No observable change after attempt \(failed.number); retrying"
    }

    // MARK: A person's view

    /// What the spinner says while the input is sent and checked.
    static func checkingLabel(_ options: VerificationOptions) -> String {
        options.verifyID.map { "Waiting for --verify-id '\($0)'" } ?? "Checking for a change"
    }

    static func personRetry(failed: Verifier.Attempt, next: Verifier.Attempt) -> String {
        guard let nextStyle = next.style else { return "Nothing changed after attempt \(failed.number); trying again" }
        return "Nothing changed after attempt \(failed.number); trying \(nextStyle.shown)"
    }

    static func personHold(request: VerifyRequest) -> String {
        let state = request.options.verifyID == nil ? "The screen has not settled" : "The element is not in front"
        return "\(state); watching instead of \(resending(request.command))"
    }

    /// `✅ Tap on id=save verified`, what changed, then the attempt and the timings, dim.
    static func personVerified(_ outcome: Verifier.Outcome, for request: VerifyRequest) -> Outcome {
        let change: String
        switch outcome.change {
        case .accessibilityTree:
            change = (changeList(outcome) ?? outcome.summary).map { "Changed: \($0)" } ?? "The screen's elements changed"
        case .screenshot:
            change = "The screen changed"
        case .activity:
            change = "The launcher came to the front"
        case .element:
            change = outcome.summary.map(InputPersonView.sentence) ?? "The element is on screen"
        case .toast:
            change = outcome.summary.map { "A \($0) showed" } ?? "A toast showed"
        case .none:
            change = "No change"
        }
        var details = [change]
        if outcome.note == .keyboardClosed {
            details.append("Only the keyboard closed; repeat the input if the control shows no effect")
        }
        let attempts = max(request.styles.count, 1)
        let tries = (attempts > 1 ? ["attempt \(outcome.attempts) of \(attempts)"] : []) + (outcome.style.map { ["sent as \($0.shown)"] } ?? [])
        if !tries.isEmpty { details.append(InputPersonView.sentence(tries.joined(separator: ", "))) }
        details.append(InputPersonView.sentence(timing(outcome.phases, input: request.command)))
        return .done("\(request.personSubject ?? request.subject) verified", details: details)
    }

    /// The ❌ a person reads when nothing changed, with the commands worth trying next.
    static func personUnverified(_ outcome: Verifier.Outcome, for request: VerifyRequest) -> Outcome {
        let subject = request.personSubject ?? request.subject
        let device = request.device.rawValue
        let look = CommandScope.current.describeHint(device: device)
        let plural = outcome.attempts == 1 ? "attempt" : "attempts"
        if outcome.note == .logBoxOpened {
            return .failed("LogBox opened over the app", details: ["\(subject) was sent, but its effect is hidden. Read the log, then close it."], try: ["offsider rn logbox dismiss\(CommandScope.current.appArgument(device: device)) --device \(device)"])
        }
        if outcome.note == .devMenuOpened {
            return .failed("The dev menu opened", details: ["\(subject) reached its floating button, not the target. Close the menu, then drag the button clear."], try: ["offsider rn devmenu close\(CommandScope.current.appArgument(device: device)) --device \(device)"])
        }
        if outcome.note == .unreadable {
            return .failed("Could not read the screen", details: ["\(subject) was sent once; not sent again"], try: ["offsider screenshot\(CommandScope.current.appArgument(device: device)) --device \(device)"])
        }
        if outcome.note == .keyboardClosed {
            return .failed("Only the keyboard closed", details: ["\(subject) was sent once; tap again if the control shows no effect"])
        }
        if outcome.note == .textDiffers {
            let check = request.typed?.masked == true ? "Its text is masked: check it with assert --has-value" : "Set it with type --replace"
            return .failed("The field does not hold the text sent", details: ["Not sent again. \(check)"], try: [look])
        }
        if let id = request.options.verifyID {
            let waited = "\(subject) was sent; waited \(WaitLoop.seconds(request.options.resolvedTimeout)) after \(outcome.attempts) \(plural)"
            let whereabouts = outcome.summary.map { [InputPersonView.sentence($0)] } ?? []
            let unchanged = outcome.note == .screenUnchanged ? ["Nothing on screen changed, so the input may not have landed"] : []
            return .failed("--verify-id '\(id)' did not come on screen", details: [waited] + whereabouts + unchanged, try: [look])
        }
        if outcome.note == .unsettled {
            let sent = outcome.attempts == 1 ? "once" : "\(outcome.attempts) times"
            return .failed("The screen did not settle after \(subject)", details: ["Sent \(sent); not sent again"], try: [look])
        }
        let ignored = ignoredText(outcome.ignored).trimmingCharacters(in: .whitespaces)
        if request.command == "tap", VerificationOptions.retriesUndo(request.targetNode), let node = request.targetNode {
            let details = [lateStateHint(node, selector: request.target, device: request.device, retried: outcome.attempts > 1, includingWait: false)] + (ignored.isEmpty ? [] : [ignored])
            return .failed("\(subject) changed nothing yet", details: details, try: [waitCommand(node, selector: request.target, device: request.device) ?? look])
        }
        let styles = request.styles.prefix(outcome.attempts).compactMap { $0?.shown }
        let sent = "Sent \(outcome.attempts == 1 ? "once" : "\(outcome.attempts) times")" + (styles.isEmpty ? "" : " (\(styles.joined(separator: ", then ")))")
        let doctor = request.device.platform == .ios ? ["offsider doctor --device \(device)"] : []
        let once = pressedOnce(request) ? ["Not tapped again: a second press could submit twice"] : []
        return .failed("\(subject) changed nothing", details: [sent] + once + (ignored.isEmpty ? [] : [ignored]), try: [look] + doctor)
    }

    /// `settle 0.4 s, tap 0.1 s, verify 1.2 s`: the agent's timing suffix without its brackets.
    static func timing(_ phases: VerifyPhases, input: String) -> String {
        String(phases.suffix(input: input).dropFirst().dropLast())
    }

    nonisolated static func pointDescription(x: Double, y: Double) -> String {
        "(\(number(x)), \(number(y)))"
    }

    /// `(100, 600) to (100, 200)`, for a swipe or drag.
    nonisolated static func segmentDescription(from start: (x: Double, y: Double), to end: (x: Double, y: Double)) -> String {
        "\(pointDescription(x: start.x, y: start.y)) to \(pointDescription(x: end.x, y: end.y))"
    }

    /// Rounded to 0.01, the precision of describe-ui frames.
    nonisolated static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded.rounded() == rounded && abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
    }

    private nonisolated static func writeOutput(_ data: Data) {
        Console.current.data(String(decoding: data, as: UTF8.self))
    }
}
