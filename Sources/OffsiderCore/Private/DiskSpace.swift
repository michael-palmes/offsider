import Darwin
import Foundation

/// The disk holding a capture has too little room left; nothing was written.
public struct DiskFull: Error, Equatable, Sendable {
    public let path: String
    /// Bytes free when checked; nil when the write itself failed with ENOSPC.
    public let freeBytes: Int64?

    public init(path: String, freeBytes: Int64?) {
        self.path = path
        self.freeBytes = freeBytes
    }
}

extension DiskFull: OffsiderFailure {
    public var reason: FailureReason { .diskFull }

    public var failureMessage: String {
        let free = freeBytes.map { "Only \(DiskSpace.gigabytes($0)) is free on the disk holding \(path), and captures stop below \(DiskSpace.gigabytes(DiskSpace.captureMinimum))" }
            ?? "The disk holding \(path) is full"
        return "\(free). Free space, such as old run folders or simulators you no longer use, then retry."
    }

    public var hint: String? { "offsider doctor" }
}

extension DiskFull: LocalizedError, CustomStringConvertible {
    public var errorDescription: String? { failureMessage }
    public var description: String { failureMessage }
}

/// One `statfs` before a capture write, so a night-long run stops with `disk_full` instead of filling the disk.
public enum DiskSpace {
    /// About 2 GB, so the simulator and the Mac keep room to run.
    public static let captureMinimum: Int64 = 2_000_000_000

    /// Bytes available to this user on the volume holding `path`, or its nearest existing parent; nil when it cannot be read.
    public static func free(at path: String) -> Int64? {
        var target = path
        var info = statfs()
        while unsafe statfs(target, &info) != 0 {
            let parent = (target as NSString).deletingLastPathComponent
            guard errno == ENOENT, parent != target, !parent.isEmpty else { return nil }
            target = parent
        }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }

    /// Throws `DiskFull` when the volume holding `path` has less than `minimum` free; an unreadable volume is let through to the write, which reports its own error.
    public static func requireRoom(at path: String, minimum: Int64 = captureMinimum, free: (String) -> Int64? = DiskSpace.free) throws {
        guard let available = free(path), available < minimum else { return }
        throw DiskFull(path: (path as NSString).deletingLastPathComponent, freeBytes: available)
    }

    /// `1.4 GB`, in decimal gigabytes as Finder shows them.
    public static func gigabytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / 1_000_000_000
        return unsafe value >= 10 || value == value.rounded() ? "\(Int(value.rounded())) GB" : String(format: "%.1f GB", value)
    }
}

/// The private `captures/` folder, where unnamed captures from a git checkout go: files there are kept for a day.
public enum CapturesFolder {
    public static let keepFor: TimeInterval = 86_400
    /// How often `pruneIfDue` scans, so a capture does not list the folder every time.
    public static let pruneEvery: TimeInterval = 3_600
    static let stampName = ".pruned"

    /// `prune`, at most once per `pruneEvery`, marked by a stamp file in the folder; returns how many it removed.
    @discardableResult
    public static func pruneIfDue(_ directory: String, now: Date = Date(), uid: uid_t = getuid()) -> Int {
        let stamp = (directory as NSString).appendingPathComponent(stampName)
        var info = stat()
        let statted = unsafe lstat(stamp, &info)
        let fresh = statted == 0 && (info.st_mode & S_IFMT) == S_IFREG && now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec) < pruneEvery
        guard !fresh else { return 0 }
        unsafe unlink(stamp)
        let descriptor = unsafe open(stamp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        if descriptor >= 0 {
            close(descriptor)
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: stamp)
        }
        return prune(directory, now: now, uid: uid)
    }

    /// Removes this user's regular files in `directory` last changed before `now - keepFor`; links, folders and others' files stay. Returns how many it removed.
    @discardableResult
    public static func prune(_ directory: String, now: Date = Date(), uid: uid_t = getuid()) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return 0 }
        let cutoff = now.timeIntervalSince1970 - keepFor
        var removed = 0
        for name in names {
            let path = (directory as NSString).appendingPathComponent(name)
            var info = stat()
            guard unsafe lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == uid,
                  TimeInterval(info.st_mtimespec.tv_sec) < cutoff else { continue }
            if unsafe unlink(path) == 0 { removed += 1 }
        }
        return removed
    }
}
