import Foundation
import OffsiderAndroid
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("Run status --morning and device drops")
@MainActor
struct RunMorningTests {
    static let phone = RunDevice(platform: .android, id: "ZZ0000000001")
    static let emulator = RunDevice(platform: .android, id: "emulator-5554")
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func line(
        _ command: String, at seconds: TimeInterval, device: RunDevice? = phone, exit: Int = 0, reason: String? = nil, ask: String? = nil, event: String? = nil,
        args: [String]? = nil, batchLine: String? = nil, prompt: String? = nil, button: String? = nil, file: String? = nil
    ) -> RunManifestLine {
        RunManifestLine(
            n: file == nil ? nil : 1, file: file, command: command, line: batchLine, device: device?.id, platform: device?.platform.rawValue, time: start.addingTimeInterval(seconds),
            ms: 10, exit: exit, reason: reason, args: args, prompt: prompt, button: button, ask: ask, event: event
        )
    }

    static let unlockAsk = "Can you run `offsider unlock-code set --device ZZ0000000001` in your own terminal?"
    static let approveAsk = "Can you run `offsider guard approve` in your own terminal?"

    /// A night: two commands asking the same step, one other step, a drop that came back, a repeat while gone, a drop still open and failures with values beside them.
    static let night: [RunManifestLine] = [
        line("screenshot", at: 10, args: ["--mask-text", "<9 characters>"], file: "0001-screenshot-08.00.10.png"),
        line("type", at: 20, exit: 1, reason: "person_required", ask: unlockAsk),
        line("tap", at: 30, exit: 1, reason: "person_required", ask: unlockAsk.replacingOccurrences(of: "in your own terminal", with: "at the Mac")),
        line("alert", at: 40, exit: 1, reason: "alert_not_shown", prompt: "Allow Example Bank to send you codes?", button: "Allow"),
        line("batch", at: 50, exit: 1, reason: "selector_not_found", batchLine: "type --text hunter2"),
        line("tap", at: 60, reason: "device_not_found", event: RunManifestLine.deviceLeftEvent),
        line("tap", at: 70, reason: "device_not_found", event: RunManifestLine.deviceLeftEvent),
        line("screenshot", at: 90, event: RunManifestLine.deviceBackEvent),
        line("guard", at: 100, exit: 1, reason: "person_required", ask: approveAsk),
        line("tap", at: 110, device: emulator, reason: "device_not_ready", event: RunManifestLine.deviceLeftEvent),
        line("logs", at: 120, exit: 1, reason: "made up words from a label"),
    ]

    static func digest(_ lines: [RunManifestLine] = night, activity: [RunDeviceActivity] = [], endedAt: Date? = nil) -> RunMorning {
        RunMorning(
            dir: "/Users/me/runs/night", label: "nightly", devices: [phone, emulator], startedAt: start, endedAt: endedAt, endedBy: endedAt == nil ? nil : "owner-exited",
            lines: lines, activity: activity, more: endedAt == nil ? "offsider run stop /Users/me/runs/night --summary" : nil
        )
    }

    // MARK: Digest

    @Test("person steps are listed once per command they name, in full, with how often and since when")
    func stepsDeduplicated() {
        let steps = Self.digest().personSteps
        #expect(steps.map(\.ask) == [Self.unlockAsk, Self.approveAsk])
        #expect(steps.map(\.count) == [2, 1])
        #expect(steps[0].firstAt == Self.start.addingTimeInterval(20) && steps[0].lastAt == Self.start.addingTimeInterval(30))
        let text = Self.digest().text(now: Self.start.addingTimeInterval(3600), timeZone: RunFixture.timeZone)
        #expect(text.contains("  1. \"\(Self.unlockAsk)\" (2 times since 17:30:20)"))
        #expect(text.contains("  2. \"\(Self.approveAsk)\" (17:31:40)"))
    }

