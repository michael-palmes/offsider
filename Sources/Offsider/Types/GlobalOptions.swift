import ArgumentParser
import OffsiderCore

/// What every command takes, lifted out of the line by `GlobalArguments` before the command parses, so each replaces a variable or a wrapper in one plain call.
struct GlobalOptions: ParsableArguments {
    static let deadlineRange: ClosedRange<Double> = 1...86_400

    @Option(
        name: .customLong("lease"),
        help: ArgumentHelp("The lease label that counts as this session's, in place of OFFSIDER_LEASE (which it beats).", valueName: DeviceLease.labelValueName)
    )
    var lease: String?

    @Option(
        name: .customLong("deadline"),
        help: ArgumentHelp(
            "End the command after this many seconds (1 to 86400) with exit 124 (deadline_exceeded), cleaning up as Ctrl+C does; in place of a timeout wrapper.",
            valueName: "seconds"
        )
    )
    var deadline: Double?

    @Option(
        name: .customLong("session-idle"),
        help: ArgumentHelp(
            "Keep the warm session this command starts or uses for this many idle seconds (1 to 3600; a phone in personal use, at most its default), in place of the OFFSIDER_*_SESSION_IDLE variables (which it beats).",
            valueName: "seconds"
        )
    )
    var sessionIdle: String?

    @Flag(name: .customLong("timings"), help: "Print where the command spent its time on stderr, as OFFSIDER_TIMINGS=1 does.")
    var timings = false

    func validate() throws {
        if let lease, DeviceLease.validLabel(lease) == nil {
            throw ValidationError(DeviceLease.labelRefusal(lease).replacingOccurrences(of: "--label", with: "--lease"))
        }
        if let deadline, !(deadline.isFinite && Self.deadlineRange.contains(deadline)) {
            throw ValidationError("--deadline must be from 1 to 86400 seconds.")
        }
        if let sessionIdle, SessionIdleOption.seconds(sessionIdle) == nil {
            throw ValidationError("--session-idle must be a whole number from 1 to 3600 seconds.")
        }
    }

    /// The global words of `arguments`, parsed, and the rest for the command.
    static func lift(_ arguments: [String]) throws -> (options: GlobalOptions, rest: [String]) {
        let split = GlobalArguments.split(arguments)
        do {
            return (try parse(split.global), split.rest)
        } catch {
            throw CLIError(errorDescription: message(for: error), reason: .usage, hint: "offsider --help")
        }
    }

    /// Hands each value to whatever reads its variable, so the flag and the variable behave the same.
    func apply(choosing: (Int?) -> Void = { SessionIdleOption.chosen = $0 }) {
        DeviceLeaseRules.optionLabel = lease.flatMap(DeviceLease.validLabel)
        PhaseTimings.optionSet = timings
        let seconds = sessionIdle.flatMap(SessionIdleOption.seconds)
        choosing(seconds)
        if let seconds { SessionIdleOption.apply(seconds) }
    }
}
