import ArgumentParser
import FBSimulatorControl
import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid
@testable import Offsider

@Suite("Device settings")
@MainActor
struct DeviceSettingsTests {
    @Test("each content size names idb's content size category of the same name")
    func iosIndexes() {
        let pairs: [(ContentSizeCategory, FBSimulatorContentSizeCategory)] = [
            (.extraSmall, .extraSmall), (.small, .small), (.medium, .medium), (.large, .large),
            (.extraLarge, .extraLarge), (.extraExtraLarge, .extraExtraLarge), (.extraExtraExtraLarge, .extraExtraExtraLarge),
            (.accessibilityMedium, .accessibilityMedium), (.accessibilityLarge, .accessibilityLarge),
            (.accessibilityExtraLarge, .accessibilityExtraLarge), (.accessibilityExtraExtraLarge, .accessibilityExtraExtraLarge),
            (.accessibilityExtraExtraExtraLarge, .accessibilityExtraExtraExtraLarge),
        ]
        #expect(pairs.count == ContentSizeCategory.allCases.count)
        for (category, idb) in pairs {
            #expect(category.iosIndex == idb.rawValue, "\(category.rawValue)")
            #expect(ContentSizeCategory(iosIndex: idb.rawValue) == category)
        }
        #expect(ContentSizeCategory(iosIndex: 0) == nil)
        #expect(ContentSizeCategory(iosIndex: 13) == nil)
    }

    @Test("Android font scales grow with the size, large is 1.0, and each scale reads back as its own size")
    func androidScales() {
        let scales = ContentSizeCategory.allCases.map(\.androidFontScale)
        #expect(zip(scales, scales.dropFirst()).allSatisfy { $0 < $1 })
        #expect(ContentSizeCategory.large.androidFontScale == 1.0)
        #expect(ContentSizeCategory.nearest(androidFontScale: 1.0) == .large)
        #expect(ContentSizeCategory.nearest(androidFontScale: 1.12) == .extraLarge)
        #expect(ContentSizeCategory.nearest(androidFontScale: 9) == .accessibilityExtraExtraExtraLarge)
        for category in ContentSizeCategory.allCases {
            #expect(ContentSizeCategory.nearest(androidFontScale: category.androidFontScale) == category)
        }
    }

