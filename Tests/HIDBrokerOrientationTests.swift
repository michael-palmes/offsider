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

    @Test("a command gets the broker's reading for the display it names, through the broker's own screen")
    func brokerAnswersForTheNamedDisplay() async throws {
        let reads = Reads()
        let running = try serve { screenID in
            reads.screens.append(screenID)
            return screenID == 2 ? 3 : 1
        }
        let endpoint = running.endpoint
        #expect(await HIDBroker.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 2) } == 3)
        #expect(await HIDBroker.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == 1)
        #expect(reads.screens == [2, 1])
        running.server.requestStop("test over")
        _ = await running.task.value
    }

    @Test("a broker that cannot read, or none at all, is nil, so the command reads for itself")
    func unreadableOrAbsentBrokerIsNil() async throws {
        let unreadable = try serve { _ in nil }
        let endpoint = unreadable.endpoint
        #expect(await HIDBroker.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == nil)
        unreadable.server.requestStop("test over")
        _ = await unreadable.task.value
        #expect(await HIDBroker.offMain { SimulatorOrientationReader.askBroker(endpoint: endpoint, screenID: 1) } == nil)

        let older = try serve(nil)
        let olderEndpoint = older.endpoint
        #expect(await HIDBroker.offMain { SimulatorOrientationReader.askBroker(endpoint: olderEndpoint, screenID: 1) } == nil)
        older.server.requestStop("test over")
        _ = await older.task.value
    }

    @Test("an unsettled screen is read again until it settles, and one that never settles keeps its last answer")
    func unsettledScreenIsRetried() async {
        var settling: [UInt32?] = [nil, 0, 3, 1]
        #expect(await SimulatorOrientationReader.retryingRead(attempts: 4, delay: .zero) { settling.removeFirst() } == 3)
        #expect(settling == [1])

        var reads = 0
        #expect(await SimulatorOrientationReader.retryingRead(attempts: 4, delay: .zero) { reads += 1; return 0 } == 0)
        #expect(reads == 4)

        #expect(await SimulatorOrientationReader.retryingRead(attempts: 4, delay: .zero) { nil } == nil)
    }

    @Test("a stopping broker answers nil without reading")
    func stoppingBrokerDoesNotRead() async throws {
        let reads = Reads()
        let running = try serve { screenID in
            reads.screens.append(screenID)
            return 1
        }
        let endpoint = running.endpoint
        let descriptor = await HIDBroker.offMain { try? HIDBroker.connectAndAwaitHandshake(endpoint: endpoint, connector: HIDBroker.connect(to:), timeoutMilliseconds: 15_000) } ?? -1
        #expect(descriptor >= 0)
        running.server.requestStop("test over", cutOff: false)
        var request = HIDBrokerRequest(op: .orientation)
        request.screenID = 1
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        let copied = data
        let reply = await HIDBroker.offMain { try? HIDBroker.exchange(copied, on: descriptor, timeoutMilliseconds: 5_000) }
        #expect(reply?.orientation == nil)
        #expect(reads.screens.isEmpty)
        Darwin.close(descriptor)
        _ = await running.task.value
    }
}
