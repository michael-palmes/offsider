import Darwin
import Foundation
import OffsiderCore
import Synchronization
import Testing
@testable import Offsider

/// Each runs in its own process: a deadline that passes marks the whole process, as it does a real command.
@Suite("Command deadline")
struct CommandDeadlineTests {
    @Test("a command waiting on a cancellable call is cancelled at the deadline and ends with exit 124, deadline_exceeded")
    func cancelledAtTheDeadline() async {
        let result = await #expect(processExitsWith: .exitCode(124), observing: [\.standardErrorContent]) { @MainActor in
            let deadline = CommandDeadline(seconds: 0.2, grace: 30)
            deadline.arm()
            do {
                try await deadline.running {
                    do {
                        try await Task.sleep(for: .seconds(60))
                    } catch is CancellationError {
                        FileHandle.standardError.write(Data("cancelled\n".utf8))
                        throw CancellationError()
                    }
                }
            } catch {
                ErrorReporter.exit(error)
            }
        }
        let stderr = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(stderr.contains("cancelled"), "\(stderr)")
        #expect(stderr.contains("passed its --deadline of 0.2 s and was stopped"), "\(stderr)")
    }

    @Test("a command that hears SIGTERM gets it at the deadline and stops as on Ctrl+C, then ends with exit 124")
    func stopSignalAtTheDeadline() async {
        let result = await #expect(processExitsWith: .exitCode(124), observing: [\.standardErrorContent]) { @MainActor in
            let stopped = Mutex(false)
            let observer = SignalObserver(signals: [SIGTERM], queue: DispatchQueue(label: "test.stop")) {
                stopped.withLock { $0 = true }
            }
            let deadline = CommandDeadline(seconds: 0.2, grace: 0.1, stopHandlerGrace: 30)
            deadline.arm()
            do {
                try await deadline.running {
                    while !stopped.withLock({ $0 }) { usleep(10_000) }
                    FileHandle.standardError.write(Data("saved\n".utf8))
                }
            } catch {
                observer.invalidate()
                ErrorReporter.exit(error)
            }
        }
        let stderr = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(stderr.contains("saved"), "\(stderr)")
        #expect(stderr.contains("passed its --deadline"), "\(stderr)")
    }

    @Test("a command that never yields is ended from the timer once the grace runs out, with the same code and one error line")
    func endedAfterTheGrace() async {
        let result = await #expect(processExitsWith: .exitCode(124), observing: [\.standardErrorContent]) { @MainActor in
            let deadline = CommandDeadline(seconds: 0.2, grace: 0.3)
            deadline.arm()
            try? await deadline.running {
                while true { usleep(10_000) }
            }
        }
        let stderr = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(stderr.components(separatedBy: "passed its --deadline").count == 2, "\(stderr)")
    }

    @Test("a stop handler that ends the process itself ends it with the deadline's code once the deadline sent the stop")
    func stopHandlerUsesTheDeadlineCode() async {
        await #expect(processExitsWith: .exitCode(124)) { @MainActor in
            let deadline = CommandDeadline(seconds: 0.2, grace: 30)
            let exit = InterruptedExit(first: {})
            deadline.arm()
            try? await deadline.running { while true { usleep(10_000); await Task.yield() } }
            exit.invalidate()
        }
    }

    @Test("a command that finishes in time is untouched")
    @MainActor
    func finishesInTime() async throws {
        let deadline = CommandDeadline(seconds: 30, stop: { _ in Issue.record("stopped"); return false }, end: { _ in Issue.record("ended") })
        var ran = false
        try await deadline.running { ran = true }
        #expect(ran)
    }
}