    @Test("reset is large, and an unknown size lists every name")
    func parseSizes() throws {
        #expect(try ContentSizeCategory.parse("reset") == .large)
        #expect(try ContentSizeCategory.parse("Accessibility-Large") == .accessibilityLarge)
        #expect(throws: DeviceSettingsError("Unknown size 'xl'. Use one of: extra-small, small, medium, large, extra-large, extra-extra-large, extra-extra-extra-large, accessibility-medium, accessibility-large, accessibility-extra-large, accessibility-extra-extra-large, accessibility-extra-extra-extra-large, reset.")) {
            try ContentSizeCategory.parse("xl")
        }
    }

    @Test("the home edge lands on the physical bottom edge, on the side the device name gives", arguments: [
        (DeviceOrientation.landscapeLeft, (x: 874.0, y: 201.0)),
        (.landscapeRight, (x: 0.0, y: 201.0)),
        (.portraitUpsideDown, (x: 201.0, y: 0.0)),
        (.portrait, (x: 201.0, y: 874.0)),
    ] as [(DeviceOrientation, (x: Double, y: Double))])
    func homeEdge(orientation: DeviceOrientation, homeEdgeMidpoint: (x: Double, y: Double)) {
        let physical = OrientationCoordinateMath.translateToPhysical(
            x: homeEdgeMidpoint.x, y: homeEdgeMidpoint.y,
            orientation: orientation.coordinateOrientation, portraitWidth: 402, portraitHeight: 874
        )
        #expect(abs(physical.y - 874) < 0.001)
        #expect(abs(physical.x - 201) < 0.001)
    }

    @Test("names, coordinate orientations, idb events and Android rotations round trip", arguments: DeviceOrientation.allCases)
    func mappingRoundTrips(orientation: DeviceOrientation) {
        #expect(DeviceOrientation(coordinateOrientation: orientation.coordinateOrientation) == orientation)
        #expect(DeviceOrientation(androidRotation: orientation.androidRotation) == orientation)
        #expect(FBSimulatorHIDDeviceOrientation(rawValue: orientation.iosEventValue) != nil)
        #expect(orientation.isLandscape == orientation.rawValue.hasPrefix("landscape"))
    }

    @Test("device names give idb's events, Android rotations and degrees as Maestro and devicectl name them", arguments: [
        (DeviceOrientation.portrait, Int32(1), 0, 0),
        (.landscapeLeft, 3, 1, 90),
        (.portraitUpsideDown, 2, 2, 180),
        (.landscapeRight, 4, 3, 270),
    ] as [(DeviceOrientation, Int32, Int, Int)])
    func deviceNames(orientation: DeviceOrientation, event: Int32, rotation: Int, degrees: Int) {
        #expect(orientation.iosEventValue == event)
        #expect(orientation.androidRotation == rotation)
        #expect(orientation.rotationDegrees == degrees)
        #expect(DeviceOrientation(rotationDegrees: degrees) == orientation)
        #expect(orientation.coordinateOrientation.rotationDegrees == degrees)
    }

    @Test("landscape-left is the interface landscape-right SimulatorKit reports as 4")
    func landscapeLeftIsInterfaceLandscapeRight() {
        #expect(DeviceOrientation.landscapeLeft.coordinateOrientation == .landscapeFlipped)
        #expect(DeviceOrientation.landscapeRight.coordinateOrientation == .landscape)
    }

    @Test("degrees that are not a quarter turn name no orientation", arguments: [45, -90, 360, 450])
    func unknownDegrees(degrees: Int) {
        #expect(DeviceOrientation(rotationDegrees: degrees) == nil)
    }

    @Test("a landscape-natural display offsets user_rotation by three quarters, and reads back", arguments: DeviceOrientation.allCases)
    func landscapeNatural(orientation: DeviceOrientation) {
        let rotation = orientation.androidRotation(naturalIsLandscape: true)
        #expect(rotation == (orientation.androidRotation + 3) % 4)
        #expect(DeviceOrientation(androidRotation: rotation, naturalIsLandscape: true) == orientation)
        #expect(orientation.androidRotation(naturalIsLandscape: false) == orientation.androidRotation)
    }

    @Test("portrait on a landscape-natural display is user_rotation 3")
    func landscapeNaturalPortrait() {
        #expect(DeviceOrientation.portrait.androidRotation(naturalIsLandscape: true) == 3)
        #expect(DeviceOrientation(androidRotation: 0, naturalIsLandscape: true) == .landscapeLeft)
        #expect(DeviceOrientation(androidRotation: 4, naturalIsLandscape: true) == nil)
    }

    @Test("JSON lines keep their field order and nulls")
    func reports() {
        #expect(DeviceSettingsReport.appearance(.dark, previous: .light) == #"{"appearance":"dark","previous":"light"}"#)
        #expect(DeviceSettingsReport.appearance(.light, previous: nil) == #"{"appearance":"light","previous":null}"#)
        #expect(DeviceSettingsReport.contentSize(ContentSizeReading(category: .accessibilityLarge, fontScale: nil), previous: ContentSizeReading(category: .large, fontScale: nil))
            == #"{"contentSize":"accessibility-large","previous":"large","fontScale":null}"#)
        #expect(DeviceSettingsReport.contentSize(ContentSizeReading(category: .extraExtraLarge, fontScale: 1.3), previous: nil)
            == #"{"contentSize":"extra-extra-large","previous":null,"fontScale":1.3}"#)
        #expect(DeviceSettingsReport.orientation(.landscapeLeft, previous: .portrait, screen: UIScreenInfo(width: 874, height: 402))
            == #"{"orientation":"landscape-left","rotation":90,"previous":"portrait","screen":{"width":874,"height":402},"autoRotate":null,"userRotation":null}"#)
        let rotation = RotationReport(
            before: AutoRotateState(accelerometerRotation: 1, userRotation: 0), now: AutoRotateState(accelerometerRotation: 0, userRotation: 1), restored: false
        )
        #expect(DeviceSettingsReport.orientation(.landscapeLeft, previous: .portrait, screen: nil, rotation: rotation)
            == #"{"orientation":"landscape-left","rotation":90,"previous":"portrait","screen":null,"autoRotate":{"before":true,"now":false,"restored":false},"userRotation":{"before":0,"now":1}}"#)
    }

    @Test("human lines say what changed")
    func lines() {
        #expect(AppearanceCommand.line(.dark, previous: .light) == "Appearance: dark (was light)")
        #expect(AppearanceCommand.line(.light, previous: .light) == "Appearance: light")
        #expect(ContentSizeCommand.line(ContentSizeReading(category: .accessibilityLarge, fontScale: nil), previous: ContentSizeReading(category: .large, fontScale: nil))
            == "Content size: accessibility-large (was large)")
        #expect(ContentSizeCommand.line(ContentSizeReading(category: .extraLarge, fontScale: 1.15), previous: nil)
            == "Content size: extra-large, font scale 1.15")
        #expect(OrientationCommand.line(.landscapeRight, screen: UIScreenInfo(width: 874, height: 402), platform: .ios)
            == "Orientation: landscape-right (874 x 402 pt)")
        #expect(OrientationCommand.line(.portrait, screen: UIScreenInfo(width: 411.43, height: 923.43), platform: .android)
            == "Orientation: portrait (411.43 x 923.43 dp)")
    }

    // MARK: content-size restart note

    static let simulator = DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)
    static let large = ContentSizeReading(category: .large, fontScale: nil)
    static let huge = ContentSizeReading(category: .accessibilityLarge, fontScale: nil)

    /// A simulator whose centre answers from `executable`'s process, as idb's point read gives it.
    static func note(front executable: String?, previous: ContentSizeReading? = large, current: ContentSizeReading = huge) async -> Notice? {
        let backend = ProbingFakeBackend(trees: [], screen: UIScreenInfo(width: 402, height: 874))
        backend.probeHit = FakeUI.node(.button, frame: FakeUI.frame(0, 0, 10, 10), pid: 4242)
        return await ContentSizeCommand.restartNote(current, previous: previous, on: DeviceRouter.Route(backend: backend, device: simulator), processPath: { _ in executable })
    }

    /// A `.app` on disk whose Info.plist names `bundleID`, and the path of its executable.
    static func appExecutable(_ bundleID: String) throws -> String {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("content-size-\(UUID().uuidString)/Demo.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID], format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Info.plist"))
        return app.appendingPathComponent("Demo").path
    }

    @Test("a size change on a simulator with an app in front names the restart that shows it, filled in")
    func restartNoteNamesTheApp() async throws {
        let executable = try Self.appExecutable("com.mpalmes.offsider.playground")
        defer { try? FileManager.default.removeItem(atPath: ((executable as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent) }
        let note = try #require(await Self.note(front: executable))
        let restart = "offsider app launch --restart --app com.mpalmes.offsider.playground --device \(Self.simulator.rawValue)"
        #expect(note.command == restart)
        #expect(note.agentText?.contains("may keep some old text measurements until it restarts") == true)
        #expect(note.agentText?.contains("`\(restart)`") == true)
        #expect(note.agentText?.contains("rn open again with --restart") == true)
        #expect(AgentRenderer.notice(note).hasPrefix("Note: com.mpalmes.offsider.playground may keep"))
    }

    @Test("no restart note on the home screen, for an unchanged size, or on Android, which recreates the screen")
    func restartNoteOnlyWhenItMatters() async throws {
        #expect(await Self.note(front: "/Library/Developer/Runtime/CoreServices/SpringBoard.app/SpringBoard") == nil)
        #expect(await Self.note(front: "/Applications/Demo.app/Demo", previous: Self.huge) == nil)
        let android = DeviceRouter.Route(backend: FakeDeviceBackend(platform: .android, trees: []), device: DeviceID(rawValue: "emulator-5554", platform: .android))
        #expect(await ContentSizeCommand.restartNote(Self.huge, previous: Self.large, on: android) == nil)
    }

    @Test("when the front app cannot be read cheaply the note still prints, with a placeholder for the app")
    func restartNoteWithoutAFrontRead() async throws {
        let unread = try #require(await Self.note(front: nil))
        #expect(unread.command == nil, "a Try line is a command to run, never one with a blank to fill")
        #expect(unread.agentText?.contains("`offsider app launch --restart --app <bundle-id> --device \(Self.simulator.rawValue)`") == true)
        #expect(unread.agentText?.hasPrefix("The app in front may keep") == true)
        #expect(await Self.note(front: "/Applications/Demo.app/Demo", previous: nil) != nil, "an unread earlier size counts as a change")
    }

    @Test("an iPhone has no cheap front-app read, so a change always notes the restart, naming the allowance's only app")
    func restartNoteOnAnIPhone() async throws {
        let phone = DeviceID(rawValue: "00008130-0000000000000ABC", platform: .ios)
        func route(_ apps: [String]) -> DeviceRouter.Route {
            let allowance = DeviceAllowance(platform: .ios, key: phone.rawValue, name: "Test iPhone", added: Date(), expires: nil, apps: apps)
            return DeviceRouter.Route(backend: FakeDeviceBackend(trees: []), device: phone, allowance: allowance)
        }
        let pinned = try #require(await ContentSizeCommand.restartNote(Self.huge, previous: Self.large, on: route(["com.mpalmes.offsider.playground"])))
        #expect(pinned.command == "offsider app launch --restart --app com.mpalmes.offsider.playground --device \(phone.rawValue)")
        let several = try #require(await ContentSizeCommand.restartNote(Self.huge, previous: Self.large, on: route(["com.mpalmes.offsider.playground", "com.example.two"])))
        #expect(several.command == nil && several.agentText?.contains("--app <bundle-id>") == true)
    }

    @Test("--json stays one object on stdout, with the restart note on stderr")
    func restartNoteKeepsJSONClean() {
        let capture = ConsoleCapture()
        let console = capture.console(out: .agent, err: .agent)
        let note = ContentSizeCommand.restartNote(front: .app("com.mpalmes.offsider.playground"), device: Self.simulator)
        DevicePersonView.emit(DeviceSettingsReport.contentSize(Self.huge, previous: Self.large), json: true, person: [], notices: note.map { [$0] } ?? [], console: console)
        #expect(capture.out == #"{"contentSize":"accessibility-large","previous":"large","fontScale":null}"# + "\n")
        #expect(capture.err.hasPrefix("Note: com.mpalmes.offsider.playground may keep some old text measurements"))
    }

    @Test("an Android night mode of auto reads as a schedule, and setting dark still works with no previous value")
    @MainActor
    func scheduledNightMode() async throws {
        let (backend, _, emulator) = try AndroidDeviceControlsTests.setUp(night: "auto")
        let device = AndroidDeviceControlsTests.device

        #expect(try await AppearanceCommand.report(nil, json: false, on: device, settings: backend) == "Appearance: auto (follows the system schedule)")
        #expect(try await AppearanceCommand.report(nil, json: true, on: device, settings: backend) == #"{"appearance":"auto","previous":null}"#)
        #expect(try await AppearanceCommand.report(.dark, json: false, on: device, settings: backend) == "Appearance: dark")
        #expect(emulator.night == "yes")
        #expect(try await AppearanceCommand.report(.light, json: true, on: device, settings: backend) == #"{"appearance":"light","previous":"dark"}"#)
    }

    @Test("an iOS content size index outside the known sizes is an error, not large", arguments: [0, 13])
    func unknownIOSContentSize(index: Int) throws {
        let device = DeviceID(rawValue: "SIM", platform: .ios)
        #expect(throws: CLIError.self) { try IOSBackend.contentSizeReading(iosIndex: index, on: device) }
        #expect(try IOSBackend.contentSizeReading(iosIndex: 4, on: device).category == .large)
    }

    @Test("bad values are usage errors naming the choices", arguments: [
        (["appearance", "dim"], "Unknown appearance 'dim'. Use light, dark or (Android) auto."),
        (["content-size", "xl"], "Unknown size 'xl'."),
        (["orientation", "sideways"], "Unknown orientation 'sideways'. Use one of: portrait, landscape-left, landscape-right, portrait-upside-down."),
        (["orientation", "portrait", "--timeout", "0"], "--timeout must be from 0.5 to 60 seconds; got 0."),
        (["orientation", "portrait", "--rotation", "90"], "Give an orientation or --rotation, not both."),
        (["orientation", "--rotation", "45"], "--rotation takes 0, 90, 180 or 270; got 45."),
        (["posture", "flat"], "Unknown posture 'flat'. Use one of: closed, half-opened, open."),
        (["posture", "unknown"], "Unknown posture 'unknown'. Use one of: closed, half-opened, open."),
        (["posture", "--timeout", "61"], "--timeout must be from 0.5 to 60 seconds; got 61."),
        (["shake"], "shake is iOS only: Android emulators have no shake event."),
    ])
    func validation(arguments: [String], message: String) {
        do {
            _ = try OffsiderCommand.parseAsRoot(arguments + ["--device", arguments == ["shake"] ? "Pixel_9" : "emulator-5554"])
            Issue.record("expected a usage error")
        } catch {
            #expect(OffsiderCommand.exitCode(for: error) == .validationFailure)
            #expect(OffsiderCommand.message(for: error).contains(message))
        }
    }

    @Test("reading needs no value, and values are case-insensitive")
    func optionalValues() throws {
        #expect(try AppearanceCommand.parse(["--device", "x"]).target() == nil)
        #expect(try AppearanceCommand.parse(["Dark", "--device", "x"]).target() == .dark)
        #expect(try OrientationCommand.parse(["Landscape-Left", "--device", "x"]).target() == .landscapeLeft)
        #expect(try OrientationCommand.parse(["--rotation", "90", "--device", "x"]).target() == .landscapeLeft)
        #expect(try OrientationCommand.parse(["--rotation", "270", "--device", "x"]).target() == .landscapeRight)
        #expect(try OrientationCommand.parse(["--rotation", "0", "--device", "x"]).target() == .portrait)
        #expect(try PostureCommand.parse(["Half-Opened", "--device", "x"]).target() == .halfOpened)
        #expect(try PostureCommand.parse(["--device", "x"]).target() == nil)
        #expect(try ContentSizeCommand.parse(["reset", "--device", "x", "--json"]).target() == .large)
    }

    @Test("an iOS orientation timeout names the target, the wait and the device", arguments: [
        (DeviceOrientation.landscapeRight, "The simulator did not turn to landscape-right within 5 s. The frontmost app supports portrait only, this iOS runtime ignored the turn, or the app stopped following turns. Check with `offsider orientation --device D`. If an app that allows it still will not turn, run `offsider button home --device D`, then `offsider orientation portrait --device D`, and launch the app again."),
        (.portraitUpsideDown, "The simulator did not turn to portrait-upside-down within 5 s. The frontmost app does not support portrait-upside-down, this iOS runtime ignored the turn, or the app stopped following turns. Check with `offsider orientation --device D`. If an app that allows it still will not turn, run `offsider button home --device D`, then `offsider orientation portrait --device D`, and launch the app again."),
    ])
    func timeoutMessage(target: DeviceOrientation, message: String) {
        #expect(OrientationCommand.timeoutMessage(target: target, timeout: 5, platform: .ios, device: "D") == message)
    }

    @Test("an Android timeout names a USB phone as a phone and an emulator as an emulator, and says how to put auto-rotate back")
    func androidTimeoutMessage() {
        let phone = OrientationCommand.timeoutMessage(target: .landscapeLeft, timeout: 10, platform: .android, device: "P", physical: true)
        #expect(phone.hasPrefix("The phone P did not turn to landscape-left within 10 s."))
        #expect(!phone.contains("emulator"))
        #expect(phone.contains("`offsider orientation portrait --device P` puts auto-rotate back"))
        let emulator = OrientationCommand.timeoutMessage(target: .landscapeLeft, timeout: 10, platform: .android, device: "emulator-5554")
        #expect(emulator.hasPrefix("The emulator did not turn"))
    }

    @Test("an iPhone orientation timeout says the screen turns only while awake and unlocked, and offers turning it by hand")
    func physicalTimeoutMessage() {
        let message = OrientationCommand.timeoutMessage(target: .landscapeRight, timeout: 5, platform: .ios, device: "D", physical: true)
        #expect(!message.contains("simulator"))
        #expect(message.contains("awake and unlocked"))
        #expect(message.contains("rotate the device by hand"))
        #expect(message.hasSuffix("`offsider orientation --device D`."))
    }
}

@Suite("State wait")
@MainActor
struct StateWaitTests {
    final class Device {
        var reads: [DeviceOrientation?]
        var requests = 0
        var readCount = 0

        init(reads: [DeviceOrientation?]) {
            self.reads = reads
        }

        func read() -> DeviceOrientation? {
            readCount += 1
            return reads.count > 1 ? reads.removeFirst() : reads.first ?? nil
        }
    }

    private func run(_ device: Device, _ clock: ScriptedClock, timeout: TimeInterval = 5) async throws -> StateWait.Outcome<DeviceOrientation> {
        let poll = clock.poll
        return try await StateWait.run(
            target: .landscapeLeft,
            timeout: timeout,
            read: { device.read() },
            request: { device.requests += 1 },
            sleep: poll.sleep,
            now: poll.now
        )
    }

    @Test("already there is reached on the first read, without sending again")
    func alreadyThere() async throws {
        let device = Device(reads: [.landscapeLeft])
        #expect(try await run(device, ScriptedClock()) == .reached)
        #expect(device.readCount == 1)
        #expect(device.requests == 0)
    }

    @Test("a change that lands after a few polls is reached")
    func reachedLater() async throws {
        let device = Device(reads: [.portrait, .portrait, .landscapeLeft])
        let clock = ScriptedClock()
        #expect(try await run(device, clock) == .reached)
        #expect(device.readCount == 3)
        #expect(abs(clock.now - 0.2) < 0.0001)
    }

    @Test("a device that never changes times out with its last reading, after one resend halfway")
    func timesOut() async throws {
        let device = Device(reads: [.portrait])
        let clock = ScriptedClock()
        #expect(try await run(device, clock, timeout: 1) == .timedOut(last: .portrait))
        #expect(device.requests == 1)
        #expect(clock.now >= 1)
        #expect(clock.now < 1.2)
    }

    @Test("postures wait the same way")
    func postures() async throws {
        var reads: [Posture?] = [.closed, .halfOpened, .open]
        let clock = ScriptedClock()
        let poll = clock.poll
        let outcome = try await StateWait.run(
            target: Posture.open, timeout: 5,
            read: { reads.removeFirst() }, request: {}, sleep: poll.sleep, now: poll.now
        )
        #expect(outcome == .reached)
        #expect(reads.isEmpty)
    }
}

@Suite("Android rotation plan")
struct RotationPlanTests {
    static let autoOn = AutoRotateState(accelerometerRotation: 1, userRotation: 0)
    static let boot = "emulator 1790000000.000001"

    @Test("the first turn away from portrait records auto-rotate and user_rotation for this boot")
    func recordsFirstTurn() {
        let plan = RotationPlan.make(before: Self.autoOn, target: .landscapeLeft, record: nil, bootMarker: Self.boot, turning: true)
        #expect(plan == RotationPlan(recordToWrite: RotationRecord(accelerometerRotation: 1, userRotation: 0, bootMarker: Self.boot), deleteRecord: false, restoreAccelerometer: nil, sendsTurn: true))
    }

    @Test("a later turn keeps the first record, since auto-rotate is already off by then")
    func keepsFirstRecord() {
        let record = RotationRecord(accelerometerRotation: 1, userRotation: 0, bootMarker: Self.boot)
        let plan = RotationPlan.make(before: AutoRotateState(accelerometerRotation: 0, userRotation: 1), target: .landscapeRight, record: record, bootMarker: Self.boot, turning: true)
        #expect(plan?.recordToWrite == nil)
        #expect(plan?.deleteRecord == false)
    }

    @Test("portrait sends the turn and restores both settings from this boot's record, even on a screen already portrait or with auto-rotate unreadable", arguments: [true, false])
    func portraitRestores(turning: Bool) {
        let record = RotationRecord(accelerometerRotation: 1, userRotation: 2, bootMarker: Self.boot)
        #expect(RotationPlan.make(before: nil, target: .portrait, record: record, bootMarker: Self.boot, turning: turning)
            == RotationPlan(recordToWrite: nil, deleteRecord: true, restoreAccelerometer: 1, restoreUserRotation: 2, sendsTurn: true))
    }

    @Test("portrait leaves user_rotation at portrait when auto-rotate was off, since writing it back would turn the screen away")
    func portraitKeepsLockedRotation() {
        let record = RotationRecord(accelerometerRotation: 0, userRotation: 1, bootMarker: Self.boot)
        let plan = RotationPlan.make(before: nil, target: .portrait, record: record, bootMarker: Self.boot, turning: false)
        #expect(plan?.restoreAccelerometer == 0)
        #expect(plan?.restoreUserRotation == nil)
        let corrupt = RotationRecord(accelerometerRotation: 1, userRotation: 7, bootMarker: Self.boot)
        #expect(RotationPlan.make(before: nil, target: .portrait, record: corrupt, bootMarker: Self.boot, turning: false)?.restoreUserRotation == nil)
    }

    @Test("a turn to portrait with no record first records auto-rotate, then writes it back")
    func portraitTurnWithoutRecord() {
        #expect(RotationPlan.make(before: Self.autoOn, target: .portrait, record: nil, bootMarker: Self.boot, turning: true)
            == RotationPlan(recordToWrite: RotationRecord(accelerometerRotation: 1, userRotation: 0, bootMarker: Self.boot), deleteRecord: true, restoreAccelerometer: 1, restoreUserRotation: 0, sendsTurn: true))
    }

    @Test("with no turn and no record, nothing is recorded or written", arguments: [DeviceOrientation.portrait, .landscapeLeft])
    func noTurnNoRecord(target: DeviceOrientation) {
        #expect(RotationPlan.make(before: Self.autoOn, target: target, record: nil, bootMarker: Self.boot, turning: false)
            == RotationPlan(recordToWrite: nil, deleteRecord: false, restoreAccelerometer: nil))
    }

    @Test("a turn with no record for this boot and unreadable auto-rotate has no plan", arguments: [DeviceOrientation.portrait, .landscapeLeft])
    func unreadableRefused(target: DeviceOrientation) {
        let stale = RotationRecord(accelerometerRotation: 1, userRotation: 0, bootMarker: "emulator 1.000000")
        #expect(RotationPlan.make(before: nil, target: target, record: stale, bootMarker: Self.boot, turning: true) == nil)
        #expect(RotationPlan.make(before: AutoRotateState(accelerometerRotation: 1, userRotation: nil), target: target, record: nil, bootMarker: Self.boot, turning: true) == nil)
    }

    @Test("a record from an earlier boot is never restored: a turn replaces it with the current settings")
    func staleBootMarker() {
        let stale = RotationRecord(accelerometerRotation: 1, userRotation: 0, bootMarker: "emulator 1.000000")
        let off = AutoRotateState(accelerometerRotation: 0, userRotation: 0)
        #expect(RotationPlan.make(before: off, target: .portrait, record: stale, bootMarker: Self.boot, turning: true)?.restoreAccelerometer == 0)
        let turn = RotationPlan.make(before: off, target: .landscapeLeft, record: stale, bootMarker: Self.boot, turning: true)
        #expect(turn?.recordToWrite == RotationRecord(accelerometerRotation: 0, userRotation: 0, bootMarker: Self.boot))
    }

    @Test("the read script's two lines parse, with null as 0, then the boot id when readable; the record round-trips")
    func parsing() {
        #expect(AutoRotateState.parse("1\n0\n") == AutoRotateState(accelerometerRotation: 1, userRotation: 0))
        #expect(AutoRotateState.parse("null\n3\n") == AutoRotateState(accelerometerRotation: 0, userRotation: 3))
        #expect(AutoRotateState.parse("1\n") == nil)
        #expect(AutoRotateState.parse("1\n0\n4C2B6F1E-9D3A-4F0B-8E2D-1A2B3C4D5E6F\n")?.bootID == "4c2b6f1e-9d3a-4f0b-8e2d-1a2b3c4d5e6f")
        #expect(AutoRotateState.parse("1\n0\ncat: boot_id: Permission denied\n")?.bootID == nil)
        let record = RotationRecord(accelerometerRotation: 1, userRotation: 2, bootMarker: nil)
        #expect(RotationRecord.parse(record.fileContents) == record)
    }
}

