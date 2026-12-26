import Darwin
import Foundation

/// One Offsider command's turn at reading a simulator, as two reads at once can each lose elements. It is apart from the device's input lock, so a command holding that one still reads.
/// A read that finds the turn held too long goes ahead beside it, and both can tell they were not alone.
public final class ReadTurn: @unchecked Sendable {
    public static let pollInterval: Duration = .milliseconds(5)
    /// A turn whose latest try at a read began longer ago than this no longer holds the others up: a try gets 5 s to open its session, then has a tree to read.
    public static let holdLimit: TimeInterval = 8
    /// The longest one read waits, however many are ahead of it: past the 14 s a read of a starting simulator can take, inside the 30 s limit on one.
    public static let waitLimit: TimeInterval = 15
    static let shortestWait: TimeInterval = 0.25

    /// Held exclusively for a turn, its modification time the start of the turn's latest read; a read going ahead beside one holds `beside` shared and adds a byte to it, which the turn's holder looks for.
    private var turn: Int32
    private var beside: Int32
    /// False for a read that went ahead beside the turn.
    private let isHolder: Bool
    private let startedAlone: Bool

    private init(turn: Int32, beside: Int32, isHolder: Bool, startedAlone: Bool) {
        self.turn = turn
        self.beside = beside
        self.isHolder = isHolder
        self.startedAlone = startedAlone
    }

    deinit { finish() }

    /// Waits for the turn, polling without blocking. A holder past `holdLimit`, or a wait past `waitLimit`, ends the wait with a read beside the others.
    public static func take(
        _ key: DeviceLockKey,
        root: String = OffsiderPrivateDirectory.root,
        holdLimit: TimeInterval = ReadTurn.holdLimit,
        waitLimit: TimeInterval = ReadTurn.waitLimit,
        now: @Sendable () -> Date = { Date() },
        uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> ReadTurn {
        let directory = try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.locksDirectoryName, root: root)
        let path = (directory as NSString).appendingPathComponent(key.fileName)
        let turn = try OffsiderPrivateDirectory.openPrivateFile(path + ".read")
        let beside: Int32
        do {
            beside = try OffsiderPrivateDirectory.openPrivateFile(path + ".beside")
        } catch {
            Darwin.close(turn)
            throw error
        }
        do {
            let asked = uptime()
            while !(try lock(turn, LOCK_EX | LOCK_NB, path: path)) {
                let waited = uptime() - asked
                // A turn just taken shows the last one's time for a moment, so its age counts only after a short wait.
                let isStuck = waited >= shortestWait && latestRead(turn).map { now().timeIntervalSince($0) > holdLimit } == true
                if isStuck || waited > waitLimit {
                    _ = try lock(beside, LOCK_SH, path: path)
                    let mark: [UInt8] = [1]
                    _ = unsafe pwrite(beside, mark, 1, size(of: beside))
                    return ReadTurn(turn: turn, beside: beside, isHolder: false, startedAlone: false)
                }
                try await sleep(pollInterval)
            }
            futimes(turn, nil)
            // Taking it alone proves nobody reads beside this turn yet, and clears the marks of those before it.
            let alone = try lock(beside, LOCK_EX | LOCK_NB, path: path)
            if alone {
                _ = ftruncate(beside, 0)
                _ = flock(beside, LOCK_UN)
            }
            return ReadTurn(turn: turn, beside: beside, isHolder: true, startedAlone: alone)
        } catch {
            Darwin.close(turn)
            Darwin.close(beside)
            throw error
        }
    }

    /// False when another command read beside this turn at any time so far, so what it read can lack elements.
    public var isAlone: Bool {
        startedAlone && beside >= 0 && Self.size(of: beside) == 0
    }

    /// Another read of the same turn begins, or another try at one, so the turn is not stuck.
    public func renew() {
        guard isHolder, turn >= 0 else { return }
        futimes(turn, nil)
    }

    /// Idempotent; the files stay, as unlinking a `flock` file races with the next opener.
    public func finish() {
        guard turn >= 0 else { return }
        // Closing alone leaves a lock held while a child mid-`posix_spawn` on another thread still shares this open file.
        for descriptor in [beside, turn] {
            _ = flock(descriptor, LOCK_UN)
            Darwin.close(descriptor)
        }
        (turn, beside) = (-1, -1)
    }

    private static func lock(_ descriptor: Int32, _ operation: Int32, path: String) throws -> Bool {
        while flock(descriptor, operation) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK { return false }
            throw PrivateDirectoryError(.system(operation: "flock", code: errno), path: path)
        }
        return true
    }

    private static func latestRead(_ descriptor: Int32) -> Date? {
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private static func size(of descriptor: Int32) -> off_t {
        var info = stat()
        return unsafe fstat(descriptor, &info) == 0 ? info.st_size : 1
    }
}
