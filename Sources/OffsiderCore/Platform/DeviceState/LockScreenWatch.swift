import Foundation

public enum LockScreenWatch {
    public static let polls = 6
    public static let poll: Duration = .milliseconds(250)

    public static func settle(
        _ first: AwakeReading, sleep: (Duration) async throws -> Void, read: () async throws -> AwakeReading?
    ) async throws -> AwakeReading {
        var latest = first
        for _ in 1...polls {
            try await sleep(poll)
            guard let reading = try await read() else { continue }
            latest = reading
            if !reading.isUsable || first.coveredLock != .hidden && reading.coveredLock == .hidden { break }
        }
        return latest
    }
}