/// Records each orientation it is asked to turn to.
@MainActor
final class RecordingTurnBackend: TurningFakeBackend {
    private(set) var requested: [DeviceOrientation] = []

    override func requestOrientation(_ orientation: DeviceOrientation, on id: DeviceID) async throws {
        requested.append(orientation)
    }
}

@Suite("Orientation turn")
@MainActor
struct OrientationTurnTests {
    static let simulator = DeviceID(rawValue: "SIM", platform: .ios)
    static let iPhone = DeviceID(rawValue: "00008130-0000000000000ABC", platform: .ios)

    func turn(_ backend: RecordingTurnBackend, on device: DeviceID, from previous: DeviceOrientation? = .portrait) async throws {
        let poll = ScriptedClock().poll
        try await OrientationCommand.turnWaiting(
            to: .landscapeLeft, from: previous, timeout: 1, on: device, deviceName: "D", turner: backend, sleep: poll.sleep, now: poll.now
        )
    }

    @Test("a turn the screen follows is sent once and not undone")
    func reached() async throws {
        let backend = RecordingTurnBackend(orientations: [.portrait, .landscapeLeft], screenshots: [], screen: nil)
        try await turn(backend, on: Self.simulator)
        #expect(backend.requested == [.landscapeLeft])
    }

    @Test("a simulator whose screen already shows the target is still told it, as it can hold another turn a later app or fold would take")
    func simulatorAlreadyThereIsTold() async throws {
        let backend = RecordingTurnBackend(orientations: [.landscapeLeft], screenshots: [], screen: nil)
        try await turn(backend, on: Self.simulator, from: .landscapeLeft)
        #expect(backend.requested == [.landscapeLeft])
    }

