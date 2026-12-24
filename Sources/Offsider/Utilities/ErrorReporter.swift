import ArgumentParser
import Darwin
import Foundation
import OffsiderCore

/// A command with `--json`; when it is set, a failure without a report of its own prints one error envelope on stdout.
protocol JSONReportingCommand {
    var wantsJSON: Bool { get }
}

/// A failure that carries the one that caused it.
protocol WrappedFailure: Error {
    var underlying: any Error { get }
}

/// A failure whose JSON report the command already printed; only the stderr line and the exit code remain.
struct ReportedFailure: UserFacingError, WrappedFailure {
    let underlying: any Error
    let exitCode: OffsiderExitCode

    var userFacingDescription: String { OffsiderCommand.message(for: underlying) }
}

/// A `--gone` check a mask left unproved, its outcome already printed: exits 64 with `mask_unprovable`, as it can only pass by `--id`.
struct MaskUnprovable: Error {
    static let reason = FailureReason.maskUnprovable
}

/// Turns every failure into its exit code, the `Error:` line on stderr and, under `--json`, one envelope on stdout.
enum ErrorReporter {
    struct Context: Sendable {
        var command: String?
        var wantsJSON: Bool
        var device: String?
        /// The action word an `AuditsAction` command adds to its audit record.
        var action: String? = nil
    }

    /// Set once on the main thread before the command runs; the watchdog reads it from its own queue.
    nonisolated(unsafe) static var context = Context(command: nil, wantsJSON: false, device: nil)

    /// The name a person knows the command's device by, once something has read it; the watchdog's exit carries no ask, so never reads it.
    nonisolated(unsafe) private(set) static var deviceName: String?

    /// Where `--screenshot-on-fail` saved its capture, for the error envelope.
    nonisolated(unsafe) static var failureScreenshot: String?

    static func noteDeviceName(_ name: String?) {
        deviceName = name
    }

    static func prepare(command: (any ParsableCommand)?, arguments: [String]) {
        let name = command.map { CommandPath.of($0) } ?? arguments.first { !$0.hasPrefix("-") }
        let wantsJSON = (command as? any JSONReportingCommand)?.wantsJSON ?? ArgumentHints.asksForJSON(arguments)
        context = Context(
            command: name, wantsJSON: wantsJSON, device: deviceArgument(in: arguments) ?? DeviceDefault.resolve(explicit: nil)?.id,
            action: (command as? any AuditsAction)?.auditedAction
        )
        ErrorAudience.configure(jsonOutput: wantsJSON)
        JSONEnvelope.shared.configure(json: wantsJSON)
    }

    /// The JSON `error` object for `error`; `<DEVICE_ID>` in a hint becomes the `--device` value, and an ask names the device.
    static func payload(for error: any Error, dispatched: DispatchState? = nil, deviceName: String? = ErrorReporter.deviceName) -> ErrorPayload {
        let error = (error as? ReportedFailure)?.underlying ?? error
        var payload: ErrorPayload
        if let failure = error as? any OffsiderFailure {
            payload = ErrorPayload(failure, dispatched: dispatched)
        } else if OffsiderCommand.exitCode(for: error) == .validationFailure {
            payload = ErrorPayload(reason: .usage, message: OffsiderCommand.message(for: error), dispatched: dispatched)
        } else {
            payload = ErrorPayload(reason: .commandFailed, message: OffsiderCommand.message(for: error), dispatched: dispatched)
        }
        if payload.screenshot == nil { payload.screenshot = failureScreenshot }
        if payload.reason == .personRequired, payload.ask == nil {
            payload = payload.replacingAsk(PersonPresence.terminalAsk())
        }
        if let ask = payload.ask {
            payload = payload.replacingAsk(PersonAsk.filled(ask, name: deviceName, id: context.device))
        }
        guard let device = context.device, let hint = payload.hint, hint.contains("<DEVICE_ID>") else { return payload }
        return payload.replacingHint(hint.replacingOccurrences(of: "<DEVICE_ID>", with: device))
    }

    /// The exit code and reason a failure ends with, for an evidence run's manifest.
    static func status(for error: any Error) -> (exit: Int32, reason: String?) {
        if let reported = error as? ReportedFailure {
            return (reported.exitCode.rawValue, payload(for: reported.underlying).reason.rawValue)
        }
        if error is MaskUnprovable {
            return (MaskUnprovable.reason.exitCode.rawValue, MaskUnprovable.reason.rawValue)
        }
        if let code = error as? ExitCode {
            return (code.rawValue, code.rawValue == OffsiderExitCode.unverified.rawValue ? FailureReason.conditionNotMet.rawValue : nil)
        }
        if let failure = error as? any OffsiderFailure {
            return (failure.exitCode.rawValue, failure.reason.rawValue)
        }
        let code = OffsiderCommand.exitCode(for: error).rawValue
        return (code, payload(for: error).reason.rawValue)
    }