    @Test("an ask holding a control's label is quoted for an agent and named untrusted in the JSON, live or ended")
    func asksMarkedUntrusted() {
        let ask = "Can you approve the tap on \"Pay now\" with Touch ID at the Mac, or tap it on the device yourself?"
        let digest = Self.digest([Self.line("tap", at: 20, exit: 1, reason: "person_required", ask: ask)])
        let text = digest.text(now: Self.start.addingTimeInterval(3600), timeZone: RunFixture.timeZone)
        #expect(text.contains(#"  1. "Can you approve the tap on \"Pay now\" with Touch ID at the Mac, or tap it on the device yourself?" (17:30:20)"#))
        let live = RunMorning.jsonLine(runs: [digest], ended: [], timeZone: RunFixture.timeZone)
        #expect(live.hasSuffix(#","untrusted":["runs[].personSteps[].ask"]}"#))
        let ended = RunMorning.jsonLine(runs: [], ended: [digest], timeZone: RunFixture.timeZone)
        #expect(ended.hasSuffix(#","untrusted":["ended[].personSteps[].ask"]}"#))
        let quiet = RunMorning.jsonLine(runs: [Self.digest([Self.line("screenshot", at: 10)])], ended: [], timeZone: RunFixture.timeZone)
        #expect(!quiet.contains("untrusted"))
    }

    @Test("a drop pairs with the next return of the same device, a repeat while it is gone is no new drop, and one not back says so")
    func dropsPaired() {
        let drops = Self.digest().drops
        #expect(drops.map(\.device) == [Self.phone, Self.emulator])
        #expect(drops[0].leftAt == Self.start.addingTimeInterval(60) && drops[0].backAt == Self.start.addingTimeInterval(90))
        #expect(drops[0].reason == "device_not_found")
        #expect(drops[1].backAt == nil)
        let text = Self.digest().text(now: Self.start.addingTimeInterval(3600), timeZone: RunFixture.timeZone)
        #expect(text.contains("  ZZ0000000001 left 17:31:00 (device_not_found), back 17:31:30"))
        #expect(text.contains("  emulator-5554 left 17:31:50 (device_not_ready), not back"))
    }

    @Test("failures are counted by reason, the most common first, and a reason Offsider never writes reads other")
    func failuresByReason() {
        let failures = Self.digest().failures
        #expect(failures.first == RunMorning.Failures(reason: "person_required", count: 3))
        #expect(Set(failures.dropFirst().map(\.reason)) == ["alert_not_shown", "selector_not_found", "other"])
        #expect(Self.digest().failureCount == 6)
    }

    @Test("no typed value, alert prompt or button, batch line or file name reaches the digest or its JSON")
    func noValues() {
        let digest = Self.digest()
        let text = digest.text(now: Self.start.addingTimeInterval(3600), timeZone: RunFixture.timeZone)
        let json = RunMorning.jsonLine(runs: [digest], ended: [], timeZone: RunFixture.timeZone)
        for secret in ["hunter2", "Example Bank", "Allow", "made up words", "0001-screenshot", "<9 characters>"] {
            #expect(!text.contains(secret), "text holds \(secret)")
            #expect(!json.contains(secret), "JSON holds \(secret)")
        }
    }

    @Test("a live run lists devices idle past the threshold or not used yet; an ended run lists none and points at its manifest")
    func idleDevices() {
        let now = Self.start.addingTimeInterval(7200)
        let activity = [
            RunDeviceActivity(device: Self.phone, lastActiveAt: now.addingTimeInterval(-60), now: now),
            RunDeviceActivity(device: Self.emulator, lastActiveAt: now.addingTimeInterval(-TimeInterval(RunMorning.idleThreshold)), now: now),
            RunDeviceActivity(device: RunDevice(platform: .ios, id: "00000000-0000-0000-0000-000000000001"), lastActiveAt: nil, now: now),
        ]
        let live = Self.digest(activity: activity)
        #expect(live.idle.map(\.device.id) == ["emulator-5554", "00000000-0000-0000-0000-000000000001"])
        #expect(live.text(now: now, timeZone: RunFixture.timeZone).hasSuffix("Every entry: `offsider run stop /Users/me/runs/night --summary` (it ends the run)."))
        let ended = Self.digest(activity: activity, endedAt: now)
        #expect(ended.idle.isEmpty)
        #expect(ended.text(now: now, timeZone: RunFixture.timeZone).hasSuffix("Every entry is in /Users/me/runs/night/manifest.ndjson."))
    }

