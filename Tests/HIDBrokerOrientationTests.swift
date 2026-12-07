import Foundation
import Testing
@testable import Offsider

@Suite("Orientation through the broker", .serialized)
@MainActor
struct HIDBrokerOrientationTests {
    @MainActor
    final class Reads {
        var screens: [UInt32] = []
    }

    private func serve(_ orientation: (@MainActor (UInt32) async -> UInt32?)?) throws -> (server: HIDBrokerServer, task: Task<String, Never>, endpoint: String) {
        let endpoint = FileManager.default.temporaryDirectory.appendingPathComponent("or-\(UUID().uuidString.prefix(8)).sock").path
        let listener = try HIDBroker.makeListener(at: endpoint)
        let server = HIDBrokerServer(
            udid: "SIM-A", listener: listener, endpoint: endpoint, sink: HIDBrokerSink(send: { _ in }, sendPaced: { _ in }),
            orientation: orientation, isCurrentBoot: { true }, admits: { _ in true }, idleSeconds: 60, log: { _ in }
        )
        return (server, Task { await server.run() }, endpoint)
    }

    nonisolated private static func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: body()) }
        }
    }

    @Test("a command gets the broker's reading for the display it names, through the broker's own screen")
    func brokerAnswersForTheNamedDisplay() async throws {
        let reads = Reads()
        let running = try serve { screenID in
            reads.screens.append(screenID)
            return screenID == 2 ? 3 : 1
        }
        let endpoint = running.endpoint
        #expect(await Self.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 2) } == 3)
        #expect(await Self.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == 1)
        #expect(reads.screens == [2, 1])
        running.server.requestStop("test over")
        _ = await running.task.value
    }

    @Test("a broker that cannot read, or none at all, is nil, so the command reads for itself")
    func unreadableOrAbsentBrokerIsNil() async throws {
        let unreadable = try serve { _ in nil }
        let endpoint = unreadable.endpoint
        #expect(await Self.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == nil)
        unreadable.server.requestStop("test over")
        _ = await unreadable.task.value
        #expect(await Self.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == nil)

        let older = try serve(nil)
        let olderEndpoint = older.endpoint
        #expect(await Self.offMain { SimulatorOrientationReader.askBroker(endpoint: olderEndpoint, screenID: 1) } == nil)
        older.server.requestStop("test over")
        _ = await older.task.value
    }

    @Test("a stopping broker answers nil without reading")
    func stoppingBrokerDoesNotRead() async throws {
        let reads = Reads()
        let running = try serve { screenID in
            reads.screens.append(screenID)
            return 1
        }
        let endpoint = running.endpoint
        let descriptor = await Self.offMain { try? HIDBroker.connectAndAwaitHandshake(endpoint: endpoint, connector: HIDBroker.connect(to:), timeoutMilliseconds: 15_000) } ?? -1
        #expect(descriptor >= 0)
        running.server.requestStop("test over", cutOff: false)
        var request = HIDBrokerRequest(op: .orientation)
        request.screenID = 1
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        let copied = data
        let reply = await Self.offMain { try? HIDBroker.exchange(copied, on: descriptor, timeoutMilliseconds: 5_000) }
        #expect(reply?.orientation == nil)
        #expect(reads.screens.isEmpty)
        Darwin.close(descriptor)
        _ = await running.task.value
    }
}
