import Darwin
import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("Device-bound runs", .personOutput)
@MainActor
struct RunDeviceTests {
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let simulator = DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)
    static let phone = DeviceID(rawValue: "R58M123ABC", platform: .android)

    static func start(_ fixture: RunFixture, _ name: String, devices: [DeviceID] = [], masks: RunMasks = RunMasks(), variables: [String: String] = [:]) throws -> RunRegistry.Started {
        try RunRegistry.start(fixture.folder(name), label: nil, masks: masks, devices: devices.map(RunDevice.init), in: fixture.environment(variables: variables))
    }

    /// The folder a capture on `device` lands in, nil when it records nowhere, and what the recorder said on stderr.
    static func capture(_ fixture: RunFixture, on device: DeviceID, variables: [String: String] = [:]) async throws -> (folder: String?, notes: String) {
        let capture = ConsoleCapture()
        var folder: String?
        try await Console.$current.withValue(capture.console(out: .agent, err: .agent)) {
            try await fixture.command(fixture.recorder("screenshot", variables: variables)) {
                let recorder = EvidenceRecorder.current
                guard let token = try recorder.begin(device: device, kind: "screenshot") else { return }
                folder = (try recorder.reserveFile(token, extension: "png") as NSString).deletingLastPathComponent
            }
        }
        return (folder, capture.err)
    }

    static func mode(_ path: String) -> mode_t {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & 0o777 : 0
    }

    // MARK: Routing

    @Test("two devices with a run each in one session never cross, and each manifest names only its own device")
    func twoRunsNeverCross() async throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "android", devices: [Self.emulator])
        _ = try Self.start(fixture, "ios", devices: [Self.simulator])

        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("android"))
        #expect(try await Self.capture(fixture, on: Self.simulator).folder == fixture.folder("ios"))
        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("android"))
        #expect(fixture.manifest(fixture.folder("android")).map(\.device) == ["emulator-5554", "emulator-5554"])
        #expect(fixture.manifest(fixture.folder("ios")).map(\.device) == [Self.simulator.rawValue])
    }

    @Test("one run can name several devices, and a device it does not name records nowhere and says which devices the runs are for")
    func oneRunSeveralDevices() async throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "case", devices: [Self.emulator, Self.simulator])
        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("case"))
        #expect(try await Self.capture(fixture, on: Self.simulator).folder == fixture.folder("case"))

        let unbound = try await Self.capture(fixture, on: Self.phone)
        #expect(unbound.folder == nil)
        #expect(unbound.notes.contains("This session's runs record emulator-5554 and \(Self.simulator.rawValue), not R58M123ABC"))
        #expect(unbound.notes.contains("`offsider run start \(fixture.folder("case")) --device R58M123ABC` adds it"))
    }

    @Test("a run with no device takes every device that has no run of its own")
    func deviceLessAlongside() async throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "all")
        _ = try Self.start(fixture, "android", devices: [Self.emulator])
        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("android"))
        #expect(try await Self.capture(fixture, on: Self.simulator).folder == fixture.folder("all"))
        #expect(try await Self.capture(fixture, on: Self.phone).folder == fixture.folder("all"))

        _ = try RunRegistry.stop(device: RunDevice(Self.emulator), in: fixture.environment())
        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("all"))
    }

    @Test("another session's device run is never this session's")
    func otherSession() async throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "mine", devices: [Self.emulator])
        fixture.processes.add(pid: 500, name: "node", parent: 1)
        fixture.processes.add(pid: 600, name: "zsh", parent: 500)
        _ = try RunRegistry.start(fixture.folder("theirs"), label: nil, masks: RunMasks(), devices: [RunDevice(Self.emulator)], in: fixture.environment(selfPID: 600, parentPID: 500))
        #expect(try await Self.capture(fixture, on: Self.emulator).folder == fixture.folder("mine"))
    }

    // MARK: Starting

    @Test("a device already in a live run of the session is run_active naming that run, whatever else the start names")
    func deviceInOneRun() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "first", devices: [Self.emulator])
        for devices in [[Self.emulator], [Self.simulator, Self.emulator]] {
            let error = #expect(throws: CLIError.self) { try Self.start(fixture, "second", devices: devices) }
            #expect(error?.reason == .runActive)
            let named = devices.count == 1
                ? "Its captures already go there; to move it, run `offsider run stop \(fixture.folder("first"))` first."
                : "Add \(Self.simulator.rawValue) to that run with `offsider run start \(fixture.folder("first")) --device \(Self.simulator.rawValue)`"
            #expect(error?.errorDescription?.contains("emulator-5554 already records into the run in \(fixture.folder("first")). \(named)") == true)
            #expect(error?.hint == "offsider run stop \(fixture.folder("first"))")
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.folder("second")))
    }

    @Test("run start again on the folder adds devices and masks, keeps the record's name and never removes one")
    func addDevices() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "case", devices: [Self.emulator])
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory)
        let again = try Self.start(fixture, "case", devices: [Self.simulator, Self.emulator], masks: RunMasks(ids: ["card"]))
        #expect(again.unchanged && again.addedDevices == [RunDevice(Self.simulator)] && again.addedMasks)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory) == names)
        let record = try #require(try RunRegistry.sessionRecords(of: fixture.environment()).first)
        #expect(record.deviceList == [RunDevice(Self.emulator), RunDevice(Self.simulator)])
        #expect(record.masks.ids == ["card"])
        #expect(try RunFolder(path: fixture.folder("case")).readState()?.devices == record.devices)

        let plain = try Self.start(fixture, "case")
        #expect(plain.unchanged && plain.addedDevices.isEmpty)
        #expect(try RunRegistry.sessionRecords(of: fixture.environment()).first?.deviceList.count == 2)
    }

    @Test("a run that records every device takes no --device, and a second such run is run_active naming how to stop the first")
    func deviceLessConflicts() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "all")
        let narrowing = #expect(throws: CLIError.self) { try Self.start(fixture, "all", devices: [Self.emulator]) }
        #expect(narrowing?.reason == .runActive)
        #expect(narrowing?.errorDescription?.contains("already records every device of this session") == true)

        let second = #expect(throws: CLIError.self) { try Self.start(fixture, "other") }
        #expect(second?.reason == .runActive)
        #expect(second?.hint == "offsider run stop \(fixture.folder("all"))")
        #expect(try Self.start(fixture, "android", devices: [Self.emulator]).unchanged == false)
    }

    @Test("a device run's record and ended marker are named by the session and a hash of the folder, never a serial or a path")
    func fileNames() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "all")
        _ = try Self.start(fixture, "android", devices: [Self.emulator])
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).sorted()
        #expect(names.count == 2)
        #expect(names.contains("100-100000.json"))
        #expect(names.contains { $0.range(of: #"^100-100000-[0-9a-f]{16}\.json$"#, options: .regularExpression) != nil })
        #expect(!names.joined().contains("emulator") && !names.joined().contains("android"))

        fixture.processes.remove(pid: 100)
        _ = try RunRegistry.endStale(in: fixture.environment())
        let ended = try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).sorted()
        #expect(ended.allSatisfy { $0.hasSuffix(".ended") } && ended.count == 2)
        let notice = try #require(RunRegistry.endedRun(in: fixture.environment()))
        #expect(EvidenceRecorder.endedRunNotice(dir: notice.dir, devices: notice.devices).agentText?.contains("--device") == (notice.dir == fixture.folder("android")))
    }

    @Test("a record copied to another run's name is never read as that run")
    func copiedRecord() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "android", devices: [Self.emulator])
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).first)
        let data = try Data(contentsOf: URL(fileURLWithPath: (fixture.runsDirectory as NSString).appendingPathComponent(name)))
        try OffsiderPrivateDirectory.writeAtomically(data, named: "100-100000.json", in: fixture.runsDirectory)
        #expect(RunRegistry.readRecord(named: "100-100000.json", in: fixture.runsDirectory) == nil)
        #expect(try RunRegistry.record(of: fixture.environment(), device: RunDevice(Self.simulator)) == nil)
    }

    // MARK: Stop and status

    @Test("run stop with no folder or device stops every run of the session; with --device only that device's run, whole")
    func stopping() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "case", devices: [Self.emulator, Self.simulator])
        _ = try Self.start(fixture, "all")
        _ = try Self.start(fixture, "phone", devices: [Self.phone])

        let one = try RunRegistry.stop(device: RunDevice(Self.simulator), in: fixture.environment())
        #expect(one.map(\.dir) == [fixture.folder("case")])
        #expect(one.first?.state.devices == [RunDevice(Self.emulator), RunDevice(Self.simulator)])
        #expect(try RunRegistry.stop(device: RunDevice(Self.simulator), in: fixture.environment()).isEmpty)
        #expect(try RunRegistry.stop(dir: fixture.folder("phone"), in: fixture.environment()).map(\.dir) == [fixture.folder("phone")])
        #expect(try RunRegistry.stop(in: fixture.environment()).map(\.dir) == [fixture.folder("all")])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).isEmpty)
    }

    @Test("run status lists each run with its devices, and --device shows the run that device records into")
    func status() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "all")
        _ = try Self.start(fixture, "case", devices: [Self.emulator, Self.simulator])
        let runs = try RunRegistry.status(all: false, in: fixture.environment()).runs
        #expect(runs.map(\.dir) == [fixture.folder("all"), fixture.folder("case")])
        #expect(runs.last?.devices == [RunDevice(Self.emulator), RunDevice(Self.simulator)])
        #expect(runs.last?.text(timeZone: RunFixture.timeZone).contains("in \(fixture.folder("case")) for emulator-5554 and \(Self.simulator.rawValue) since") == true)
        let json = RunStatusEntry.jsonLine(runs: runs, ended: [], timeZone: RunFixture.timeZone)
        #expect(json.contains(#""devices":[{"id":"emulator-5554","platform":"android"},{"id":"00000000-0000-0000-0000-000000000001","platform":"ios"}]"#))
        #expect(json.contains(#""devices":[],"startedAt""#))

        #expect(try RunRegistry.status(all: false, device: RunDevice(Self.emulator), in: fixture.environment()).runs.map(\.dir) == [fixture.folder("case")])
        #expect(try RunRegistry.status(all: false, device: RunDevice(Self.phone), in: fixture.environment()).runs.map(\.dir) == [fixture.folder("all")])
    }

    @Test("starts at the same moment never bind one device to two runs")
    func concurrentStarts() throws {
        let fixture = try RunFixture()
        let environment = fixture.environment()
        let folders = (0..<8).map { fixture.folder("lane\($0)") }
        let started = Locked(0)
        DispatchQueue.concurrentPerform(iterations: folders.count) { index in
            if (try? RunRegistry.start(folders[index], label: nil, masks: RunMasks(), devices: [RunDevice(Self.emulator)], in: environment)) != nil {
                started.withLock { $0 += 1 }
            }
        }
        #expect(started.withLock { $0 } == 1)
        #expect(try RunRegistry.sessionRecords(of: environment).count == 1)
    }

    @Test("the taken-device fix says a stop also ends the run for its other devices")
    func takenHint() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "first", devices: [Self.emulator, Self.simulator])
        let error = #expect(throws: CLIError.self) { try Self.start(fixture, "second", devices: [Self.emulator]) }
        #expect(error?.errorDescription?.hasSuffix("first, which also ends it for \(Self.simulator.rawValue).") == true)
    }

    // MARK: Masks

    @Test("a command that has not chosen its device, and every ambient output, take the union of the session's runs; a capture takes its own run's")
    func maskUnion() async throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "android", devices: [Self.emulator], masks: RunMasks(secure: true, ids: ["balance"]))
        _ = try Self.start(fixture, "ios", devices: [Self.simulator], masks: RunMasks(emails: true, ids: ["card"]))
        fixture.processes.add(pid: 50, name: "login", parent: 1)
        fixture.processes.add(pid: 100, name: "node", parent: 50)
        _ = try RunRegistry.start(fixture.folder("terminal"), label: nil, masks: RunMasks(ids: ["outer"]), in: fixture.environment(selfPID: 100, parentPID: 50))
        #expect(try await Self.capture(fixture, on: Self.phone).folder == fixture.folder("terminal"))
        let union = try #require(try EvidenceRecorder.ambientMasks(environment: fixture.environment()))
        #expect(union.secure && union.emails && Set(union.ids) == ["balance", "card", "outer"])
        #expect(try RunRegistry.sessionMasks(in: fixture.environment()) == union)

        var plans: [MaskPlan?] = []
        try await fixture.command(fixture.recorder("screenshot")) {
            let recorder = EvidenceRecorder.current
            plans = [try recorder.defaultMasks(device: Self.emulator), try recorder.defaultMasks(device: Self.simulator), try recorder.defaultMasks(), try recorder.defaultMasks(device: Self.phone)]
        }
        #expect(plans[0]?.ids == ["balance"])
        #expect(plans[1]?.ids == ["card"])
        #expect(Set(plans[2]?.ids ?? []) == ["balance", "card", "outer"])
        #expect(plans[3]?.ids == ["outer"])
    }

    // MARK: OFFSIDER_RUN and run.json

    @Test("every run.json Offsider writes is 0600, a session's or OFFSIDER_RUN's")
    func stateMode() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "session", devices: [Self.emulator])
        _ = try Self.start(fixture, "session", devices: [Self.simulator], masks: RunMasks(ids: ["x"]))
        #expect(Self.mode(RunFolder(path: fixture.folder("session")).file(RunFolder.stateName)) == 0o600)
        let named = fixture.folder("named")
        _ = try RunRegistry.start(named, label: nil, masks: RunMasks(ids: ["card"]), in: fixture.environment(selfPID: 999, variables: ["OFFSIDER_RUN": named]))
        #expect(Self.mode(RunFolder(path: named).file(RunFolder.stateName)) == 0o600)
        _ = try RunFolder(path: named).reserveNumber(now: fixture.now)
        #expect(Self.mode(RunFolder(path: named).file(RunFolder.stateName)) == 0o600)
    }

    @Test("an OFFSIDER_RUN folder whose run.json is not private fails closed with run_unavailable naming its mode and chmod 600, never the default masks")
    func unreadableStateFailsClosed() async throws {
        let fixture = try RunFixture()
        let named = fixture.folder("named")
        let variables = ["OFFSIDER_RUN": named]
        _ = try RunRegistry.start(named, label: nil, masks: RunMasks(ids: ["card"]), in: fixture.environment(selfPID: 999, variables: variables))
        let state = RunFolder(path: named).file(RunFolder.stateName)
        chmod(state, 0o644)

        let error = #expect(throws: CLIError.self) { try RunRegistry.active(in: fixture.environment(selfPID: 999, variables: variables)) }
        #expect(error?.reason == .runUnavailable)
        #expect(error?.errorDescription?.contains("is mode 644") == true)
        #expect(error?.errorDescription?.contains("chmod 600 \(state)") == true)
        #expect(throws: CLIError.self) { try EvidenceRecorder.ambientMasks(environment: fixture.environment(selfPID: 999, variables: variables)) }
        await #expect(throws: CLIError.self) { _ = try await Self.capture(fixture, on: Self.emulator, variables: variables) }

        try Data("{not json".utf8).write(to: URL(fileURLWithPath: state))
        chmod(state, 0o600)
        let corrupt = #expect(throws: CLIError.self) { try RunRegistry.active(in: fixture.environment(selfPID: 999, variables: variables)) }
        #expect(corrupt?.errorDescription?.contains("is not a run.json Offsider wrote; move it aside, then run `offsider run start \(named)`") == true)
    }

    @Test("a session run whose run.json was loosened names the mode and the fix")
    func recordedStateMode() throws {
        let fixture = try RunFixture()
        _ = try Self.start(fixture, "case", devices: [Self.emulator])
        chmod(RunFolder(path: fixture.folder("case")).file(RunFolder.stateName), 0o644)
        let error = #expect(throws: CLIError.self) { try RunRegistry.active(in: fixture.environment(), device: RunDevice(Self.emulator)) }
        #expect(error?.reason == .runUnavailable)
        #expect(error?.errorDescription?.contains("has a run.json that is mode 644") == true)
    }

    @Test("under OFFSIDER_RUN a stopped folder records nothing, says so once, and run start there carries on")
    func stoppedFolder() async throws {
        let fixture = try RunFixture()
        let named = fixture.folder("named")
        let variables = ["OFFSIDER_RUN": named]
        _ = try RunRegistry.start(named, label: nil, masks: RunMasks(), in: fixture.environment(selfPID: 999, variables: variables))
        #expect(try await Self.capture(fixture, on: Self.emulator, variables: variables).folder == named)
        _ = try RunRegistry.stop(in: fixture.environment(selfPID: 999, variables: variables))

        let stopped = try await Self.capture(fixture, on: Self.emulator, variables: variables)
        #expect(stopped.folder == nil)
        #expect(stopped.notes.contains("The run in \(named) is stopped, so this capture is not in it; `offsider run start \(named)` carries on its numbering."))
        #expect(try EvidenceRecorder.ambientMasks(environment: fixture.environment(selfPID: 999, variables: variables)) == nil)

        _ = try RunRegistry.start(named, label: nil, masks: RunMasks(), in: fixture.environment(selfPID: 999, variables: variables))
        #expect(try await Self.capture(fixture, on: Self.emulator, variables: variables).folder == named)
    }

    @Test("OFFSIDER_RUN records every device, so --device beside it is refused at start, stop and naming nothing else")
    func deviceUnderOverride() throws {
        let fixture = try RunFixture()
        let named = fixture.folder("named")
        let environment = fixture.environment(selfPID: 999, variables: ["OFFSIDER_RUN": named])
        for attempt in [{ _ = try RunRegistry.start(named, label: nil, masks: RunMasks(), devices: [RunDevice(Self.emulator)], in: environment) }, { _ = try RunRegistry.stop(device: RunDevice(Self.emulator), in: environment) }] {
            let error = #expect(throws: CLIError.self) { try attempt() }
            #expect(error?.errorDescription?.contains("records every device, so emulator-5554 cannot have a run of its own") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: named))
    }

    // MARK: --device

    @Test("--device binds the id commands route to: a simulator's UDID in capitals, an emulator's serial, an AVD name's emulator")
    func resolve() async throws {
        #expect(try await RunDeviceArgument.resolve("00000000-0000-0000-0000-00000000000a") == RunDevice(platform: .ios, id: "00000000-0000-0000-0000-00000000000A"))
        #expect(try await RunDeviceArgument.resolve(" emulator-5556 ") == RunDevice(platform: .android, id: "emulator-5556"))
        #expect(try await RunDeviceArgument.resolve("Offsider_E2E") { name in name == "Offsider_E2E" ? "emulator-5554" : name } == RunDevice(platform: .android, id: "emulator-5554"))
        await #expect(throws: (any Error).self) { _ = try await RunDeviceArgument.resolve("192.168.0.2:5555") { $0 } }
        let unknown = await #expect(throws: CLIError.self) { _ = try await RunDeviceArgument.resolve("not a device") { $0 } }
        #expect(unknown?.reason == .invalidDeviceID)
    }
}
