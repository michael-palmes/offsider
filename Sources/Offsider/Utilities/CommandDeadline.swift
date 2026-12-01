import Darwin
import Foundation
import OffsiderCore
import Synchronization

/// `--deadline`: once the time is up the command stops as Ctrl+C would stop it, then ends with exit 124 (`deadline_exceeded`); a command still running after its grace is ended from the timer.
final class CommandDeadline: @unchecked Sendable {
    static let grace: TimeInterval = 10
    /// A command that hears SIGTERM bounds its own stop, as `record-video` does its loop and save (45 s), so the timer waits longer for it.
    static let stopHandlerGrace: TimeInterval = 60

    let seconds: TimeInterval
    private let grace: TimeInterval
    private let stopHandlerGrace: TimeInterval
    private let queue = DispatchQueue(label: "offsider.command-deadline")
    private var timer: DispatchSourceTimer?
    private let task = Mutex<Task<Void, any Error>?>(nil)
    private let reported = Atomic<Bool>(false)
    /// The command came to its own end after the stop, so its output stands and only the error line is added.
    private let completed = Atomic<Bool>(false)
    /// True when a stop handler heard the stop.
    private let stop: @Sendable (CommandDeadline) -> Bool
    private let end: @Sendable (CommandDeadline) -> Void

    init(
        seconds: TimeInterval, grace: TimeInterval = CommandDeadline.grace, stopHandlerGrace: TimeInterval = CommandDeadline.stopHandlerGrace,
        stop: @escaping @Sendable (CommandDeadline) -> Bool = { $0.stopAsInterrupted() },
        end: @escaping @Sendable (CommandDeadline) -> Void = { $0.reportAndExit() }
    ) {
        self.seconds = seconds
        self.grace = grace
        self.stopHandlerGrace = stopHandlerGrace
        self.stop = stop
        self.end = end
    }

    var hasPassed: Bool { StopExit.hasDeadlinePassed }

    static func message(seconds: TimeInterval, command: String?) -> String {
        let name = command.map { "offsider \($0)" } ?? "offsider"
        return "\(name) passed its --deadline of \(String(format: "%g", seconds)) s and was stopped."
    }

    var message: String { Self.message(seconds: seconds, command: ErrorReporter.context.command) }

    /// Starts the clock, from the time the line was read.
    func arm() {
        StopExit.reportDeadline = { [weak self] in self?.reportAndRecord() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler { [weak self] in self?.fire() }
        self.timer = timer
        timer.resume()
    }

    func fire() {
        guard !StopExit.deadlinePassed.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let heard = stop(self)
        queue.asyncAfter(deadline: .now() + (heard ? stopHandlerGrace : grace)) { [self] in end(self) }
    }

    /// Runs the command as a task this deadline can cancel; past the deadline its own end, success or failure, becomes `deadline_exceeded`.
    @MainActor
    func running(_ body: @escaping @MainActor () async throws -> Void) async throws {
        if hasPassed { throw DeadlineExceeded(message: message) }
        let child = Task { @MainActor in try await body() }
        task.withLock { $0 = child }
        defer { task.withLock { $0 = nil } }
        do {
            try await child.value
        } catch {
            if hasPassed { throw DeadlineExceeded(message: message) }
            throw error
        }
        if hasPassed {
            completed.store(true, ordering: .releasing)
            throw DeadlineExceeded(message: message)
        }
    }

    /// A command that hears SIGTERM, such as `record-video`, gets it and stops as it would on Ctrl+C; any other is cancelled, so the command's scope still closes its sessions and locks.
    func stopAsInterrupted() -> Bool {
        switch Self.termDisposition() {
        case .default:
            task.withLock { $0?.cancel() }
            return false
        case .ignoredForSource:
            kill(getpid(), SIGTERM)
            return true
        case .handler:
            reportAndRecord()
            kill(getpid(), SIGTERM)
            return true
        }
    }

    enum Disposition: Equatable {
        case `default`
        /// Ignored at the signal, as a dispatch signal source does while it listens.
        case ignoredForSource
        /// A handler that ends the process itself, such as a prompt's, so the error is written first.
        case handler
    }

    static func termDisposition() -> Disposition {
        var action = sigaction()
        _ = sigaction(SIGTERM, nil, &action)
        switch unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) {
        case 0: return .default
        case 1: return .ignoredForSource
        default: return .handler
        }
    }

    /// The error lines, once, however many paths reach the end.
    func report() {
        guard !reported.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let payload = ErrorPayload(reason: .deadlineExceeded, message: message, hint: nil)
        if !completed.load(ordering: .acquiring) { ErrorReporter.writeEnvelopeIfWanted(payload) }
        ErrorReporter.writeErrorLine(payload.message)
    }

    func reportAndRecord() {
        report()
        CommandScope.current.audit.finish(exit: OffsiderExitCode.deadlineExceeded.rawValue, reason: FailureReason.deadlineExceeded.rawValue)
    }

    func reportAndExit() -> Never {
        reportAndRecord()
        Darwin.exit(OffsiderExitCode.deadlineExceeded.rawValue)
    }
}

struct DeadlineExceeded: OffsiderFailure, LocalizedError {
    let message: String
    var reason: FailureReason { .deadlineExceeded }
    var failureMessage: String { message }
    var errorDescription: String? { message }
}
