import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

/// Time that moves only when a waiting read sleeps, counting the sleeps.
private final class WaitClock: @unchecked Sendable {
    private let lock = NSLock()
    private var elapsed: TimeInterval = 0
    private var slept = 0
    /// Runs after each sleep, given how many there have been.
    var onSleep: (@Sendable (Int) -> Void)?

    var uptime: TimeInterval { lock.withLock { elapsed } }
    var sleeps: Int { lock.withLock { slept } }

    func sleep(_ duration: Duration) {
        let count = lock.withLock {
            elapsed += duration / .seconds(1)
            slept += 1
            return slept
        }
        onSleep?(count)
    }
}

@Suite("Turns at reading a simulator")
struct ReadTurnTests {
    static let key = DeviceLockKey(platform: .ios, id: "00000000-0000-0000-0000-000000000001")

    private static func withRoot(_ body: (String) async throws -> Void) async throws {
        let root = try makePrivateLockRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try await body(root)
    }

    /// A turn asked for on `clock`, whose wall clock moves with it.
    private static func take(_ root: String, _ clock: WaitClock = WaitClock(), key: DeviceLockKey = key) async throws -> ReadTurn {
        let started = Date()
        return try await ReadTurn.take(key, root: root, now: { started.addingTimeInterval(clock.uptime) }, uptime: { clock.uptime }, sleep: { clock.sleep($0) })
    }

    @Test("a second read waits until the first ends, then reads alone")
    func waitsItsTurn() async throws {
        try await Self.withRoot { root in
            let first = try await Self.take(root)
            let clock = WaitClock()
            clock.onSleep = { if $0 == 7 { first.finish() } }

            let second = try await Self.take(root, clock)
            defer { second.finish() }
            #expect(clock.sleeps == 7)
            #expect(second.isAlone)
        }
    }

    @Test("a read with nothing beside it never sleeps, nor does one on another simulator")
    func aloneCostsNothing() async throws {
        try await Self.withRoot { root in
            let clock = WaitClock()
            let first = try await Self.take(root, clock)
            defer { first.finish() }
            let elsewhere = try await Self.take(root, clock, key: DeviceLockKey(platform: .ios, id: "00000000-0000-0000-0000-000000000002"))
            defer { elsewhere.finish() }
            #expect(clock.sleeps == 0)
            #expect(first.isAlone && elsewhere.isAlone)
        }
    }

    @Test("a hung read holds the next one up for the hold limit, not for good, and both then know they were not alone")
    func hungReadIsPassed() async throws {
        try await Self.withRoot { root in
            let hung = try await Self.take(root)
            defer { hung.finish() }
            #expect(hung.isAlone)

            let clock = WaitClock()
            let next = try await Self.take(root, clock)
            defer { next.finish() }
            #expect(clock.uptime > ReadTurn.holdLimit - 0.5 && clock.uptime < ReadTurn.holdLimit + 0.5)
            #expect(!next.isAlone)
            #expect(!hung.isAlone)
        }
    }

    @Test("a turn that goes on reading is waited for past the hold limit, up to the longest wait")
    func busyTurnIsWaitedFor() async throws {
        try await Self.withRoot { root in
            let busy = try await Self.take(root)
            defer { busy.finish() }
            let clock = WaitClock()
            // The wall clock stands still, as each read of the turn beginning sets its time to now.
            let next = try await ReadTurn.take(Self.key, root: root, now: { Date() }, uptime: { clock.uptime }, sleep: { clock.sleep($0); busy.renew() })
            defer { next.finish() }
            #expect(clock.uptime >= ReadTurn.waitLimit && clock.uptime < ReadTurn.waitLimit + 0.5)
            #expect(!next.isAlone)
        }
    }

    @Test("a turn just taken is not passed for the age of the one before it")
    func oldTimeIsNotStuck() async throws {
        try await Self.withRoot { root in
            let first = try await Self.take(root)
            defer { first.finish() }
            let file = "\(root)/locks/\(Self.key.fileName).read"
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: file)
            let clock = WaitClock()
            clock.onSleep = { if $0 == 2 { first.renew() }; if $0 == 60 { first.finish() } }
            let second = try await Self.take(root, clock)
            defer { second.finish() }
            #expect(clock.sleeps == 60)
            #expect(second.isAlone)
        }
    }

    @Test("a turn taken while an overtaking read is still going is not alone, and the one after both is")
    func marksClear() async throws {
        try await Self.withRoot { root in
            let hung = try await Self.take(root)
            let beside = try await Self.take(root)
            hung.finish()

            let next = try await Self.take(root)
            #expect(!next.isAlone)
            next.finish()
            beside.finish()

            let last = try await Self.take(root)
            defer { last.finish() }
            #expect(last.isAlone)
        }
    }

    @Test("a cancelled wait ends at once and leaves nothing held")
    func cancelledWait() async throws {
        try await Self.withRoot { root in
            let first = try await Self.take(root)
            await #expect(throws: CancellationError.self) {
                _ = try await ReadTurn.take(Self.key, root: root, sleep: { _ in throw CancellationError() })
            }
            first.finish()
            let clock = WaitClock()
            let next = try await Self.take(root, clock)
            defer { next.finish() }
            #expect(clock.sleeps == 0 && next.isAlone)
        }
    }
}

@Suite("One command's reads of a simulator")
@MainActor
struct SimulatorReadsTests {
    /// Turns taken in a private folder, counted, and polled every millisecond at most.
    final class Turns: @unchecked Sendable {
        let root: String
        private let lock = NSLock()
        private var count = 0
        private var waits = 0

        init() throws { root = try makePrivateLockRoot() }