    @Test("a quiet run says so in one line")
    func quietRun() {
        let text = Self.digest([Self.line("screenshot", at: 5, file: "0001-screenshot-08.00.05.png")]).text(now: Self.start.addingTimeInterval(60), timeZone: RunFixture.timeZone)
        #expect(text.contains("Nothing waits for a person, no device left and nothing failed."))
        #expect(text.split(separator: "\n").count == 3)
    }

    @Test("a long night still fits one short screen, and JSON keeps the latest drops with their total")
    func staysShort() {
        var lines: [RunManifestLine] = []
        for index in 0..<200 {
            let seconds = TimeInterval(index * 10)
            lines.append(Self.line("tap", at: seconds, exit: 1, reason: "person_required", ask: "Can you run `offsider step-\(index)` in your own terminal?"))
            lines.append(Self.line("tap", at: seconds + 1, reason: "device_not_found", event: RunManifestLine.deviceLeftEvent))
            lines.append(Self.line("screenshot", at: seconds + 2, event: RunManifestLine.deviceBackEvent))
            lines.append(Self.line("logs", at: seconds + 3, exit: 1, reason: FailureReason.allCases[index % FailureReason.allCases.count].rawValue))
        }
        let activity = (0..<20).map { RunDeviceActivity(device: RunDevice(platform: .android, id: "emulator-\(5554 + $0 * 2)"), lastActiveAt: nil, now: Self.start) }
        let digest = Self.digest(lines, activity: activity)
        #expect(digest.text(now: Self.start.addingTimeInterval(3600), timeZone: RunFixture.timeZone).split(separator: "\n").count <= 40)
        let json = RunMorning.jsonLine(runs: [digest], ended: [], timeZone: RunFixture.timeZone)
        #expect(json.hasPrefix(#"{"version":1,"ok":true,"runs":[{"#))
        #expect(json.contains(#""dropsTotal":200"#) && json.contains(#""personStepsTotal":200"#))
        let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let run = (object?["runs"] as? [[String: Any]])?.first
        #expect((run?["drops"] as? [Any])?.count == RunMorning.jsonLimit)
    }

    @Test("the timeline names a drop and a return instead of calling them ok")
    func timelineWords() {
        let timeline = RunTimeline(dir: "/Users/me/runs/night", state: RunState(label: nil, startedAt: Self.start), entries: Array(Self.night[5...7]), unrecorded: [])
        let text = timeline.text(now: Self.start.addingTimeInterval(100), timeZone: RunFixture.timeZone)
        #expect(text.contains("tap ZZ0000000001 device left (device_not_found)"))
        #expect(text.contains("screenshot ZZ0000000001 device back"))
    }

    // MARK: Drop reasons

    @Test("every reason a device is unavailable is sorted into gone or still there, so a new one cannot slip past the drop record")
    func dropReasonsCoverEveryUnavailableReason() {
        let unavailable = Set(FailureReason.allCases.filter { $0.exitCode == .deviceUnavailable })
        #expect(RunDeviceDrop.reasons.isDisjoint(with: RunDeviceDrop.stillThere))
        #expect(RunDeviceDrop.reasons.union(RunDeviceDrop.stillThere) == unavailable, "sort these into RunDeviceDrop: \(unavailable.subtracting(RunDeviceDrop.reasons.union(RunDeviceDrop.stillThere)).map(\.rawValue).sorted())")
        #expect(RunDeviceDrop.reasons.contains(.deviceNotFound) && RunDeviceDrop.reasons.contains(.deviceNotWired))
    }

    // MARK: Recording drops

    static func startRun(_ fixture: RunFixture, devices: [RunDevice] = [phone]) throws {
        _ = try RunRegistry.start(fixture.folder(), label: nil, masks: RunMasks(), devices: devices, in: fixture.environment())
    }

    static func events(_ fixture: RunFixture) -> [String] {
        fixture.manifest().compactMap(\.event)
    }