    @Test("an iPhone whose screen already shows the target is sent nothing")
    func iPhoneAlreadyThereSendsNothing() async throws {
        let backend = RecordingTurnBackend(orientations: [.landscapeLeft], screenshots: [], screen: nil)
        try await turn(backend, on: Self.iPhone, from: .landscapeLeft)
        #expect(backend.requested.isEmpty)
    }

    @Test("a simulator whose screen never turns is turned back, so a later app or fold does not take the orientation")
    func simulatorTurnedBack() async {
        let backend = RecordingTurnBackend(orientations: [.portrait], screenshots: [], screen: nil)
        await #expect {
            try await turn(backend, on: Self.simulator)
        } throws: { "\($0)".contains("did not turn to landscape-left within 1 s, so Offsider turned it back to portrait.") }
        #expect(backend.requested.first == .landscapeLeft)
        #expect(backend.requested.last == .portrait)
    }

    @Test("a turn that times out is not turned back when the earlier orientation is unknown, or on Android, where auto-rotate's record restores it", arguments: [
        (DeviceID(rawValue: "SIM", platform: .ios), DeviceOrientation?.none),
        (DeviceID(rawValue: "emulator-5554", platform: .android), DeviceOrientation?.some(.portrait)),
    ])
    func notTurnedBack(device: DeviceID, previous: DeviceOrientation?) async {
        let backend = RecordingTurnBackend(orientations: [.portrait], screenshots: [], screen: nil)
        await #expect(throws: CLIError.self) { try await turn(backend, on: device, from: previous) }
        #expect(!backend.requested.isEmpty && backend.requested.allSatisfy { $0 == .landscapeLeft })
    }

    @Test("an iPhone keeps the orientation it took, as its screen follows once it is awake and unlocked")
    func physicalKeepsTurn() async {
        let backend = RecordingTurnBackend(orientations: [.portrait], screenshots: [], screen: nil)
        await #expect(throws: CLIError.self) { try await turn(backend, on: Self.iPhone) }
        #expect(!backend.requested.contains(.portrait))
    }
}
