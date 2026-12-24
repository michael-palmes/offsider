import ArgumentParser
import Foundation
import OffsiderCore

struct Batch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run ordered input and read steps using one device session.",
        discussion: """
        Batch runs a whole case (tap, wait, check, capture, read the tree) in one command. Steps run in order \
        and are written like the standalone commands without --device. A read step that starts within 100 ms of input, from \
        an earlier step or the command just before the batch (unless OFFSIDER_TREE_CACHE=off), waits out the rest of those \
        100 ms first, so it sees what the input drew; wait --settled, --region and --seconds steps start at once. A selector \
        tap step whose target neither the batch's last read nor the cached tree from before it showed on screen waits \
        until the target has held still 500 ms. After each selector tap step the batch reads for up to 500 ms until the \
        screen changes; nothing is ever sent again.

        Input steps:
          tap, swipe, drag, gesture, touch, type, button, key, key-sequence, key-combo
          rn devmenu <item> (or --label <text>)
          sleep <seconds>

        Read steps:
          wait, assert, screenshot, describe-ui

        Read steps print their usual output as they run; input steps print nothing to stdout, though warnings \
        such as an off-screen or covered tap still go to stderr. Steps cannot take --device, \
        --json, --verify, --verify-timeout or --retries. A step's own --wait-timeout or --poll-interval \
        overrides the batch-level value. A type step aimed at a password field (its --into-* field, or the field \
        with focus where the device reports it) is refused with exit 64 (secure_field_argument): sign in with \
        `offsider login` instead.

        With --json, stdout is NDJSON: one line per finished step, in this key order: step, kind, line, ok, ms (a read step's includes that 100 ms wait); \
        a type step's line shows its text as <N characters>, never the text; \
        a failure adds exitCode and error; wait and assert add met, reason, match; screenshot adds its --json keys; \
        describe-ui adds tree (json format) or output (ndjson or text); a selector tap step adds changed last (none for \
        coordinate, --hold or --no-settle taps). A last line follows: \
        {"step":null,"kind":"batch","ok":...,"ms":...,"steps":...,"failed":...,"dispatched":...}, where steps counts \
        every step in the batch, run or not, and dispatched (yes, no or unknown) says whether any step sent input. \
        Human text goes to stderr.

        With --compact, a batch that passes prints one line (ok 6 steps, changed, saved shot.png; changed when \
        every checked selector tap changed the screen, saved naming the last screenshot step's file, with (kept 1 day) \
        when it is in Offsider's private folder), and one that fails prints only the step that stopped it: its number, \
        reason, message, hint, the last capture no --output named and any --screenshot-on-fail capture, and whether \
        input was sent. With --json too that is one object: \
        {"ok":true,"steps":6,"changed":true,"path":...} or {"ok":false,"steps":6,"step":3,"exitCode":2,"dispatched":...,"error":{...}}. \
        Read steps print nothing, so --compact takes no describe-ui step and no --continue-on-error.

        Without --continue-on-error the first failure stops the batch. Exit codes: the first failed step's code when \
        a step failed to run, else 5 when a wait, assert or screenshot --compare condition was not met, or a selector \
        tap changed nothing while a later tap on a like control on the same screen did (not_verified, on the later step, naming the \
        missed one), else 0. \
        Earlier steps may have sent input whatever the code: check dispatched before resending the batch.

        Examples:
          offsider batch --device DEVICE_ID --json \\
            --step "tap --id open" --step "wait --id sheet-title" \\
            --step "assert --id state --has-value Open" \\
            --step "screenshot --output shot.png --scale points" \\
            --step "describe-ui --summary"
          offsider batch --device DEVICE_ID --json --file steps.txt
          cat steps.txt | offsider batch --device DEVICE_ID --stdin
        """
    )

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    @Option(name: .customLong("step"), help: "Step to execute. Repeat for multiple steps.")
    var steps: [String] = []

    @Option(name: .customLong("file"), help: "Read steps from a file (one step per line; UTF-8, at most 64 KiB).")
    var file: String?

    @Flag(name: .customLong("allow-path"), help: "Let --file read a file in a folder or with a name that usually holds secrets, such as ~/.ssh or .env.")
    var allowPath = false

    @Flag(name: .customLong("stdin"), help: "Read steps from stdin (one step per line).")
    var useStdin: Bool = false

    @Option(name: .customLong("ax-cache"), help: "Accessibility tree reuse for selector steps: perBatch reuses the latest read until a step sends input or sleeps; perStep reads fresh for every selector step; none is an alias of perStep.")
    var axCachePolicy: AXCachePolicy = .perBatch

    @Option(name: .customLong("type-submission"), help: "Type step submission mode.")
    var typeSubmissionMode: TypeSubmissionMode = .chunked

    @Option(name: .customLong("type-chunk-size"), help: "Maximum HID events per chunk when type-submission is chunked.")
    var typeChunkSize: Int = 200

    @Option(name: .customLong("tap-style"), help: "Default tap event style for tap steps: automatic uses physical touch for switches and a single tap event for other targets; simulator always sends a single tap event; physical uses touch down and up.")
    var tapStyle: TapStyle = .automatic

    @Flag(name: .customLong("continue-on-error"), help: "Continue executing later steps even if one step fails.")
    var continueOnError: Bool = false

    @Option(name: .customLong("wait-timeout"), help: "Maximum seconds to poll for selector-based elements before failing (0 = no waiting).")
    var waitTimeout: Double = 0

    @Option(name: .customLong("poll-interval"), help: "Seconds between accessibility tree polls when --wait-timeout is active.")
    var pollInterval: Double = 0.25

    @Flag(name: .customLong("mask-secure"), inversion: .prefixedNo, help: "Whether screenshot steps paint password fields, keyboard text (Android: beside the keys; iOS: the bar above them) and Android's copy preview black, reusing the cached tree when it is fresh (the default; OFFSIDER_MASK_SECURE=0 turns it off). A step's own flag wins.")
    var maskSecure: Bool?

    @Flag(name: .customLong("no-settle"), help: "Steps act at once: tap steps do not wait out a transition or a target that just appeared, nor read for their change after, and read steps do not give an input 100 ms to draw.")
    var noSettle = false

    @Flag(name: .customLong("json"), help: "Print one NDJSON line per step to stdout, then a summary line; human text goes to stderr.")
    var json: Bool = false

    @Flag(name: .customLong("compact"), help: "Print one line for the batch: ok and the step count, or only the step that failed. With --json, one object.")
    var compact = false

    @Flag(name: .customLong("verbose"), help: "Enable verbose logging to stderr.")
    var verbose: Bool = false

    func validate() throws {
        let sourceCount = [!steps.isEmpty, file != nil, useStdin].filter { $0 }.count
        guard sourceCount == 1 else {
            throw ValidationError("Specify exactly one step source: --step, --file, or --stdin.")
        }

        if allowPath, file == nil {
            throw ValidationError("--allow-path applies only to --file.")
        }

        if compact, continueOnError {
            throw ValidationError(Self.compactContinueMessage)
        }
        if compact { try Self.refuseCompactReads(steps) }

        guard typeChunkSize > 0 else {
            throw ValidationError("--type-chunk-size must be greater than 0.")
        }

        guard waitTimeout >= 0 else {
            throw ValidationError("--wait-timeout must be non-negative.")
        }

        if waitTimeout > 0 {
            guard pollInterval > 0 else {
                throw ValidationError("--poll-interval must be greater than 0 when --wait-timeout is active.")
            }
        }
    }

    func run() async throws {
        if !Screenshot.masksSecure(flag: nil, batchDefault: maskSecure) { try await UnmaskedConsent.confirm(command: "batch") }
        try await AllowPathConsent.confirm(path: file, allowPath: allowPath, command: "batch")
        let logger = OffsiderLogger(writeToStdErr: verbose)
        let watchdog = DeviceWatchdog()
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog)
        try await run(on: route, logger: logger, watchdog: watchdog)
    }

    /// Every step shares one input session, so an Android batch holds one gRPC client or adb executor throughout.
    func run(on route: DeviceRouter.Route, logger: OffsiderLogger, watchdog: DeviceWatchdog = DeviceWatchdog()) async throws {
        // A batch is one intent: a reader that leaves, as `head` does, must not stop it between steps.
        signal(SIGPIPE, SIG_IGN)
        // Before the input session opens: a phone's runner checks its app in front as the session starts.
        await appOption.apply(to: route)
        let backend = route.backend
        let device = route.device
        try await watchdog.guardingSetup(device: device.rawValue) { try await backend.prepare() }

        let stepLines = try loadStepLines()
        if stepLines.isEmpty {
            throw ValidationError("No executable steps found.")
        }
        for line in stepLines {
            // --continue-on-error reports a step that cannot run and goes on, so only what never runs is refused for it.
            if continueOnError {
                if let tokens = try? ShellTokenizer.tokenize(line) { try BatchStepParser.rejectUnsupportedFlags(tokens) }
            } else {
                try BatchStepParser.preflight(try ShellTokenizer.tokenize(line))
            }
        }
        if compact { try Self.refuseCompactReads(stepLines) }

        let record = noSettle ? nil : await TreeCache.load(for: device, backend: backend)
        let context = await MainActor.run {
            BatchContext(
                backend: backend,
                device: device,
                axCachePolicy: axCachePolicy,
                typeSubmissionMode: typeSubmissionMode,
                typeChunkSize: typeChunkSize,
                tapStyle: tapStyle,
                waitTimeout: waitTimeout,
                pollInterval: pollInterval,
                watchdog: watchdog,
                maskSecure: maskSecure,
                noSettle: noSettle,
                cachedRecord: record
            )
        }

        if stepLines.contains(where: { Self.readsTree($0, maskSecure: maskSecure) }) { try? await watchdog.guardingTreeStart(on: route) }
        await watchdog.guarding(bound: DeviceWatchdog.treeStartBound, of: device) { await Self.prepareScreenshots(stepLines, maskSecure: maskSecure, backend: backend, device: device) }
        let session = try await watchdog.guarding(bound: DeviceWatchdog.setupBound, of: device) { try await backend.openInputSession(for: device) }
        let output = BatchOutput.console(json: json, compact: compact)
        let clock = ContinuousClock()
        let started = clock.now

        do {
            try await Self.runSteps(
                stepLines,
                context: context,
                session: session,
                continueOnError: continueOnError,
                output: output,
                logger: logger
            )
        } catch {
            await session.close()
            throw error
        }
        await session.close()

        output.completed(steps: stepLines.count, elapsed: Self.seconds(clock.now - started))
    }

    static let compactContinueMessage = "--compact prints only the step that stopped the batch, so it takes no --continue-on-error. Use --json to see every failure."
    static let compactDescribeMessage = "--compact prints one line, so it takes no describe-ui step. Run describe-ui after the batch, or drop --compact."

    /// Refuses before anything is sent a step whose output `--compact` would drop.
    static func refuseCompactReads(_ stepLines: [String]) throws {
        if stepLines.contains(where: { (try? ShellTokenizer.tokenize($0))?.first == BatchStepKind.describeUI.rawValue }) {
            throw ValidationError(compactDescribeMessage)
        }
    }

    private static func readsTree(_ line: String, maskSecure: Bool?) -> Bool {
        guard let first = (try? ShellTokenizer.tokenize(line))?.first, let kind = BatchStepKind(rawValue: first) else { return false }
        return kind == .screenshot ? maskSecure != false : !kind.mayChangeScreen
    }

    /// Starts what a screenshot step's mask reads through before the first step, so a phone's helper start, about 0.5 s, never lands between a tap and the screenshot after it.
    @MainActor
    static func prepareScreenshots(_ stepLines: [String], maskSecure: Bool?, backend: any DeviceBackend, device: DeviceID) async {
        guard maskSecure != false, let reader = backend as? any MaskTreeReading,
              stepLines.contains(where: { (try? ShellTokenizer.tokenize($0))?.first == BatchStepKind.screenshot.rawValue }) else { return }
        try? await reader.prepareMaskTree(for: device)
    }

    /// Runs every step (or up to the first failure), reporting each through `output`; throws exit 1 or 5 as the help describes.
    @MainActor
    @discardableResult
    static func runSteps(
        _ stepLines: [String],
        context: BatchContext,
        session: any InputSession,
        continueOnError: Bool,
        output: BatchOutput = .console(json: false),
        logger: OffsiderLogger
    ) async throws -> [BatchStepRecord] {
        let runner = BatchPlanRunner(session: TrackedInputSession.wrapping(session, backend: context.backend), logger: logger)
        let clock = ContinuousClock()
        let batchStart = clock.now
        var records: [BatchStepRecord] = []
        var states: [DispatchState] = []
        output.begin(steps: stepLines.count)

        for (index, line) in stepLines.enumerated() {
            let label = "Step \(index + 1) of \(stepLines.count): \(ReadPersonView.plannedLine(line))"
            let (record, state, result) = await Console.current.progress(label) {
                await Screenshot.$announcesSaved.withValue(!output.compact) {
                    await runStep(index + 1, line: line, context: context, runner: runner, output: output, logger: logger)
                }
            }
            records.append(record)
            states.append(state)
            output.finished(record, result: result, of: stepLines.count)
            if output.json, !output.compact {
                output.write(record.jsonLine() + "\n")
            }
            if !record.ok && !continueOnError {
                break
            }
        }
        output.notRun(stepLines[records.count...], of: stepLines.count)

        let failed = records.filter { !$0.ok }
        let dispatched = BatchStepRecord.dispatched(states)
        let elapsed = Self.seconds(clock.now - batchStart)
        if output.json, !output.compact {
            output.write(BatchStepRecord.summaryLine(ok: failed.isEmpty, elapsed: elapsed, steps: stepLines.count, failed: failed.count, dispatched: dispatched) + "\n")
        }
        if output.compact, let stopped = failed.first, let failure = stopped.failure {
            throw compactFailure(BatchCompactReport.Failure(
                step: stopped.step, steps: stepLines.count, error: failure.error, dispatched: dispatched,
                saved: .last(in: records, unnamed: true), screenshotKeptOneDay: context.failureScreenshotKeptOneDay
            ), output: output)
        }
        try finish(failed, continueOnError: continueOnError, dispatched: dispatched, output: output, steps: stepLines.count, ran: records.count, elapsed: elapsed)
        if output.compact {
            let report = BatchCompactReport(steps: stepLines.count, records: records)
            output.write((output.json ? report.jsonLine : report.line) + "\n")
        }
        return records
    }

    @MainActor
    private static func runStep(
        _ number: Int,
        line: String,
        context: BatchContext,
        runner: BatchPlanRunner,
        output: BatchOutput,
        logger: OffsiderLogger
    ) async -> (BatchStepRecord, DispatchState, BatchReadResult?) {
        let clock = ContinuousClock()
        let start = clock.now
        var stepName = "<unparsed>"
        var detail = BatchStepRecord.Detail.none
        var failure: BatchStepRecord.Failure?
        var parsedTokens: [String]?
        var readResult: BatchReadResult?
        var sendsInput = true
        var screenshotOnFail = false
        var stopped = false
        var changed: Bool?
        DispatchTracker.current.reset()
        do {
            let tokens = try ShellTokenizer.tokenize(line)
            parsedTokens = tokens
            stepName = tokens.first ?? "<empty>"
            // Also after a failure: a step can send input before it fails.
            defer {
                if let kind = BatchStepKind(rawValue: stepName), kind.mayChangeScreen {
                    context.endInputStep(sentInput: DispatchTracker.current.state != .no)
                }
            }
            switch try await BatchStepParser.parseStep(tokens, deviceID: context.device.rawValue, context: context, logger: logger) {
            case .input(let primitives):
                try await runner.run(BatchPlan(primitives: primitives))
            case .read(let step):
                sendsInput = false
                screenshotOnFail = step.screenshotOnFail
                if step.awaitsInputDrawn {
                    try await context.awaitInputDrawn()
                }
                let result = try await step.runInBatch(context: context, logger: logger)
                readResult = result
                detail = result.detail
                output.report(result)
                if let unmet = result.unmet {
                    var payload = ErrorPayload(reason: result.unmetReason, message: unmet)
                    if screenshotOnFail { payload.screenshot = await context.failureScreenshot() }
                    failure = .init(error: payload)
                }
            }
        } catch {
            stopped = true
            var payload = ErrorReporter.payload(for: error, dispatched: sendsInput ? DispatchTracker.current.state : nil)
            if BatchStepRedaction.isTypeLine(line) || BatchStepRedaction.isKeySequenceLine(line) {
                let secrets = [line] + BatchStepRedaction.textTokens(parsedTokens ?? [])
                payload = payload.scrubbed { BatchStepRedaction.scrub($0, removing: secrets) }
            }
            // The refused text may be the password, so it gets no capture and no manifest line.
            if screenshotOnFail, payload.reason != .secureFieldArgument { payload.screenshot = await context.failureScreenshot() }
            failure = .init(error: payload)
        }
        let shownLine = BatchStepRedaction.redactedLine(line, tokens: parsedTokens, stopped: stopped)
        if let check = context.takeTapCheck() {
            changed = check.changed
            let missed = context.misses.note(step: number, line: shownLine, check: check)
            if failure == nil, !missed.isEmpty {
                failure = .init(error: TapMissLedger.failure(missed, provedBy: number))
            }
        }
        let record = BatchStepRecord(
            step: number, kind: stepName, line: shownLine, elapsed: seconds(clock.now - start), failure: failure, detail: detail, changed: changed
        )
        EvidenceRecorder.current.finishPending(step: number, line: record.line, exit: failure?.exitCode ?? 0, reason: failure?.error.reason.rawValue)
        return (record, sendsInput ? DispatchTracker.current.state : .no, readResult)
    }

    /// Writes `--json --compact`'s one object, and returns the error whose line and exit code end the command.
    @MainActor
    private static func compactFailure(_ report: BatchCompactReport.Failure, output: BatchOutput) -> ReportedFailure {
        if output.json { output.write(report.jsonLine + "\n") }
        let error = report.error
        let message = output.json ? "step \(report.step) of \(report.steps) failed" : report.message
        return ReportedFailure(
            underlying: CLIError(errorDescription: message, reason: error.reason, hint: error.hint, ask: error.ask, asksPerson: error.ask != nil),
            exitCode: error.exitCode
        )
    }

    /// The code of the first step that failed to run; else exit 5 when only conditions were not met.
    @MainActor
    private static func finish(
        _ failed: [BatchStepRecord], continueOnError: Bool, dispatched: DispatchState, output: BatchOutput, steps: Int, ran: Int, elapsed: TimeInterval
    ) throws {
        let failures = failed.compactMap { record in record.failure.map { (record, $0) } }
        guard !failures.isEmpty else { return }

        let text: String
        if continueOnError {
            let lines = failures.map { "Step \($0.0.step) failed: [\($0.0.kind)] -> \(TerminalText.block($0.1.message))" }
            text = "Batch completed with \(failures.count) failure(s):\n" + lines.joined(separator: "\n")
        } else {
            let (record, failure) = failures[0]
            text = "Step \(record.step) failed: [\(record.kind)]\n\(TerminalText.block(failure.message))"
        }
        let summary = text + "\nDispatched: \(dispatched.rawValue)" + (dispatched == .no ? "" : " (input may have reached the device; check before resending)")

        if failures.allSatisfy({ $0.1.isConditionNotMet }) {
            output.unmet(summary, steps: steps, failed: failures.map(\.0.step), ran: ran, dispatched: dispatched, elapsed: elapsed)
            throw ExitCode(OffsiderExitCode.unverified.rawValue)
        }
        let code = failures.first { !$0.1.isConditionNotMet }?.1.error.exitCode ?? .failure
        // A person's rows end with a blank line before the error.
        output.person?.data("\n")
        throw ReportedFailure(underlying: CLIError(errorDescription: summary), exitCode: code)
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func loadStepLines() throws -> [String] {
        let rawLines: [String]
        if !steps.isEmpty {
            rawLines = steps
        } else if let file {
            let read = try TextFileInput.read(file, allowing: allowPath ? AllowPathConsent.confirmed : nil)
            if !compact { Console.current.line(read.announcement, person: .note("Steps from \(TerminalText.homePath(read.resolvedPath))", mark: .steps)) }
            rawLines = read.text.components(separatedBy: .newlines)
        } else {
            rawLines = try Self.readStepLines(from: FileHandle.standardInput)
        }

        return rawLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The most `--stdin` reads; far more steps than any batch needs.
    static let maxStdinBytes = 16 << 20

    /// Every line `handle` holds, refusing more than `maxBytes` rather than buffering without end.
    static func readStepLines(from handle: FileHandle, maxBytes: Int = maxStdinBytes) throws -> [String] {
        var data = Data()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= maxBytes else {
                throw CLIError(
                    errorDescription: "--stdin sent more than \(maxBytes >> 20) MB of steps. Split them across several batches.",
                    reason: .usage
                )
            }
        }
        return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
    }
}