    @Test("the first failure that finds a run's device gone writes device_left, repeats write nothing, and its next success writes device_back once")
    func dropRecorder() throws {
        let fixture = try RunFixture()
        fixture.now = Self.start
        try Self.startRun(fixture)
        let environment = fixture.environment()
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: environment)
        fixture.now += 30
        RunRegistry.noteDeviceLeft(Self.phone, command: "screenshot", reason: "device_not_wired", in: environment)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])
        let left = try #require(fixture.manifest().first)
        #expect(left.device == Self.phone.id && left.platform == "android" && left.reason == "device_not_found" && left.exit == 0 && left.args == nil)
        fixture.now += 30
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: environment)
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: environment)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent, RunManifestLine.deviceBackEvent])
        #expect(fixture.manifest().last?.time == fixture.now)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: environment)
        #expect(Self.events(fixture).count == 3)
    }

    @Test("a run started again in the same folder records its own drops, and never a return from a drop an earlier run there left open")
    func reusedFolder() throws {
        let fixture = try RunFixture()
        fixture.now = Self.start
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        _ = try RunRegistry.stop(device: Self.phone, in: fixture.environment())
        fixture.now += 86_400
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        #expect(Self.events(fixture).filter { $0 == RunManifestLine.deviceLeftEvent }.count == 2)
        _ = try RunRegistry.stop(device: Self.phone, in: fixture.environment())
        fixture.now += 86_400
        try Self.startRun(fixture)
        let before = Self.events(fixture)
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: fixture.environment())
        #expect(Self.events(fixture) == before)
    }

    @Test("run stop under OFFSIDER_RUN forgets the folder's open drops, so captures there afterwards never note a return they did not see")
    func overrideStopForgetsDrops() throws {
        let fixture = try RunFixture()
        fixture.now = Self.start
        let variables = ["OFFSIDER_RUN": fixture.folder()]
        let environment = fixture.environment(variables: variables)
        _ = try fixture.start(variables: variables)
        try RunFolder(path: fixture.folder()).append(Self.line("screenshot", at: 0))
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: environment)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])
        let markers = { try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).filter { $0.hasSuffix(RunDeviceDrop.suffix) } }
        #expect(try markers().count == 1)

        _ = try RunRegistry.stop(in: environment)
        #expect(try markers().isEmpty)
        try FileManager.default.removeItem(atPath: fixture.folder())
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: environment)
        #expect(Self.events(fixture).isEmpty)
    }

    @Test("a run a new session takes over keeps its open drop, so the device's return is still noted there")
    func takeoverKeepsDrop() throws {
        let fixture = try RunFixture()
        fixture.now = Self.start
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        RunTests.newSession(after: fixture)
        fixture.now += 600
        let session = fixture.environment(selfPID: 700, parentPID: 600)
        let resumed = try RunRegistry.start(fixture.folder(), label: nil, masks: RunMasks(), devices: [Self.phone], in: session)
        #expect(resumed.tookOver)
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: session)
        #expect(Self.events(fixture).first == RunManifestLine.deviceLeftEvent && Self.events(fixture).last == RunManifestLine.deviceBackEvent)
    }

    static func hasMarker(_ fixture: RunFixture) -> Bool {
        RunDeviceDropMarker.read(phone, in: fixture.runsDirectory) != nil
    }

    @Test("a command that works while the drop is still being written waits for it, so device_left always comes first")
    func returnWaitsForDrop() throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        let looked = DispatchSemaphore(value: 0)
        let table = fixture.processes.processTable
        var working = fixture.environment()
        working.processes = ProcessTable { pid in
            looked.signal()
            return table.lookup(pid)
        }
        let (phone, failing, succeeding, commands) = (Self.phone, fixture.environment(), working, DispatchGroup())
        try RunFolder(path: fixture.folder()).locked {
            DispatchQueue.global().async(group: commands) { RunRegistry.noteDeviceLeft(phone, command: "tap", reason: "device_not_found", in: failing) }
            let deadline = Date().addingTimeInterval(30)
            while !Self.hasMarker(fixture), Date() < deadline { usleep(1_000) }
            DispatchQueue.global().async(group: commands) { RunRegistry.noteDevicesBack([phone], command: "screenshot", in: succeeding) }
            #expect(looked.wait(timeout: .now() + 30) == .success)
            #expect(Self.hasMarker(fixture), "the return took the marker before the drop was written")
        }
        #expect(commands.wait(timeout: .now() + 30) == .success)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent, RunManifestLine.deviceBackEvent])
    }

    @Test("a return whose run cannot be read or written stays owed, and the next command that works records it")
    func failedReturnStaysOwed() throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        var unreadable = fixture.environment()
        unreadable.runsDirectory = { throw CLIError(errorDescription: "The run records cannot be read.", reason: .runUnavailable) }
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: unreadable)
        #expect(Self.hasMarker(fixture))

        let manifest = RunFolder(path: fixture.folder()).file(RunFolder.manifestName)
        chmod(manifest, 0o400)
        Console.$current.withValue(ConsoleCapture().console(out: .agent, err: .agent)) { RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: fixture.environment()) }
        chmod(manifest, 0o600)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])

        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: fixture.environment())
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent, RunManifestLine.deviceBackEvent])
        #expect(!Self.hasMarker(fixture))
    }

    @Test("a command from another session leaves the run's open drop alone while the run can record again, and clears it once it cannot")
    func otherSessionKeepsDrop() throws {
        let fixture = try RunFixture()
        fixture.now = Self.start
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        fixture.processes.add(pid: 500, name: "node", parent: 1)
        fixture.processes.add(pid: 700, name: "offsider", parent: 500)
        let other = fixture.environment(selfPID: 700, parentPID: 500)
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: other)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent] && Self.hasMarker(fixture))

        fixture.processes.remove(pid: 100)
        _ = try RunRegistry.endStale(in: other)
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: other)
        #expect(Self.hasMarker(fixture), "a new session can still take the run over")
        fixture.now += EndedRunMarker.keptFor
        RunRegistry.noteDevicesBack([Self.phone], command: "tap", in: other)
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent] && !Self.hasMarker(fixture))
    }

    @Test("a device the run does not name, nor its manifest, records nothing, so a mistyped id leaves no trace")
    func strangerRecordsNothing() throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        #expect(fixture.manifest().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).allSatisfy { !$0.hasSuffix(RunDeviceDrop.suffix) })
    }

    @Test("a run of every device records the drop of a device its manifest already names")
    func everyDeviceRunUsesManifest() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        _ = try await RunDeviceTests.capture(fixture, on: DeviceID(rawValue: Self.emulator.id, platform: .android))
        RunRegistry.noteDeviceLeft(Self.emulator, command: "tap", reason: "device_not_ready", in: fixture.environment())
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])
    }

    @Test("the drop marker holds no serial in its name and is readable only by its owner")
    func markerIsPrivate() throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        let markers = try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).filter { $0.hasSuffix(RunDeviceDrop.suffix) }
        #expect(markers.count == 1)
        #expect(markers.allSatisfy { !$0.contains(Self.phone.id) })
        #expect(RunDeviceTests.mode((fixture.runsDirectory as NSString).appendingPathComponent(markers[0])) == 0o600)
    }

    // MARK: Through a command

    static func command(_ fixture: RunFixture, name: String = "tap", device: RunDevice? = phone, _ body: () async throws -> Void) async {
        let scope = CommandScope()
        scope.sessionLabel = { nil }
        if let device {
            scope.noteRoute(DeviceRouter.Route(backend: FakeDeviceBackend(platform: device.platform, trees: []), device: DeviceID(rawValue: device.id, platform: device.platform)))
        }
        await PersonStepQueue.$current.withValue(PersonStepQueue(environment: fixture.environment(), command: name, arguments: [])) {
            try? await scope.run { try await body() }
        }
    }

    static func snapshot(_ fixture: RunFixture) throws -> (manifest: Data?, runs: [String]) {
        (FileManager.default.contents(atPath: RunFolder(path: fixture.folder()).file(RunFolder.manifestName)), try FileManager.default.contentsOfDirectory(atPath: fixture.runsDirectory).sorted())
    }

    @Test("a command that works on a device that never left writes nothing anywhere")
    func healthyCommandWritesNothing() async throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        let before = try Self.snapshot(fixture)
        await Self.command(fixture) {}
        let after = try Self.snapshot(fixture)
        #expect(after.manifest == before.manifest && after.runs == before.runs)
    }

    @Test("a command that finds the device gone notes the drop, and a later one that works notes the return", arguments: [
        CLIError(errorDescription: "No device with serial ZZ0000000001 is connected.", reason: .deviceNotFound) as any Error,
        CLIError(errorDescription: "The device is not on the cable.", reason: .deviceNotWired),
        AndroidError(.deviceOffline, "Phone ZZ0000000001 is offline in adb."),
    ])
    func throughCommandScope(_ failure: any Error) async throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        await Self.command(fixture) { throw failure }
        await Self.command(fixture) { throw failure }
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])
        await Self.command(fixture, name: "screenshot") {}
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent, RunManifestLine.deviceBackEvent])
        #expect(fixture.manifest().last?.command == "screenshot")
    }

    /// `login` and `login --fill` wrap what stopped them, and `--json` wraps that again once its report is printed.
    nonisolated static func stoppedLogin(_ cause: AndroidError, json: Bool = false) -> any Error {
        let stopped = LoginFailure(report: .stopped(app: "com.example.app", key: "dev", identity: .filled, password: .notFilled), underlying: cause)
        return json ? ReportedFailure(underlying: stopped, exitCode: stopped.exitCode) : stopped
    }

    nonisolated static func stoppedFill(_ cause: AndroidError) -> any Error {
        LoginFillFailure(report: LoginFillReport(app: "com.example.app", key: "dev", target: .password, fields: []), underlying: cause)
    }

    nonisolated static let offline = AndroidError(.deviceOffline, "Emulator emulator-5554 is offline in adb.")

    @Test("an emulator that goes offline while login types is a drop, and its next working command brings it back", arguments: [
        stoppedLogin(offline), stoppedLogin(offline, json: true), stoppedFill(offline),
    ])
    func offlineMidLogin(_ failure: any Error) async throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture, devices: [Self.emulator])
        await Self.command(fixture, name: "login", device: Self.emulator) { throw failure }
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent])
        #expect(fixture.manifest().last?.reason == "device_not_ready")
        await Self.command(fixture, device: Self.emulator) {}
        #expect(Self.events(fixture) == [RunManifestLine.deviceLeftEvent, RunManifestLine.deviceBackEvent])
    }

    @Test("a device that is there but not ready, locked or still booting is no drop, a login it stopped included", arguments: [
        CLIError(errorDescription: "Locked.", reason: .deviceLocked) as any Error,
        AndroidError(.stillBooting, "Emulator emulator-5554 is still booting."),
        stoppedLogin(AndroidError(.stillBooting, "Emulator emulator-5554 is still booting.")),
    ])
    func notADrop(_ failure: any Error) async throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        await Self.command(fixture) { throw failure }
        #expect(Self.events(fixture).isEmpty)
    }

    @Test("a failure before routing finds the device from the id the command named, and only a drop names one")
    func beforeRouting() {
        let scope = CommandScope()
        let gone = CLIError(errorDescription: "No device named ZZ0000000001.", reason: .deviceNotFound)
        #expect(scope.goneDevice(after: gone, reason: gone.reason.rawValue, named: " ZZ0000000001 ") == Self.phone)
        #expect(scope.goneDevice(after: gone, reason: gone.reason.rawValue, named: "emulator-5554") == Self.emulator)
        let locked = CLIError(errorDescription: "Locked.", reason: .deviceLocked)
        #expect(scope.goneDevice(after: locked, reason: locked.reason.rawValue, named: "ZZ0000000001") == nil)
    }

    // MARK: Status

    @Test("run status --morning lists a device run's person steps and drops, and the run that ended last when none is live")
    func morningStatus() async throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        PersonStepQueue(environment: fixture.environment(), command: "type", arguments: [])
            .record(ask: Self.unlockAsk, exit: 1, reason: "person_required", device: DeviceID(rawValue: Self.phone.id, platform: .android))
        RunRegistry.noteDeviceLeft(Self.phone, command: "tap", reason: "device_not_found", in: fixture.environment())
        let live = try RunRegistry.morning(all: false, in: fixture.environment())
        #expect(live.runs.count == 1 && live.ended.isEmpty)
        #expect(live.runs[0].personSteps.map(\.ask) == [Self.unlockAsk])
        #expect(live.runs[0].drops.map(\.device) == [Self.phone])
        #expect(live.runs[0].more == RunRegistry.stopCommand(fixture.folder()) + " --summary")

        fixture.processes.remove(pid: 100)
        _ = try RunRegistry.morning(all: false, in: fixture.environment())
        fixture.processes.add(pid: 100, name: "node", parent: 1, startTime: 999_999)
        let later = try RunRegistry.morning(all: false, in: fixture.environment())
        #expect(later.runs.isEmpty)
        #expect(later.ended.first?.dir == fixture.folder() && later.ended.first?.more == nil)
        #expect(later.ended.first?.personSteps.count == 1)
    }

    @Test("a run folder others can write to shows none of its manifest's asks as steps, and names the chmod that fixes it")
    func sharedFolderShowsNoAsks() throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        PersonStepQueue(environment: fixture.environment(), command: "type", arguments: [])
            .record(ask: Self.unlockAsk, exit: 1, reason: "person_required", device: DeviceID(rawValue: Self.phone.id, platform: .android))
        #expect(chmod(fixture.folder(), 0o770) == 0)
        let shared = try #require(RunRegistry.morning(all: false, in: fixture.environment()).runs.first)
        #expect(shared.personSteps.isEmpty && shared.unreadNote?.contains("chmod go-w " + VerifyOutput.shellWord(fixture.folder())) == true)
        #expect(!shared.text(now: fixture.now).contains(Self.unlockAsk))
        let json = RunMorning.jsonLine(runs: [shared], ended: [])
        #expect(json.contains("\"sharedFolder\":true") && !json.contains(Self.unlockAsk))
        #expect(chmod(fixture.folder(), 0o700) == 0)
        #expect(try RunRegistry.morning(all: false, in: fixture.environment()).runs.first?.personSteps.map(\.ask) == [Self.unlockAsk])
    }

    @Test("the manifest is read only when the folder is no link, is this user's alone, and the manifest is a file this user owns")
    func privateManifestRead() throws {
        let fixture = try RunFixture()
        try Self.startRun(fixture)
        PersonStepQueue(environment: fixture.environment(), command: "type", arguments: [])
            .record(ask: Self.unlockAsk, exit: 1, reason: "person_required", device: DeviceID(rawValue: Self.phone.id, platform: .android))
        let folder = RunFolder(path: fixture.folder())
        #expect(folder.privateManifestRead().refusal == nil && folder.privateManifestRead().lines.count == 1)
        #expect(folder.privateManifestRead(uid: getuid() + 1).refusal == .notYours)

        let link = fixture.folder() + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: fixture.folder())
        defer { try? FileManager.default.removeItem(atPath: link) }
        #expect(RunFolder(path: link).privateManifestRead().refusal == .link)

        let elsewhere = fixture.folder() + "-elsewhere.ndjson"
        try FileManager.default.moveItem(atPath: folder.file(RunFolder.manifestName), toPath: elsewhere)
        defer { try? FileManager.default.removeItem(atPath: elsewhere) }
        try FileManager.default.createSymbolicLink(atPath: folder.file(RunFolder.manifestName), withDestinationPath: elsewhere)
        let linked = folder.privateManifestRead()
        #expect(linked.refusal == .link && linked.lines.isEmpty)
        #expect(RunRegistry.unreadNote(.link, dir: fixture.folder())?.contains("link") == true)
    }
}
