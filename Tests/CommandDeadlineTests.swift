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
        let result = await #expect(processExitsWith: .exitCode(124), observing: [\.standardOutputContent, \.standardErrorContent]) { @MainActor in
            ErrorReporter.context = ErrorReporter.Context(command: "wait", wantsJSON: true, device: nil)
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
                if deadline.hasPassed { deadline.reportAndExit() }
                ErrorReporter.exit(error)
            }
        }
        let stderr = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(stderr.contains("cancelled"), "\(stderr)")
        #expect(stderr.contains("offsider wait passed its --deadline of 0.2 s and was stopped"), "\(stderr)")
        let stdout = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(stdout.contains("\"reason\":\"deadline_exceeded\""), "a command with no output of its own gets the error object: \(stdout)")
    }

    @Test("a command that hears SIGTERM gets it at the deadline and stops as on Ctrl+C, then ends with exit 124")
    func stopSignalAtTheDeadline() async {
        let result = await #expect(processExitsWith: .exitCode(124), observing: [\.standardOutputContent, \.standardErrorContent]) { @MainActor in
            ErrorReporter.context = ErrorReporter.Context(command: "record-video", wantsJSON: true, device: nil)
            let stopped = Mutex(false)
            let observer = SignalObserver(signals: [SIGTERM], queue: DispatchQueue(label: "test.stop")) {
                stopped.withLock { $0 = true }
            }
            let deadline = CommandDeadline(seconds: 0.2, grace: 0.1, stopHandlerGrace: 30)
            deadline.arm()
            do {
                try await deadline.running {
                    while !stopped.withLock({ $0 }) { usleep(10_000) }
                    FileHandle.standardOutput.write(Data("{\"saved\":true}\n".utf8))
                }
            } catch {
                observer.invalidate()
                if deadline.hasPassed { deadline.reportAndExit() }
                ErrorReporter.exit(error)
            }
        }
        let stderr = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(stderr.contains("passed its --deadline"), "\(stderr)")
        let stdout = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(stdout == "{\"saved\":true}\n", "the command's own object stands alone on stdout: \(stdout)")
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