    static func exit(_ error: any Error) -> Never {
        if let reported = error as? ReportedFailure {
            let payload = payload(for: reported.underlying)
            writeErrorLine(OffsiderCommand.message(for: reported.underlying), hint: payload.hint, ask: payload.ask)
            Darwin.exit(reported.exitCode.rawValue)
        }
        if error is MaskUnprovable {
            Darwin.exit(MaskUnprovable.reason.exitCode.rawValue)
        }
        if error is ExitCode || OffsiderCommand.exitCode(for: error) == .success {
            OffsiderCommand.exit(withError: error)
        }
        if let failure = error as? any OffsiderFailure {
            let payload = payload(for: error)
            writeEnvelopeIfWanted(payload)
            writeErrorLine(OffsiderCommand.message(for: error), hint: payload.hint, ask: payload.ask)
            Darwin.exit(failure.exitCode.rawValue)
        }
        writeEnvelopeIfWanted(payload(for: error))
        OffsiderCommand.exit(withError: error)
    }

    /// The watchdog's exit: the device stopped answering, so the process ends from another thread.
    @Sendable static func exitUnresponsive(_ line: String) {
        let message = line.hasPrefix("Error: ") ? String(line.dropFirst("Error: ".count)) : line
        exitFromTimer(reason: .deviceUnresponsive, message: message, hint: context.device.map { "offsider doctor --device \($0)" })
    }

    /// Reports and exits from a timer, while the main actor is blocked and cannot throw.
    @Sendable static func exitFromTimer(reason: FailureReason, message: String, hint: String?) {
        writeEnvelopeIfWanted(ErrorPayload(reason: reason, message: message, hint: hint))
        writeErrorLine(message, hint: hint)
        // The command's own end never runs from here, so its audit record is written now.
        CommandScope.current.audit.finish(exit: reason.exitCode.rawValue, reason: reason.rawValue)
        Darwin.exit(reason.exitCode.rawValue)
    }

    static func writeEnvelopeIfWanted(_ payload: ErrorPayload) {
        guard context.wantsJSON else { return }
        let capped = payload.scrubbed { TerminalText.capped($0, cap: TerminalText.maxErrorCharacters) }
        Console.current.data(envelopeLine(capped, command: context.command) + "\n")
    }

    /// The envelope with its `untrusted` list: a message can quote device text, and candidates, covers and saved users always do.
    static func envelopeLine(_ payload: ErrorPayload, command: String?) -> String {
        UntrustedPaths.appending(payload.untrustedPaths(), to: ErrorEnvelope(command: command, error: payload).jsonLine())
    }

    /// A person sees the cause in bold red and a `Try` line; an agent the plain `Error:`, `Ask:` and `Try:` lines.
    static func writeErrorLine(_ message: String, hint: String? = nil, ask: String? = nil) {
        Console.current.release()
        let text = ErrorAudience.current == .person
            ? PersonRenderer.error(message, hint: hint, canvas: Console.current.err.canvas)
            : errorText(message) + (context.wantsJSON ? "" : askText(ask) + hintText(hint, message: message, style: .plain))
        Console.current.data(text, to: .err)
    }

    /// `Ask: <request>` and a newline; empty when the failure needs nobody's hands.
    static func askText(_ ask: String?) -> String {
        guard let ask, !ask.isEmpty else { return "" }
        return "Ask: \(TerminalText.line(ask, cap: TerminalText.maxErrorCharacters, keepsTab: false))\n"
    }

    /// `Error: <message>` and a newline, with control and bidi characters escaped, continuation lines indented and at most 4 KiB shown.
    static func errorText(_ message: String) -> String {
        "Error: \(TerminalText.block(TerminalText.capped(message, cap: TerminalText.maxErrorCharacters)))\n"
    }

    /// `Try: <hint>` and a newline, dim on a terminal; empty when there is no hint or the message already names it.
    static func hintText(_ hint: String?, message: String, style: TerminalStyle) -> String {
        guard let hint, !hint.isEmpty, !message.contains(hint) else { return "" }
        let line = "Try: \(TerminalText.line(hint, cap: TerminalText.maxErrorCharacters, keepsTab: false))"
        return (style.colours ? style.dim(line) : line) + "\n"
    }

    static func deviceArgument(in arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument == "--device", index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix("--device=") { return String(argument.dropFirst("--device=".count)) }
        }
        return nil
    }
}
