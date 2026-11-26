import ArgumentParser
import Darwin
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// A host clock the test moves: each delay the session performs and each screenshot advance it.
@MainActor
private final class HoldClock {
    var now: Duration = .zero
    func advance(_ milliseconds: Int) { now += .milliseconds(milliseconds) }
}

/// A device whose screenshot never returns once the finger is down.
@MainActor
final class HangingShotBackend: FakeDeviceBackend {
    convenience init(session: RecordingInputSession) {
        self.init(trees: [FakeUI.tree([])], session: session)
    }

    override func screenshotPNG(for id: DeviceID) async throws -> Data {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
}

@Suite("Screenshots during a held gesture")
@MainActor
struct HoldScreenshotTests {
    private static let start = ["--start-x", "200", "--start-y", "800", "--end-x", "200", "--end-y", "400"]
    private static let press = InputEvent.touch(direction: .down, x: 200, y: 800)
    private static let lift = InputEvent.touch(direction: .up, x: 200, y: 400)

    private static func swipe(_ arguments: [String]) throws -> Swipe {
        try Swipe.parse(start + arguments + ["--device", "emulator-5554"])
    }

    private static func drag(_ arguments: [String]) throws -> Drag {
        try Drag.parse(start + arguments + ["--device", "emulator-5554"])
    }

    private static func report(_ path: String) -> ScreenshotReport {
        ScreenshotReport(path: path, width: 10, height: 20, pixelsPerPoint: 1, region: nil, orientation: nil, upright: true, format: .png)
    }

    /// A session whose delays move `clock`, as the device would take that long.
    private static func session(_ clock: HoldClock, failingOn event: InputEvent? = nil) -> RecordingInputSession {
        let session = RecordingInputSession(failingOn: event)
        session.onPerform = { event in
            if case .delay(let seconds) = event { clock.advance(Int((seconds * 1000).rounded())) }
            if case .composite(let events) = event, case .delay(let seconds)? = events.first { clock.advance(Int((seconds * 1000).rounded())) }
        }
        return session
    }

    // MARK: - Options

    @Test("a screenshot after the --hold-end the caller set is a usage error naming the fix", arguments: ["swipe", "drag"])
    func afterHoldEnd(command: String) {
        let arguments = ["--hold-end", "500", "--screenshot-at", "200", "--screenshot-at", "800"]
        let error = #expect(throws: (any Error).self) {
            if command == "swipe" { _ = try Self.swipe(arguments) } else { _ = try Self.drag(arguments) }
        }
        #expect(error.map { Swipe.message(for: $0).contains("--screenshot-at 800 comes after --hold-end 500. Raise --hold-end to 800") } == true)
    }

    @Test("--screenshot-at outside 0 to 10000 is a usage error", arguments: ["-1", "10001"])
    func offsetRange(value: String) {
        let error = #expect(throws: (any Error).self) { try Self.swipe(["--screenshot-at=\(value)"]) }
        #expect(error.map { Swipe.message(for: $0).contains("--screenshot-at must be from 0 to 10000; got \(value).") } == true)
    }

    @Test("more than 10 screenshots is a usage error")
    func tooMany() {
        let error = #expect(throws: (any Error).self) { try Self.drag((0...10).flatMap { ["--screenshot-at", "\($0 * 10)"] }) }
        #expect(error.map { Swipe.message(for: $0).contains("--screenshot-at takes at most 10 screenshots; got 11.") } == true)
    }

    @Test("--output without --screenshot-at is a usage error")
    func outputAlone() {
        let error = #expect(throws: (any Error).self) { try Self.swipe(["--output", "shot.png"]) }
        #expect(error.map { Swipe.message(for: $0).contains("--output applies to --screenshot-at only.") } == true)
    }

