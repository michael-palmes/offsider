import Darwin
import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("A new session takes over a run whose session exited", .personOutput)
@MainActor
struct RunTakeoverTests {
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let simulator = DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)

    /// Session 100 starts a run on the emulator with an id mask and a 3-day expiry, records one capture and exits; session 500 (`offsider` 700) comes next.
    static func endedRun(_ fixture: RunFixture, devices: [DeviceID] = [emulator]) async throws {
        _ = try RunRegistry.start(
            fixture.folder(), label: "nightly", masks: RunMasks(secure: true, emails: true, ids: ["card"]), lasting: 3 * 86_400,
            devices: devices.map(RunDevice.init), in: fixture.environment()
        )
        _ = try await RunDeviceTests.capture(fixture, on: emulator)
        RunTests.newSession(after: fixture)
    }

    static func newEnvironment(_ fixture: RunFixture, variables: [String: String] = [:]) -> EvidenceRunEnvironment {
        fixture.environment(selfPID: 700, parentPID: 600, variables: variables)
    }

    static func capture(_ fixture: RunFixture, on device: DeviceID, variables: [String: String] = [:]) async throws -> String? {
        var folder: String?
        try await fixture.command(EvidenceRecorder(environment: newEnvironment(fixture, variables: variables), command: "screenshot", arguments: [])) {
            let recorder = EvidenceRecorder.current
            guard let token = try recorder.begin(device: device, kind: "screenshot") else { return }
            folder = (try recorder.reserveFile(token, extension: "png") as NSString).deletingLastPathComponent
        }
        return folder
    }

    @Test("until someone takes it over, a new session's capture on a device the ended run named refuses with run_ended and the exact run start")
    func captureRefuses() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        for converted in [false, true] {
            if converted { _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture)) }
            let error = await #expect(throws: CLIError.self) { _ = try await Self.capture(fixture, on: Self.emulator) }
            #expect(error?.reason == .runEnded)
            #expect(error?.hint == "offsider run start \(fixture.folder()) --device emulator-5554")
            #expect(error?.userFacingDescription.contains("Nothing was captured.") == true)
        }
        #expect(try await Self.capture(fixture, on: Self.simulator) == nil)
        #expect(try await Self.capture(fixture, on: Self.emulator, variables: ["OFFSIDER_RUN": "off"]) == nil)
        #expect(fixture.manifest().count == 1)
    }

    @Test("run start from the new session takes the run over with its masks, devices, expiry and numbering, and the manifest says so without a path or serial")
    func takeover() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        let expires = try #require(try RunFolder(path: fixture.folder()).readState()?.expires)
        fixture.now += 3600
        let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, explicit: RunMasks(ids: ["iban"]), in: Self.newEnvironment(fixture))
        #expect(started.tookOver && started.continued && !started.unchanged)
        #expect(started.state.next == 2)
        #expect(RunStart.tookOverLine(path: fixture.folder(), state: started.state).contains("numbering carries on from 0002, "), "the number the next file is named with")
        #expect(started.state.masks == RunMasks(secure: true, emails: true, ids: ["card", "iban"]))
        #expect(started.state.devices == [RunDevice(Self.emulator)])
        #expect(started.state.expires == expires)
        #expect(started.state.label == "nightly")

        let record = try #require(try RunRegistry.record(of: Self.newEnvironment(fixture), device: RunDevice(Self.emulator)))
        #expect(record.owner.pid == 500)
        #expect(record.masks == started.state.masks && record.expires == expires)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).allSatisfy { !$0.hasSuffix(EndedRunMarker.suffix) })

        let lines = fixture.manifest()
        #expect(lines.count == 2)
        let resumed = try #require(lines.last)
        #expect(resumed.event == "resumed" && resumed.device == nil && resumed.args == nil && resumed.file == nil)
        #expect(!resumed.jsonLine().contains(fixture.folder()) && !resumed.jsonLine().contains("emulator"))

        #expect(try await Self.capture(fixture, on: Self.emulator) == fixture.folder())
        #expect(fixture.manifest().compactMap(\.n) == [1, 2])
        #expect(started.state.startJSONLine(dir: fixture.folder(), continued: true, tookOver: true).hasSuffix(#","tookOver":true}"#))
    }

    @Test("run status names the takeover for a run its session left, and a takeover of a manifest missing its last newline keeps every line whole and four-digit numbering")
    func takeoverAfterMissingNewline() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        #expect(RunRegistry.endedRun(in: Self.newEnvironment(fixture))?.resumable == true)
        _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture))
        #expect(RunRegistry.endedRun(in: Self.newEnvironment(fixture))?.resumable == true)

        let manifest = (fixture.folder() as NSString).appendingPathComponent(RunFolder.manifestName)
        let handle = try #require(FileHandle(forUpdatingAtPath: manifest))
        let size = try handle.seekToEnd()
        try handle.truncate(atOffset: size - 1)
        try handle.close()

        let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture))
        #expect(started.tookOver)
        var path: String?
        try await fixture.command(EvidenceRecorder(environment: Self.newEnvironment(fixture), command: "screenshot", arguments: [])) {
            let recorder = EvidenceRecorder.current
            guard let token = try recorder.begin(device: Self.emulator, kind: "screenshot") else { return }
            path = try recorder.reserveFile(token, extension: "png")
        }
        #expect(path.map { ($0 as NSString).lastPathComponent.hasPrefix("0002-screenshot-") } == true)
        let lines = fixture.manifest()
        #expect(lines.map(\.event) == [nil, "resumed", nil])
        #expect(lines.compactMap(\.n) == [1, 2])
    }

    @Test("a takeover adds devices the new start names and never drops one")
    func takeoverAddsDevices() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, devices: [RunDevice(Self.simulator)], in: Self.newEnvironment(fixture))
        #expect(started.tookOver)
        #expect(started.state.devices == [RunDevice(Self.emulator), RunDevice(Self.simulator)])
    }

    @Test("a folder replaced since the run ended is never taken over, and nothing changes in it")
    func replacedFolder() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture))
        let moved = fixture.folder("moved")
        try FileManager.default.moveItem(atPath: fixture.folder(), toPath: moved)
        try FileManager.default.copyItem(atPath: moved, toPath: fixture.folder())
        let error = #expect(throws: CLIError.self) { try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture)) }
        #expect(error?.reason == .runUnavailable)
        #expect(error?.userFacingDescription.contains("the folder has been replaced since") == true)
        #expect(try RunFolder(path: fixture.folder()).readState()?.stoppedAt != nil)
        #expect(try RunRegistry.sessionRecords(of: Self.newEnvironment(fixture)).isEmpty)
    }

    @Test("a deleted run folder is not made again by a refused takeover")
    func deletedFolder() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture))
        try FileManager.default.removeItem(atPath: fixture.folder())
        let error = #expect(throws: CLIError.self) { try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture)) }
        #expect(error?.reason == .runUnavailable)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder()))
    }

    @Test("a video from a new session refuses on a device whose run ended, as a capture does, and records where a live run or no ended run covers it")
    func videoRefuses() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        try await fixture.command(EvidenceRecorder(environment: Self.newEnvironment(fixture), command: "record-video", arguments: [])) {
            let error = #expect(throws: CLIError.self) { try EvidenceRecorder.current.refuseEndedRun(Self.emulator) }
            #expect(error?.reason == .runEnded)
            #expect(error?.hint == "offsider run start \(fixture.folder()) --device emulator-5554")
            try EvidenceRecorder.current.refuseEndedRun(Self.simulator)
        }
        _ = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture))
        try await fixture.command(EvidenceRecorder(environment: Self.newEnvironment(fixture), command: "record-video", arguments: [])) {
            try EvidenceRecorder.current.refuseEndedRun(Self.emulator)
        }
    }

    @Test("a run that cannot be taken over says so in its refusal, rather than promising its masks")
    func notResumable() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture))
        let runs = fixture.runsDirectory
        for name in try FileManager.default.contentsOfDirectory(atPath: runs) where name.hasSuffix(EndedRunMarker.suffix) {
            let path = (runs as NSString).appendingPathComponent(name)
            var marker = try #require(EndedRunMarker(data: try Data(contentsOf: URL(fileURLWithPath: path))))
            marker.masks = nil
            try #require(marker.encoded()).write(to: URL(fileURLWithPath: path))
        }
        let error = await #expect(throws: CLIError.self) { _ = try await Self.capture(fixture, on: Self.emulator) }
        #expect(error?.reason == .runEnded)
        #expect(error?.userFacingDescription.contains("cannot be taken over") == true)
        #expect(error?.userFacingDescription.contains("keeping its masks") == false)
    }

    @Test("a run.json rewritten as another run's is never taken over")
    func rewrittenState() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        _ = try RunRegistry.endStale(in: Self.newEnvironment(fixture))
        var state = try #require(try RunFolder(path: fixture.folder()).readState())
        state.label = "someone else's"
        try RunFolder(path: fixture.folder()).writeState(state)
        let error = #expect(throws: CLIError.self) { try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture)) }
        #expect(error?.userFacingDescription.contains("no longer records that run") == true)
    }

    @Test("a folder others can write to is refused before any takeover")
    func writableFolder() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        chmod(fixture.folder(), 0o777)
        let error = #expect(throws: CLIError.self) { try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture)) }
        #expect(error?.reason == .runUnavailable)
        #expect(error?.userFacingDescription.contains("chmod go-w") == true)
    }

    @Test("past its expiry an ended run is not taken over and its device's captures are not refused")
    func expired() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture)
        fixture.now += 4 * 86_400
        #expect(try await Self.capture(fixture, on: Self.emulator) == nil)
        let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture))
        #expect(!started.tookOver)
    }

    @Test("a run that recorded every device still only notes its end to a new session's captures")
    func everyDeviceRunNotes() async throws {
        let fixture = try RunFixture()
        try await Self.endedRun(fixture, devices: [])
        #expect(try await Self.capture(fixture, on: Self.emulator) == nil)
        let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, in: Self.newEnvironment(fixture))
        #expect(started.tookOver && started.state.masks.ids == ["card"])
    }
}