        var taken: Int { lock.withLock { count } }
        var polls: Int { lock.withLock { waits } }

        func remove() { try? FileManager.default.removeItem(atPath: root) }

        func take(_ key: DeviceLockKey) async throws -> ReadTurn {
            lock.withLock { count += 1 }
            return try await ReadTurn.take(key, root: root, sleep: { _ in
                self.lock.withLock { self.waits += 1 }
                try await Task.sleep(for: .milliseconds(1))
            })
        }
    }

    private static func withTurns(_ body: (Turns) async throws -> Void) async throws {
        let turns = try Turns()
        defer { turns.remove() }
        try await SimulatorReads.$take.withValue({ try await turns.take($0) }) { try await body(turns) }
    }

    @Test("a read inside another, and one beside it, share the turn, so a command never waits on itself")
    func sharesOneTurn() async throws {
        try await Self.withTurns { turns in
            let udid = UUID().uuidString
            try await SimulatorReads.turn(at: udid) { outer in
                async let left: Void = SimulatorReads.turn(at: udid) { _ in try await Task.sleep(for: .milliseconds(5)) }
                async let right: Void = SimulatorReads.turn(at: udid) { inner in
                    #expect(inner === outer)
                    try await Task.sleep(for: .milliseconds(5))
                }
                _ = try await (left, right)
                #expect(outer.isAlone)
            }
            #expect(turns.taken == 1 && turns.polls == 0)

            try await SimulatorReads.turn(at: udid) { _ in }
            #expect(turns.taken == 2 && turns.polls == 0, "the turn ended with its last read")
        }
    }

    @Test("two reads begun together take one turn between them")
    func beginTogether() async throws {
        try await Self.withTurns { turns in
            let udid = UUID().uuidString
            async let left: Void = SimulatorReads.turn(at: udid) { _ in try await Task.sleep(for: .milliseconds(20)) }
            async let right: Void = SimulatorReads.turn(at: udid) { _ in try await Task.sleep(for: .milliseconds(20)) }
            _ = try await (left, right)
            #expect(turns.taken == 1 && turns.polls == 0)
        }
    }

    @Test("a command that holds the simulator for its input reads at once")
    func readsUnderTheInputLock() async throws {
        try await Self.withTurns { turns in
            let udid = UUID().uuidString
            let input = try await DeviceLock.acquire(DeviceLockKey(platform: .ios, id: udid), command: "tap", wait: nil, root: turns.root)
            defer { input.release() }
            let alone = try await SimulatorReads.turn(at: udid) { $0.isAlone }
            #expect(alone && turns.polls == 0)
        }
    }

    @Test("another command's read is waited for, and a failed read ends its turn", .timeLimit(.minutes(1)))
    func waitsForAnotherCommand() async throws {
        try await Self.withTurns { turns in
            let udid = UUID().uuidString
            let other = try await ReadTurn.take(DeviceLockKey(platform: .ios, id: udid), root: turns.root)
            async let release: Void = { while turns.polls == 0 { try await Task.sleep(for: .milliseconds(1)) }; other.finish() }()
            await #expect(throws: CLIError.self) {
                try await SimulatorReads.turn(at: udid) { _ in throw CLIError(errorDescription: "no answer") }
            }
            _ = try await release
            #expect(turns.polls > 0)

            let polls = turns.polls
            #expect(try await SimulatorReads.turn(at: udid) { $0.isAlone })
            #expect(turns.polls == polls)
        }
    }

    @Test("each new try at a read that found no session, or lost its service, renews the turn, so a slow start is never read beside", arguments: [true, false])
    func newTriesRenew(starting: Bool) async throws {
        try await Self.withTurns { turns in
            let udid = UUID().uuidString
            let file = "\(turns.root)/locks/\(DeviceLockKey(platform: .ios, id: udid).fileName).read"
            let old = Date(timeIntervalSinceNow: -ReadTurn.holdLimit - 1)
            var ages: [TimeInterval] = []
            func read() async throws {
                let began = try #require(try FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date)
                ages.append(Date().timeIntervalSince(began))
                guard ages.count == 1 else { return }
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file)
                throw starting
                    ? NSError(domain: "com.facebook.FBSimulatorControl.AccessibilityBootstrap", code: 4)
                    : NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Channel disconnected"])
            }
            try await SimulatorReads.turn(at: udid) { _ in
                if starting {
                    try await AccessibilityFetcher.retryingStartupFailure(simulatorUDID: udid, frontmost: true, logger: OffsiderLogger(), sleep: { _ in }, operation: read)
                } else {
                    let dependencies = AccessibilityRecoveryDependencies(runProcess: { _, _, _ in 0 }, wait: { _ in })
                    try await AccessibilityFetcher.retryingAfterTestManagerRecovery(simulatorUDID: udid, logger: OffsiderLogger(), dependencies: dependencies, operation: read)
                }
            }
            #expect(ages.count == 2 && ages.allSatisfy { $0 < ReadTurn.holdLimit })
        }
    }

    @Test("a turn that cannot be taken never fails the read, which then counts as not alone; a cancelled one does")
    func noTurn() async throws {
        let udid = UUID().uuidString
        let alone = try await SimulatorReads.$take.withValue({ _ in throw PrivateDirectoryError(.system(operation: "open", code: EACCES), path: "/private") }) {
            try await SimulatorReads.turn(at: udid) { $0.isAlone }
        }
        #expect(!alone)
        await #expect(throws: CancellationError.self) {
            try await SimulatorReads.$take.withValue({ _ in throw CancellationError() }) {
                try await SimulatorReads.turn(at: udid) { _ in }
            }
        }
    }
}