    @Test("--scale or --mask-skip-beneath without --screenshot-at is a usage error, and a bad --scale is refused before anything is sent", arguments: ["swipe", "drag"])
    func captureOptionsNeedScreenshotAt(command: String) {
        func parse(_ arguments: [String]) throws {
            if command == "swipe" { _ = try Self.swipe(arguments) } else { _ = try Self.drag(arguments) }
        }
        for (arguments, message) in [
            (["--scale", "points"], "--scale applies to --screenshot-at only."),
            (["--mask-skip-beneath"], "--mask-skip-beneath applies to --screenshot-at only."),
            (["--mask-id", "email"], "--mask-id applies to --screenshot-at only."),
            (["--mask-emails"], "--mask-emails applies to --screenshot-at only."),
            (["--screenshot-at", "0", "--mask-text", "("], "--mask-text"),
            (["--screenshot-at", "0", "--mask-region", "1,2,3"], "--mask-region"),
            (["--screenshot-at", "0", "--scale", "2"], "--scale takes points or a factor from 0.1 to 1"),
        ] {
            let error = #expect(throws: (any Error).self) { try parse(arguments) }
            #expect(error.map { Swipe.message(for: $0).contains(message) } == true, "\(arguments)")
        }
    }

    @Test("without --hold-end the finger rests until the last screenshot; drag never rests less than its default")
    func holdStretches() throws {
        #expect(try Self.drag(["--screenshot-at", "800", "--screenshot-at", "300"]).finalHoldMilliseconds == 800)
        #expect(try Self.drag(["--screenshot-at", "10"]).finalHoldMilliseconds == Drag.defaultHoldEndMilliseconds)
        #expect(try Self.drag(["--hold-end", "1200", "--screenshot-at", "300"]).finalHoldMilliseconds == 1200)
        #expect(try Self.drag([]).finalHoldMilliseconds == Drag.defaultHoldEndMilliseconds)
        #expect(try Self.swipe(["--screenshot-at", "300"]).holdShots.holdEnd(given: nil, fallback: 0) == 300)
    }

    @Test("one screenshot goes to --output as given; several are numbered before the extension")
    func outputNames() throws {
        #expect(try Self.swipe(["--screenshot-at", "0", "--output", "shots/scrub.png"]).holdShots.outputPath(for: 0) == "shots/scrub.png")
        let two = try Self.swipe(["--screenshot-at", "0", "--screenshot-at", "500", "--output", "shots/scrub.png"]).holdShots
        #expect(two.outputPath(for: 0) == "shots/scrub-1.png")
        #expect(two.outputPath(for: 1) == "shots/scrub-2.png")
        let bare = try Self.swipe(["--screenshot-at", "0", "--screenshot-at", "500", "--output", "shots/scrub"]).holdShots
        #expect(bare.outputPath(for: 1) == "shots/scrub-2")
        let folder = try Self.swipe(["--screenshot-at", "0", "--screenshot-at", "500", "--output", "shots/"]).holdShots
        #expect(folder.outputPath(for: 1) == "shots/")
        #expect(try Self.swipe(["--screenshot-at", "0"]).holdShots.outputPath(for: 0) == nil)
    }

    @Test("the press stops at the end with the finger down; the plain gesture adds only the hold and the lift")
    func pressIsTheGestureWithoutItsEnd() throws {
        let drag = try Self.drag(["--hold-ms", "800", "--hold-end", "300"])
        let full = try drag.dragEvent(from: (x: 200, y: 800), to: (x: 200, y: 400))
        guard case .composite(let press) = try drag.pressEvent(from: (x: 200, y: 800), to: (x: 200, y: 400)), case .composite(let events) = full else {
            Issue.record("expected composites")
            return
        }
        #expect(press.last == .touch(direction: .down, x: 200, y: 400))
        #expect(events == press + [.delay(0.3), Self.lift])

        let swipe = try Self.swipe(["--hold-end", "300"])
        guard case .composite(let swipePress) = try swipe.pressEvent(from: (x: 200, y: 800), to: (x: 200, y: 400)),
              case .composite(let swipeEvents) = try swipe.swipeEvent(from: (x: 200, y: 800), to: (x: 200, y: 400)) else {
            Issue.record("expected composites")
            return
        }
        #expect(swipeEvents == swipePress + [.delay(0.3), Self.lift])
    }

