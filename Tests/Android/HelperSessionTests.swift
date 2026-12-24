import Foundation
import Testing
@testable import OffsiderAndroid

@Suite("Android helper session")
@MainActor
struct HelperSessionTests {
    static func start(_ device: FakeHelperDevice, log: @escaping AndroidLog = { _, _ in }) async throws -> HelperSession {
        try await HelperSession.start(
            client: AdbClient(endpoint: .defaultAdbServer, connector: device.server()),
            serial: FakeHelperDevice.serial,
            dex: FakeHelperDevice.dex,
            log: log
        )
    }

    /// The notes a session said, as stderr and `--json` `notes` would carry them.
    final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        var said: [String] { lock.withLock { lines } }

        var log: AndroidLog {
            { [self] level, message in
                guard level == .note else { return }
                lock.withLock { lines.append(message) }
            }
        }
    }

    static func read(_ session: HelperSession, within seconds: Int = 1) async throws -> HelperDump {
        try await session.request(.dump(HelperDumpOptions()), as: HelperDump.self, timeout: .seconds(seconds))
    }

    static func ids(_ device: FakeHelperDevice) -> [Int] {
        device.frames.compactMap { frame in
            frame.json.firstMatch(of: #/"id":(\d+)/#).flatMap { Int($0.1) }
        }
    }

    @Test("the first frame is hello with the ready line's token and protocol, and request ids increase")
    func helloFirst() async throws {
        let device = FakeHelperDevice()
        let session = try await Self.start(device)
        _ = try await session.dump()
        _ = try await session.dump()

        #expect(device.ops == ["hello", "dump", "dump"])
        #expect(device.frames.first?.json.contains(#""token":"token-1""#) == true)
        #expect(device.frames.first?.json.contains(#""protocol":3"#) == true)
        #expect(Self.ids(device) == [1, 2, 3])
        await session.close()
    }

    @Test("requests sent together go out one at a time, and each gets its own reply")
    func concurrentRequestsQueue() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "events" ? .ok(#"{"events":[]}"#) : nil }
        let session = try await Self.start(device)
        async let first = session.dump()
        async let second = session.events(waitingUpTo: .zero)
        async let third = session.dump()
        let (a, b, c) = try await (first, second, third)

        #expect(a.windows.count == 2 && b.isEmpty && c.windows.count == 2)
        #expect(device.ops.sorted() == ["dump", "dump", "events", "hello"])
        #expect(Self.ids(device) == [1, 2, 3, 4])
        await session.close()
    }

    @Test("the request lock goes to waiters in the order they asked")
    func queueIsFirstComeFirstServed() async {
        let queue = HelperRequestQueue()
        var order: [Int] = []
        await queue.acquire()
        let waiters = (1...3).map { number in
            Task { @MainActor in
                await queue.acquire()
                order.append(number)
                queue.release()
            }
        }
        for _ in 0..<5 { await Task.yield() }
        queue.release()
        for waiter in waiters { await waiter.value }
        #expect(order == [1, 2, 3])
    }

    @Test("paste goes only to a helper whose hello lists it")
    func pasteGatedOnOps() async throws {
        let listing = FakeHelperDevice()
        listing.answer = { _, op, _ in op == "paste" ? .ok(#"{"className":"android.widget.EditText","resourceId":"amount","inputType":2,"length":2}"#) : nil }
        let session = try await Self.start(listing)
        #expect(try await session.paste(expecting: nil)?.length == 2)
        #expect(listing.ops == ["hello", "paste"])
        await session.close()

        let older = FakeHelperDevice()
        older.helloOps = ["hello", "dump", "setText", "quit"]
        let oldSession = try await Self.start(older)
        #expect(try await oldSession.paste(expecting: nil) == nil)
        #expect(older.ops == ["hello"])
        await oldSession.close()
    }

    @Test("a dump keeps the display, the windows and the event cursor")
    func dumpState() async throws {
        let session = try await Self.start(FakeHelperDevice())
        let dump = try await session.dump()

        #expect(dump.windows.map(\.type) == ["system", "application"])
        #expect(session.display?.densityDpi == 420)
        #expect(session.windows == dump.windows)
        #expect(session.eventCursor == 3)
        #expect(session.ready.pid == 4001)
        await session.close()
    }

    @Test("inject sends sync steps and leaves the event cursor at the dump, so the next events wait wakes on the input's events")
    func injectKeepsCursor() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "events" ? .ok(#"{"events":[]}"#) : nil }
        let session = try await Self.start(device)
        _ = try await session.dump()
        let reply = try await session.inject([.object(["kind": .string("tap"), "x": .double(1), "y": .double(2)])], extraWait: .zero)
        _ = try await session.events(waitingUpTo: .zero)

        #expect(reply.steps == [HelperInjectReply.Step(dispatched: true, ms: 1)])
        #expect(reply.eventSeqBefore == 7)
        #expect(session.eventCursor == 3)
        let inject = try #require(device.frames.first { $0.op == "inject" })
        #expect(inject.json.contains(#""sync":true"#))
        #expect(device.frames.last?.json.contains(#""since":3"#) == true)
        await session.close()
    }

    @Test("an error reply to dump is an actionable error naming the device")
    func errorReply() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "dump" ? .error(code: "dump-failed", message: "getWindows returned null") : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) { try await session.dump() }
        #expect(error?.kind == .helperFailed)
        #expect(error?.message == "The UiAutomation helper could not read the screen of emulator-5556 (getWindows returned null). Retry; if it fails again, run `offsider doctor --device emulator-5556`.")
        await session.close()
    }

    @Test("a bye for idleness starts a new helper and resends, as often as it happens")
    func idleRestarts() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "dump" && process < 3 ? .bye("idle") : nil }
        let session = try await Self.start(device)

        let dump = try await session.dump()

        #expect(dump.generation == 1)
        #expect(device.startedProcesses == 3)
        #expect(device.ops == ["hello", "dump", "hello", "dump", "hello", "dump"])
        #expect(session.ready.pid == 4003)
        await session.close()
    }

    @Test("a helper lost before its reply is started again once; a second loss names session stop as the one fix")
    func lostTwice() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "dump" ? .hangUp : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) { try await session.dump() }
        #expect(error?.kind == .helperCrashed)
        #expect(error?.message == "The UiAutomation helper on emulator-5556 stopped (its socket closed before it answered `dump`), and one fresh start did not bring it back. Run `offsider session stop --device emulator-5556`, then retry.")
        #expect(error?.hint == "offsider session stop --device emulator-5556")
        #expect(device.startedProcesses == 2)
        #expect(device.ops == ["hello", "dump", "hello", "dump"])
        await session.close()
    }

    @Test("a helper whose connection to Android died says so and goes; the read is sent once more to a fresh one")
    func deadConnectionRestartsOnce() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "dump" && process == 1 ? .bye("crash") : nil }
        let session = try await Self.start(device)

        let dump = try await session.dump()

        #expect(dump.windows.count == 2)
        #expect(device.ops == ["hello", "dump", "hello", "dump"])
        #expect(session.ready.pid == 4002)
        await session.close()
    }

    @Test("a lost helper whose second start fails names session stop, and no third start is tried")
    func secondStartFails() async throws {
        let device = FakeHelperDevice(starts: [.ready, .exit(status: 5, stdout: #"{"ok":false,"error":{"code":"connect-failed","message":"UiAutomation connect failed","detail":null}}"#)])
        device.answer = { _, op, _ in op == "dump" ? .bye("crash") : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) { try await session.dump() }
        #expect(error?.kind == .helperCrashed)
        #expect(error?.message == "The UiAutomation helper on emulator-5556 stopped (it ended with crash: no request within 10000 ms), and one fresh start did not bring it back (it could not connect to UiAutomation: UiAutomation connect failed). Run `offsider session stop --device emulator-5556`, then retry.")
        #expect(error?.hint == "offsider session stop --device emulator-5556")
        #expect(device.startedProcesses == 2)
        await session.close()
    }

    @Test("one loss, or a crash bye, costs only a restart")
    func lostOnce() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "dump" && process == 1 ? .bye("crash") : nil }
        let session = try await Self.start(device)

        _ = try await session.dump()

        #expect(device.startedProcesses == 2)
        await session.close()
    }

    /// How a helper goes before it replies: its socket closes, or it says why.
    enum Loss: CaseIterable, Sendable {
        case hangUp, crash

        var answer: FakeHelperDevice.Answer { self == .hangUp ? .hangUp : .bye("crash") }
    }

    static let checkFirst = "The input may have reached the device, so Offsider did not send it again; check the screen with `offsider describe-ui --device emulator-5556` before retrying."

    @Test(
        "a tap, text, a paste or a slider move whose helper is lost before it replies is never sent again, and the error says to check the screen",
        arguments: ["inject", "setText", "paste", "setProgress"], Loss.allCases
    )
    func lostInputIsNotResent(op: String, loss: Loss) async throws {
        let device = FakeHelperDevice()
        device.answer = { process, asked, _ in asked == op && process == 1 ? loss.answer : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) {
            _ = try await session.request(HelperRequest(op: op, fields: [:]), as: HelperEmpty.self, timeout: .seconds(1))
        }

        #expect(error?.kind == .helperCrashed)
        #expect(error?.message.hasSuffix(Self.checkFirst) == true, "\(error?.message ?? "")")
        #expect(device.ops == ["hello", op])
        _ = try await Self.read(session)
        #expect(device.ops == ["hello", op, "hello", "dump"])
        await session.close()
    }

    @Test(
        "a request that changes nothing goes once more to a fresh helper when its own is lost before it replies",
        arguments: ["dump", "display", "screenshot", "ping", "events"], Loss.allCases
    )
    func lostReadIsSentAgain(op: String, loss: Loss) async throws {
        let device = FakeHelperDevice()
        device.answer = { process, asked, _ in asked == op ? (process == 1 ? loss.answer : .ok("{}")) : nil }
        let session = try await Self.start(device)

        _ = try await session.request(HelperRequest(op: op, fields: [:]), as: HelperEmpty.self, timeout: .seconds(1))

        #expect(device.ops == ["hello", op, "hello", op])
        await session.close()
    }

    @Test("text a helper never read, as it had already left for idleness, goes to a fresh one")
    func idleHelperNeverReadTheText() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "setText" ? (process == 1 ? .bye("idle") : .ok(#"{"length":2}"#)) : nil }
        let session = try await Self.start(device)

        #expect(try await session.setText("hi").length == 2)

        #expect(device.ops == ["hello", "setText", "hello", "setText"])
        await session.close()
    }

    @Test("a helper that never answers a read is ended by its pid, and a fresh one takes the read once more, with one helper_restarted note")
    func wedgedReadIsReplaced() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "dump" && process == 1 ? .silence : nil }
        let notes = Notes()
        let session = try await Self.start(device, log: notes.log)

        let dump = try await Self.read(session)
        _ = try await Self.read(session)

        #expect(dump.generation == 1)
        #expect(device.ops == ["hello", "dump", "hello", "dump", "dump"])
        #expect(device.endChecks == [4001])
        #expect(device.kills == [4001])
        let timeline = device.timeline
        let killed = try #require(timeline.firstIndex(of: "kill 4001"))
        let started = try #require(timeline.firstIndex(of: "start 2"))
        #expect(killed < started)
        #expect(!timeline.contains { $0.hasPrefix("unchecked") })
        #expect(session.ready.pid == 4002)
        #expect(notes.said == ["helper_restarted: the UiAutomation helper on emulator-5556 did not answer `dump` within 1 s, so Offsider ended it and started a fresh one."])
        await session.close()
    }

    @Test("a second helper that never answers in the same command is ended too, and the error names session stop; no third is started")
    func secondWedgeFails() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "dump" ? .silence : nil }
        let notes = Notes()
        let session = try await Self.start(device, log: notes.log)

        let error = await #expect(throws: AndroidError.self) { try await Self.read(session) }

        #expect(error?.kind == .helperTimedOut)
        #expect(error?.message == "The UiAutomation helper on emulator-5556 did not answer `dump` within 1 s, after Offsider had already replaced one that stopped answering in this command. The device may be overloaded: run `offsider session stop --device emulator-5556`, then retry when it responds.")
        #expect(error?.hint == "offsider session stop --device emulator-5556")
        #expect(device.startedProcesses == 2)
        #expect(device.kills == [4001, 4002])
        #expect(notes.said.count == 1)
        await session.close()
    }

    @Test("an inject a helper never answers is never sent again: the helper is ended, and the next request starts a fresh one")
    func wedgedInjectIsNotResent() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "inject" && process == 1 ? .silence : nil }
        let notes = Notes()
        let session = try await Self.start(device, log: notes.log)
        let tap: HelperValue = .object(["kind": .string("tap"), "x": .int(10), "y": .int(20)])

        let error = await #expect(throws: AndroidError.self) {
            _ = try await session.request(.inject([tap], sync: true), as: HelperInjectReply.self, timeout: .seconds(1))
        }

        #expect(error?.message == "The UiAutomation helper on emulator-5556 did not answer `inject` within 1 s. \(Self.checkFirst)")
        #expect(device.ops == ["hello", "inject"])
        #expect(device.kills == [4001])
        #expect(notes.said.isEmpty)

        try await session.ping()

        #expect(device.ops == ["hello", "inject", "hello", "ping"])
        #expect(notes.said.count == 1)
        await session.close()
    }

    @Test("text, a paste, a slider move or a wait for events a helper never answers is never sent again either", arguments: ["setText", "paste", "setProgress", "events"])
    func wedgedWriteIsNotResent(op: String) async throws {
        let device = FakeHelperDevice()
        device.answer = { process, asked, _ in asked == op && process == 1 ? .silence : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) {
            _ = try await session.request(HelperRequest(op: op, fields: [:]), as: HelperEmpty.self, timeout: .seconds(1))
        }

        #expect(error?.kind == .helperTimedOut)
        #expect(error?.message.hasSuffix(Self.checkFirst) == (op != "events"), "\(error?.message ?? "")")
        #expect(device.ops == ["hello", op])
        #expect(device.kills == [4001])
        _ = try await Self.read(session)
        #expect(device.ops == ["hello", op, "hello", "dump"])
        await session.close()
    }

    @Test("text the second silent helper of a command never answers still says to check the screen, after session stop")
    func secondWedgeOnText() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in (op == "dump" && process == 1) || op == "setText" ? .silence : nil }
        let session = try await Self.start(device)
        _ = try await Self.read(session)

        let error = await #expect(throws: AndroidError.self) {
            _ = try await session.request(.setText("hi"), as: HelperTextResult.self, timeout: .seconds(1))
        }

        #expect(error?.message.hasSuffix("Run `offsider session stop --device emulator-5556` first. \(Self.checkFirst)") == true, "\(error?.message ?? "")")
        #expect(error?.hint == "offsider session stop --device emulator-5556")
        #expect(device.ops == ["hello", "dump", "hello", "dump", "setText"])
        await session.close()
    }

    @Test("a slow replacement shortens the second try rather than giving the read up, and both tries still end within 28 s")
    func resendTime() {
        #expect(HelperSession.resendTime(after: .milliseconds(15_200), limit: .seconds(15)) == .seconds(10))
        #expect(HelperSession.resendTime(after: .milliseconds(18_500), limit: .seconds(15)) == .milliseconds(9_500))
        #expect(HelperSession.resendTime(after: .seconds(21), limit: .seconds(15)) == .seconds(7))
        #expect(HelperSession.resendTime(after: .seconds(22), limit: .seconds(15)) == nil)
        #expect(HelperSession.resendTime(after: .seconds(6), limit: .seconds(5)) == .seconds(5))
    }

    @Test("a read that times out is sent again even when ending its helper and freeing the slot take all the time they may")
    func replacementLimitsLeaveTimeToResend() {
        let slowest = HelperSession.dumpTimeout + HelperProcess.timeout + HelperSession.slotFreeWait
        #expect(HelperSession.resendTime(after: slowest, limit: HelperSession.dumpTimeout) != nil)
    }

    @Test("a pid that no longer runs the helper is never ended, and the read still goes to a fresh helper")
    func reusedPidIsLeftAlone() async throws {
        let device = FakeHelperDevice()
        device.answer = { process, op, _ in op == "dump" && process == 1 ? .silence : nil }
        device.foreignPids = [4001]
        let session = try await Self.start(device)

        _ = try await Self.read(session)

        #expect(device.endChecks == [4001])
        #expect(device.kills.isEmpty)
        #expect(!device.timeline.contains { $0.hasPrefix("unchecked") })
        #expect(session.ready.pid == 4002)
        await session.close()
    }

    @Test("a fresh start that finds the slot still held, as just after the old helper died, is tried again for a moment")
    func freshStartWaitsForTheSlot() async throws {
        let busy = #"{"ok":false,"error":{"code":"uiautomation-busy","message":"UiAutomation is busy","detail":"UiAutomationService already registered!"}}"#
        let device = FakeHelperDevice(starts: [.ready, .exit(status: 4, stdout: busy), .ready])
        device.answer = { process, op, _ in op == "dump" && process == 1 ? .silence : nil }
        let session = try await Self.start(device)

        _ = try await Self.read(session)

        #expect(device.startedProcesses == 3)
        #expect(session.ready.pid == 4003)
        await session.close()
    }

    @Test("a wedged helper whose replacement cannot start names session stop")
    func replacementFails() async throws {
        let device = FakeHelperDevice(starts: [.ready, .exit(status: 5, stdout: #"{"ok":false,"error":{"code":"connect-failed","message":"UiAutomation connect failed","detail":null}}"#)])
        device.answer = { _, op, _ in op == "dump" ? .silence : nil }
        let session = try await Self.start(device)

        let error = await #expect(throws: AndroidError.self) { try await Self.read(session) }

        #expect(error?.message == "The UiAutomation helper on emulator-5556 stopped (it did not answer `dump` within 1 s), and one fresh start did not bring it back (it could not connect to UiAutomation: UiAutomation connect failed). Run `offsider session stop --device emulator-5556`, then retry.")
        #expect(error?.hint == "offsider session stop --device emulator-5556")
        #expect(device.kills == [4001])
        await session.close()
    }

    @Test("close() sends quit and, once it is acknowledged, closes both streams with no exit wait; a second close does nothing")
    func closes() async throws {
        let device = FakeHelperDevice()
        let session = try await Self.start(device)

        await session.close()
        await session.close()

        #expect(device.ops == ["hello", "quit"])
        #expect(device.timeline.contains("socket closed 1"))
        #expect(device.timeline.contains("shell closed 1"))
        #expect(!device.timeline.contains("exit packet 1"))
        #expect(device.kills.isEmpty)
    }

    @Test("an acknowledged quit frees the slot, so a helper still running when it answers is not killed")
    func acknowledgedQuitNeedsNoKill() async throws {
        let device = FakeHelperDevice()
        device.exitOnQuit = false
        let session = try await Self.start(device)

        await session.close()

        #expect(device.kills.isEmpty)
        #expect(!device.timeline.contains("exit packet 1"))
        #expect(device.timeline.contains("shell closed 1"))
    }

    @Test("a helper that never answers quit gets the exit wait, then is killed by pid")
    func killsSilentHelper() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "quit" ? .silence : nil }
        let session = try await Self.start(device)

        await session.close()

        #expect(device.kills == [4001])
    }

    @Test("a helper that ends without answering quit is waited for, and its exit spares it the kill")
    func waitsForUnansweredExit() async throws {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "quit" ? .hangUp : nil }
        let session = try await Self.start(device)

        await session.close()

        #expect(device.timeline.contains("exit packet 1"))
        #expect(device.kills.isEmpty)
    }

    @Test("a hello reply from a protocol 2 helper is a handshake failure, and both streams close")
    func helloProtocol() async {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "hello" ? .ok(#"{"helper":"1.8.0","protocol":2}"#) : nil }

        await #expect(throws: HelperStartFailure.unavailable(.handshake("the helper on the device speaks protocol 2, Offsider speaks 3"))) {
            _ = try await Self.start(device)
        }
        #expect(device.timeline.contains("shell closed 1"))
        #expect(device.timeline.contains("socket closed 1"))
    }

    @Test("a refused socket is a handshake failure")
    func refusedSocket() async {
        let device = FakeHelperDevice()
        device.refuseSocket = true
        let error = await #expect(throws: HelperStartFailure.self) { _ = try await Self.start(device) }
        guard case .unavailable(.handshake) = error else {
            Issue.record("expected a handshake failure, got \(String(describing: error))")
            return
        }
        #expect(device.timeline.contains("shell closed 1"))
    }

    @Test("a helper that never answers hello is a handshake failure")
    func silentHello() async {
        let device = FakeHelperDevice()
        device.answer = { _, op, _ in op == "hello" ? .silence : nil }
        await #expect(throws: HelperStartFailure.unavailable(.handshake("no reply to hello within 2 s"))) {
            _ = try await Self.start(device)
        }
    }
}
