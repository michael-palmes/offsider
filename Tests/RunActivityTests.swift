import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("Run status shows how long each device has been idle")
@MainActor
struct RunActivityTests {
    static let emulator = RunDevice(platform: .android, id: "emulator-5554")
    static let simulator = RunDevice(platform: .ios, id: "00000000-0000-0000-0000-000000000001")

    static func environment(_ fixture: RunFixture, trees: String) -> EvidenceRunEnvironment {
        var environment = fixture.environment()
        environment.activityDirectory = { trees }
        return environment
    }

    static func touch(_ name: String, in folder: String, at date: Date) throws {
        let path = (folder as NSString).appendingPathComponent(name)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    @Test("a run's devices show the later of their last capture and their last command, with seconds idle, and nothing for a device not used yet")
    func idle() async throws {
        let fixture = try RunFixture()
        let trees = fixture.folder("trees")
        try FileManager.default.createDirectory(atPath: trees, withIntermediateDirectories: true)
        fixture.now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try RunRegistry.start(fixture.folder(), label: nil, masks: RunMasks(), devices: [Self.emulator, Self.simulator], in: Self.environment(fixture, trees: trees))
        _ = try await RunDeviceTests.capture(fixture, on: DeviceID(rawValue: Self.emulator.id, platform: .android))
        fixture.now += 60
        try Self.touch(TreeCacheRecord.fileName(platform: .android, device: Self.emulator.id), in: trees, at: fixture.now)
        fixture.now += 200

        let status = try RunRegistry.status(all: false, in: Self.environment(fixture, trees: trees))
        let activity = try #require(status.runs.first?.activity)
        #expect(activity.map(\.device) == [Self.emulator, Self.simulator])
        #expect(activity[0].idleSeconds == 200)
        #expect(activity[0].lastActiveAt == fixture.now.addingTimeInterval(-200))
        #expect(activity[1].lastActiveAt == nil && activity[1].idleSeconds == nil)

        let json = RunStatusEntry.jsonLine(runs: status.runs, ended: [], timeZone: RunFixture.timeZone)
        #expect(json.contains(#""activity":[{"id":"emulator-5554","platform":"android","lastActiveAt":""#))
        #expect(json.contains(#""idleSeconds":200}"#))
        #expect(!json.contains(trees))
        #expect(status.runs[0].text(timeZone: RunFixture.timeZone).hasSuffix("; emulator-5554 idle 3 min 20 s, \(Self.simulator.id) not used yet"))
    }

    @Test("a run of every device lists the devices its manifest names, from the capture alone when no command left a trace")
    func everyDevice() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        _ = try await RunDeviceTests.capture(fixture, on: DeviceID(rawValue: Self.simulator.id, platform: .ios))
        fixture.now += 45
        let status = try RunRegistry.status(all: false, in: fixture.environment())
        let activity = try #require(status.runs.first?.activity)
        #expect(activity.map(\.device) == [Self.simulator])
        #expect(activity.first?.idleSeconds == 45)
    }
}