    // MARK: - Timing

    @Test("each screenshot waits for its offset with the finger down, and the lift comes at --hold-end")
    func screenshotsOnTime() async throws {
        let clock = HoldClock()
        let session = Self.session(clock)
        var shots: [HeldScreenshot] = []
        var callsAtShot: [Int] = []
        let capture = HoldCapture(offsets: [200, 600], holdEnd: 1000, uptime: { clock.now })

        let held = try await capture.perform(press: Self.press, lift: Self.lift, on: session) { index in
            callsAtShot.append(session.calls.count)
            clock.advance(150)
            return Self.report("shot-\(index).png")
        } taken: { shots.append($0) }

        #expect(session.calls == [
            .perform(Self.press), .perform(.delay(0.2)), .perform(.delay(0.25)), .perform(.composite([.delay(0.25), Self.lift])),
        ])
        #expect(callsAtShot == [2, 3])
        #expect(shots.map(\.atMs) == [200, 600])
        #expect(shots.map(\.startMs) == [200, 600])
        #expect(shots.map(\.endMs) == [350, 750])
        #expect(held == 1000)
    }

    @Test("a screenshot that overruns the next offset or --hold-end keeps the finger down, and the hold says so")
    func overrun() async throws {
        let clock = HoldClock()
        let session = Self.session(clock)
        var shots: [HeldScreenshot] = []
        let capture = HoldCapture(offsets: [0, 100], holdEnd: 300, uptime: { clock.now })

        let held = try await capture.perform(press: Self.press, lift: Self.lift, on: session) { _ in
            clock.advance(400)
            return Self.report("shot.png")
        } taken: { shots.append($0) }

        #expect(session.calls == [.perform(Self.press), .perform(Self.lift)])
        #expect(shots.map(\.startMs) == [0, 400])
        #expect(held == 800)
    }

    @Test("a failed screenshot lifts the finger before the error goes up, and keeps what was taken")
    func failedScreenshotLifts() async throws {
        let clock = HoldClock()
        let session = Self.session(clock)
        var shots: [HeldScreenshot] = []
        let capture = HoldCapture(offsets: [0, 100], holdEnd: 500, uptime: { clock.now })

        await #expect(throws: FakeInputSessionError.self) {
            _ = try await capture.perform(press: Self.press, lift: Self.lift, on: session) { index in
                if index == 1 { throw FakeInputSessionError() }
                return Self.report("shot.png")
            } taken: { shots.append($0) }
        }
        #expect(session.calls.last == .perform(Self.lift))
        #expect(shots.count == 1)
    }

    @Test("a failed press sends no lift of its own")
    func failedPress() async throws {
        let clock = HoldClock()
        let session = Self.session(clock, failingOn: Self.press)
        let capture = HoldCapture(offsets: [0], holdEnd: 0, uptime: { clock.now })
        var shoots = 0

        await #expect(throws: FakeInputSessionError.self) {
            _ = try await capture.perform(press: Self.press, lift: Self.lift, on: session) { _ in
                shoots += 1
                return Self.report("shot.png")
            } taken: { _ in }
        }
        #expect(session.calls == [.perform(Self.press)])
        #expect(shoots == 0)
    }

    // MARK: - Devices that cannot hold

    @Test("--screenshot-at on a physical iPhone or iPad is refused before anything is sent or made, naming what works", arguments: ["swipe", "drag"])
    func physicalIPhoneRefused(command: String) async throws {
        let folder = NSTemporaryDirectory() + "offsider-hold-\(UUID().uuidString)/"
        let shots = try HoldScreenshotOptions.parse(["--screenshot-at", "100", "--output", folder])
        let udid = "00008110-000000000000001E"

        let error = await #expect(throws: CLIError.self) { try await shots.prepare(command: command, device: udid) }

        #expect(error?.reason == .notSupported)
        #expect(error?.userFacingDescription.contains("--screenshot-at") == true)
        #expect(error?.userFacingDescription.contains("iOS simulator") == true)
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(HoldScreenshotOptions.physicalDeviceRefusal(device: "00000000-0000-0000-0000-000000000001") == nil)
        #expect(HoldScreenshotOptions.physicalDeviceRefusal(device: "R58M123ABC") == nil)
    }

    @Test("a backend that gets ready for a hold is told before the press")
    func holdIsPrepared() async throws {
        final class Preparing: FakeDeviceBackend, HoldPreparing {
            var callsWhenPrepared: Int?
            func prepareHold(for id: DeviceID) async throws { callsWhenPrepared = session.calls.count }
        }
        let backend = Preparing(trees: [FakeUI.tree([])], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let swipe = try Swipe.parse(Self.start + ["--screenshot-at", "0", "--output", path, "--device", "fake-device"])

        try await swipe.holdShots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: DeviceID(rawValue: "fake-device", platform: .ios)), details: InputDetails())

        #expect(backend.callsWhenPrepared == 0)
    }

    // MARK: - Ending early

    /// A hold on a device whose screenshot never returns, until `number` arrives.
    static func holdUntil(_ number: Int32) async throws {
        let session = RecordingInputSession()
        session.onPerform = { event in
            if event == lift { print("lifted") }
            fflush(stdout)
        }
        let swipe = try Swipe.parse(start + ["--screenshot-at", "0", "--device", "fake-device"])
        // A dead process fails the expectation, where a hung one would stop the whole run.
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { Darwin.exit(99) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { kill(getpid(), number) }
        try await swipe.holdShots.perform(
            press: press, lift: lift, holdEnd: 0,
            on: DeviceRouter.Route(backend: HangingShotBackend(session: session), device: DeviceID(rawValue: "fake-device", platform: .ios)),
            details: InputDetails(), watchdog: DeviceWatchdog(grace: 600, readBound: 600) { _ in }
        )
    }

    @Test("SIGTERM during a hold sends the lift, then ends the process as the signal would")
    func sigtermLifts() async {
        let result = await #expect(processExitsWith: .exitCode(143), observing: [\.standardOutputContent]) { @MainActor in
            try await HoldScreenshotTests.holdUntil(SIGTERM)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("lifted"))
    }

    @Test("SIGINT during a hold sends the lift, then ends the process as the signal would")
    func sigintLifts() async {
        let result = await #expect(processExitsWith: .exitCode(130), observing: [\.standardOutputContent]) { @MainActor in
            try await HoldScreenshotTests.holdUntil(SIGINT)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("lifted"))
    }

    // MARK: - Capture

    @Test("the screenshot reads the tree while the finger is down and paints the password field it finds")
    func masksDuringHold() async throws {
        let device = DeviceID(rawValue: "fake-device", platform: .ios)
        let backend = FakeDeviceBackend(
            trees: [FakeUI.tree(width: 390, height: 844, [SecureTextTests.passwordField()])],
            screenshots: [try ScreenshotMaskTests.whitePNG()],
            screen: ScreenshotMaskTests.screen
        )
        var callsAtRead: [Int] = []
        backend.onTreeRead = { callsAtRead.append(backend.session.calls.count) }
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let swipe = try Swipe.parse(Self.start + ["--screenshot-at", "0", "--output", path, "--device", device.rawValue])
        let details = InputDetails()

        try await swipe.holdShots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: device), details: details)

        #expect(callsAtRead == [1])
        #expect(backend.session.calls == [.perform(Self.press), .perform(Self.lift)])
        #expect(details.screenshots.count == 1)
        #expect(details.screenshots.first?.report.path == path)
        #expect(details.screenshots.first?.report.masked == 1)
        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(ScreenshotMaskTests.pixel(image, 600, 870) == ScreenshotMaskTests.black)
    }

    @Test("every command with --screenshot-at looks for the evidence run, so its captures are masked and numbered")
    func recordersCoverEveryHoldCommand() {
        func commands(_ type: any ParsableCommand.Type, path: String) -> [String] {
            let configuration = type.configuration
            let name = configuration.commandName ?? "\(type)".lowercased()
            let here = path.isEmpty ? name : path + " " + name
            let groups = configuration.groupedSubcommands.flatMap(\.subcommands) + configuration.subcommands
            return (type.helpMessage(columns: 200).contains("--screenshot-at") ? [here] : []) + groups.flatMap { commands($0, path: here) }
        }
        let holding = (OffsiderCommand.configuration.groupedSubcommands.flatMap(\.subcommands) + OffsiderCommand.configuration.subcommands)
            .flatMap { commands($0, path: "") }

        #expect(Set(holding).isSuperset(of: ["swipe", "drag"]), "\(holding)")
        for command in holding {
            #expect(EvidenceRecorder.records(command), "\(command) takes --screenshot-at but looks for no run")
        }
    }

    @Test("--scale points makes each held screenshot one pixel per point", arguments: ["swipe", "drag"])
    func scaledHoldShots(command: String) async throws {
        let device = DeviceID(rawValue: "fake-device", platform: .ios)
        let backend = FakeDeviceBackend(trees: [FakeUI.tree(width: 390, height: 844, [])], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let arguments = Self.start + ["--screenshot-at", "0", "--scale", "points", "--output", path, "--device", device.rawValue]
        let shots = command == "swipe" ? try Swipe.parse(arguments).holdShots : try Drag.parse(arguments).holdShots
        let details = InputDetails()

        try await shots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: device), details: details)

        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(image.width == 390 && image.height == 844)
        #expect(details.screenshots.first?.report.pixelsPerPoint == 1)
    }

    @Test("--mask-skip-beneath leaves a run's email beneath a page unpainted in a held screenshot, and without it the email is painted", arguments: [true, false])
    func skipBeneathHoldShots(skip: Bool) async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: RunMasks(emails: true))
        let tree = try ScreenshotMaskTests.stackTree { node in
            var copy = node
            if node.id == "stack-test-depth" { copy.label = "me@example.com" }
            return copy
        }
        let backend = try ScreenshotMaskTests.stackBackend(tree)
        let frame = try #require(tree.roots.flatMap { $0.flattened() }.first { $0.id == "stack-test-depth" }?.frame)
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let arguments = Self.start + ["--screenshot-at", "0", "--output", path, "--device", ScreenshotMaskTests.stackDevice.rawValue] + (skip ? ["--mask-skip-beneath"] : [])
        let shots = try Swipe.parse(arguments).holdShots
        let details = InputDetails()

        try await fixture.command(fixture.recorder("swipe")) {
            try await shots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: ScreenshotMaskTests.stackDevice), details: details)
        }

        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        let report = try #require(details.screenshots.first?.report)
        #expect(ScreenshotMaskTests.point(image, frame.x + 2, frame.y + 2) == (skip ? ScreenshotMaskTests.white : ScreenshotMaskTests.black))
        #expect((report.skippedBeneath ?? [:]).isEmpty == !skip)
    }

    @Test("a hold's screenshot in a run masks the run's emails and adds its manifest line", arguments: ["swipe", "drag"])
    func runMasksHoldShots(command: String) async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: RunMasks(emails: true))
        let device = DeviceID(rawValue: "fake-device", platform: .ios)
        let email = FakeUI.node(.text, label: "me@example.com", frame: FakeUI.frame(100, 200, 200, 40))
        let backend = FakeDeviceBackend(trees: [FakeUI.tree(width: 390, height: 844, [email])], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let arguments = Self.start + ["--screenshot-at", "0", "--output", path, "--device", device.rawValue]
        let shots = command == "swipe" ? try Swipe.parse(arguments).holdShots : try Drag.parse(arguments).holdShots

        try await fixture.command(fixture.recorder(command)) {
            try await shots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: device), details: InputDetails())
        }

        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(ScreenshotMaskTests.point(image, 200, 220) == ScreenshotMaskTests.black)
        let line = try #require(fixture.manifest().first)
        #expect(line.command == command)
        #expect(line.masked == 1)
    }

    @Test("a hold's screenshot takes screenshot's mask flags: ids, text, emails and regions paint, in a run without the email mask too", arguments: ["swipe", "drag"])
    func maskFlagsHoldShots(command: String) async throws {
        let fixture = try RunFixture()
        _ = try fixture.start(masks: RunMasks(emails: false))
        let device = DeviceID(rawValue: "fake-device", platform: .ios)
        let backend = FakeDeviceBackend(trees: [FakeUI.tree(width: 390, height: 844, [
            FakeUI.node(.text, id: "profile-email", label: "Signed in", frame: FakeUI.frame(20, 100, 200, 30)),
            FakeUI.node(.text, label: "me@example.com", frame: FakeUI.frame(20, 200, 200, 30)),
            FakeUI.node(.text, label: "Score 42", frame: FakeUI.frame(20, 300, 200, 30)),
            FakeUI.node(.text, label: "Welcome", frame: FakeUI.frame(20, 400, 200, 30)),
        ])], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let masks = ["--mask-id", "profile-email", "--mask-emails", "--mask-text", "[0-9]", "--mask-region", "300,500,40,40"]
        let arguments = Self.start + ["--screenshot-at", "0", "--output", path, "--device", device.rawValue] + masks
        let shots = command == "swipe" ? try Swipe.parse(arguments).holdShots : try Drag.parse(arguments).holdShots
        let details = InputDetails()

        try await fixture.command(fixture.recorder(command)) {
            try await shots.perform(press: Self.press, lift: Self.lift, holdEnd: 0, on: DeviceRouter.Route(backend: backend, device: device), details: details)
        }

        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        for (x, y) in [(30.0, 110.0), (30, 210), (30, 310), (310, 510)] {
            #expect(ScreenshotMaskTests.point(image, x, y) == ScreenshotMaskTests.black, "\(x), \(y)")
        }
        #expect(ScreenshotMaskTests.point(image, 30, 410) == ScreenshotMaskTests.white)
        let maskedBy = details.screenshots.first?.report.maskedBy
        #expect(maskedBy?[.rules] == 3 && maskedBy?[.region] == 1, "\(String(describing: maskedBy))")
    }

    @Test("--json lists the hold and each screenshot with its timing beside the screenshot's own fields")
    func json() throws {
        let line = InputReport(
            command: "swipe", target: "(200, 800) to (200, 400)", dispatched: .yes,
            holdMs: 1000, screenshots: [HeldScreenshot(atMs: 200, startMs: 203, endMs: 410, report: Self.report("/tmp/scrub.png"))]
        ).jsonLine()

        #expect(line.contains(#""holdMs":1000,"screenshots":[{"atMs":200,"startMs":203,"endMs":410,"path":"/tmp/scrub.png","width":10,"height":20"#))
        #expect(!InputReport(command: "swipe", target: "x", dispatched: .yes).jsonLine().contains("screenshots"))
    }

    @Test("a batch swipe or drag step with --screenshot-at is refused before anything is sent", arguments: ["swipe", "drag"])
    func batchRefuses(command: String) async throws {
        let device = DeviceID(rawValue: "STUB", platform: .ios)
        let session = RecordingInputSession()
        let context = BatchContext(backend: StubBackend(session: session), device: device, axCachePolicy: .perBatch, typeSubmissionMode: .composite, typeChunkSize: 1)
        let arguments = ["--screenshot-at", "100"]

        let error = await #expect(throws: (any Error).self) {
            if command == "swipe" {
                _ = try await Self.swipe(arguments).toBatchPrimitives(context: context, logger: OffsiderLogger())
            } else {
                _ = try await Self.drag(arguments).toBatchPrimitives(context: context, logger: OffsiderLogger())
            }
        }
        #expect(error.map { Swipe.message(for: $0) } == HoldScreenshotOptions.batchMessage)
        #expect(session.calls.isEmpty)
    }
}
