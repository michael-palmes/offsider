import Darwin
import Synchronization

/// How a command's own stop handler ends the process: as the signal would have, or with the deadline's code once `--deadline` sent the stop.
public enum StopExit {
    public static let deadlinePassed = Atomic<Bool>(false)

    /// Writes the deadline's error once, before the exit; set by the executable, which owns the error output.
    nonisolated(unsafe) public static var reportDeadline: @Sendable () -> Void = {}

    public static var hasDeadlinePassed: Bool { deadlinePassed.load(ordering: .acquiring) }

    public static func status(afterStop status: Int32) -> Int32 {
        hasDeadlinePassed ? OffsiderExitCode.deadlineExceeded.rawValue : status
    }

    public static func end(status: Int32) -> Never {
        if hasDeadlinePassed { reportDeadline() }
        Darwin.exit(self.status(afterStop: status))
    }
}
