import Foundation
import OffsiderCore

/// This command's turns at reading simulators. Its reads that nest or run side by side share one, so it never waits on itself, whatever lock it holds for input.
@MainActor
enum SimulatorReads {
    /// One turn, for as long as any read of this command uses it.
    final class Turn {
        fileprivate let taken: ReadTurn?
        fileprivate var users = 1

        fileprivate init(_ taken: ReadTurn?) { self.taken = taken }

        /// False when another command read beside this turn, or none could be taken, so what was read can lack elements.
        var isAlone: Bool { taken?.isAlone == true }
    }

    typealias Taker = @Sendable (DeviceLockKey) async throws -> ReadTurn

    /// Tests bind their own, so none waits on this Mac's commands.
    @TaskLocal static var take: Taker = { try await ReadTurn.take($0) }

    private static var held: [String: Turn] = [:]
    private static var taking: Set<String> = []

    /// Runs `read` in a turn at `udid`, waiting for another command's reads to end first. A turn that cannot be taken is no reason to fail: the read goes ahead and is not alone.
    static func turn<T>(at udid: String, _ read: (Turn) async throws -> T) async throws -> T {
        let turn = try await begin(udid)
        defer { end(turn, udid) }
        return try await read(turn)
    }

    /// A read of this command's turn at `udid` begins another try, so other commands go on waiting for it.
    static func triesAgain(at udid: String) {
        held[udid]?.taken?.renew()
    }

    private static func begin(_ udid: String) async throws -> Turn {
        while true {
            if let turn = held[udid] {
                turn.users += 1
                turn.taken?.renew()
                return turn
            }
            if taking.insert(udid).inserted {
                defer { taking.remove(udid) }
                let taken: ReadTurn?
                do {
                    taken = try await Timings.measure("read-turn") {
                        try await DeviceWatchdog.uncounted(upTo: ReadTurn.waitLimit) { try await take(DeviceLockKey(platform: .ios, id: udid)) }
                    }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    taken = nil
                }
                let turn = Turn(taken)
                held[udid] = turn
                return turn
            }
            try await Task.sleep(for: ReadTurn.pollInterval)
        }
    }

    private static func end(_ turn: Turn, _ udid: String) {
        turn.users -= 1
        guard turn.users == 0 else { return }
        held[udid] = nil
        turn.taken?.finish()
    }
}
