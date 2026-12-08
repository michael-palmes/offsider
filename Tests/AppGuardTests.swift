import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// What a person at the Mac was asked, and what they answer.
private final class Asks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    let approves: Bool

    init(approves: Bool) {
        self.approves = approves
    }

    var reasons: [String] { lock.withLock { asked } }

    func ask(_ reason: String) throws {
        lock.withLock { asked.append(reason) }
        if !approves { throw CLIError.personRequired("declined", ask: "Can you approve it?") }
    }
}

@MainActor
@Suite("The app guard in front of input")
struct AppGuardTests {
    static let app = "com.mpalmes.offsider.playground"
    static let device = DeviceID(rawValue: "recording", platform: .ios)
    static let order = GuardRule(name: "Place an order", action: .ask, control: GuardMatcher(id: "order-confirm"))
    static let password = GuardRule(name: "Password", action: .never, control: GuardMatcher(label: "Change password"))

    static let screen = FakeUI.tree([
        FakeUI.node(.button, id: "order-confirm", label: "Buy now", frame: FakeUI.frame(20, 600, 200, 44)),
        FakeUI.node(.button, label: "Change password", frame: FakeUI.frame(20, 700, 200, 44)),
        FakeUI.node(.button, id: "details", label: "Details", frame: FakeUI.frame(20, 300, 200, 44)),
    ])

    static func rules(_ rules: [GuardRule] = [order, password], askUsers: [String]? = nil, sealIntact: Bool = true) -> GuardSources.Loaded {
        var loaded = GuardSources.Loaded()
        loaded.approvals = GuardApprovals().approving(GuardConfig(apps: [app], rules: rules, askUsers: askUsers), source: nil, now: Date(timeIntervalSince1970: 0))
        loaded.sealIntact = sealIntact
        loaded.sealedApps = sealIntact ? [] : [app]
        return loaded
    }

    /// Sends `event` through a tracked session over `screen`; returns what reached the device, how often the tree was read and the failure.
    private func send(
        _ event: InputEvent, loaded: GuardSources.Loaded, asks: Asks = Asks(approves: true), signedIn: String? = "tester", testDevice: Bool? = nil,
        testDeviceOff: String? = nil
    ) async -> (sent: [RecordingInputSession.Call], reads: Int, dispatched: DispatchState, failure: CLIError?) {
        let backend = FakeDeviceBackend(trees: [Self.screen])
        let tracker = DispatchTracker()
        let environment = AppGuard.Environment(confirm: { try asks.ask($0) }, signedIn: { _, _ in signedIn }, isTestDevice: { _ in testDevice }, testDeviceOff: { _ in testDeviceOff })
        var failure: CLIError?
        await GuardSources.$source.withValue({ loaded }) {
            await AppGuard.$environment.withValue(environment) {
                await DispatchTracker.$current.withValue(tracker) {
                    await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
                        do {
                            try await backend.performTracked(event, on: Self.device)
                        } catch {
                            failure = error as? CLIError ?? CLIError(errorDescription: "\(error)")
                        }
                    }
                }
            }
        }
        return (backend.session.calls, backend.treeReads, tracker.state, failure)
    }

    /// Runs `tap <selector> --dry-run --json` (or the real tap) over `screen` as one command, with `queue` taking its person steps; returns the JSON line, the agent's text and the failure.
    private func dryRun(
        _ selector: [String], loaded: GuardSources.Loaded, unattended: Bool = false, dryRun: Bool = true, queue: PersonStepQueue? = nil
    ) async throws -> (json: String, text: String, failure: CLIError?) {
        let backend = FakeDeviceBackend(trees: [Self.screen])
        let capture = ConsoleCapture()
        let environment = AppGuard.Environment(confirm: { _ in Issue.record("a dry run asked a person") }, signedIn: { _, _ in "tester" }, isTestDevice: { _ in nil })
        let tap = try Tap.parse(selector + (dryRun ? ["--dry-run"] : []) + ["--json", "--no-settle", "--device", "fake-device"])
        var failure: CLIError?
        await GuardSources.$source.withValue({ loaded }) {
            await AppGuard.$environment.withValue(environment) {
                await Unattended.$isOn.withValue(unattended) {
                    await DispatchTracker.$current.withValue(DispatchTracker()) {
                        await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
                            do {
                                try await PersonStepQueue.$current.withValue(queue ?? PersonStepQueue.current) {
                                    try await CommandScope().run {
                                        try await InputOutput.reporting(command: "tap", target: selector.joined(separator: "="), json: true, console: capture.console(out: .agent, err: .agent)) { details in
                                            try await TypeIntoTests.quiet {
                                                try await tap.execute(on: DeviceRouter.Route(backend: backend, device: Self.device), progress: nil, logger: OffsiderLogger(), details: details)
                                            }
                                        }
                                    }
                                }
                            } catch let reported as ReportedFailure {
                                failure = reported.underlying as? CLIError
                            } catch {
                                Issue.record("unexpected \(error)")
                            }
                        }
                    }
                }
            }
        }
        #expect(backend.session.calls.isEmpty)
        return (capture.out, capture.err, failure)
    }

    @Test("a dry run's JSON names the guard a tap would meet, and null when the target is free")
    func dryRunJSONNamesTheGuard() async throws {
        let free = try await dryRun(["--id", "details"], loaded: Self.rules())
        #expect(free.json.contains(#""ok":true"#) && free.json.contains(#""guard":null"#), "\(free.json)")
        #expect(free.text.hasPrefix("✓ Dry run"))

        let ask = try await dryRun(["--id", "order-confirm"], loaded: Self.rules())
        #expect(ask.failure == nil)
        #expect(ask.json.contains(#""guard":{"rule":"Place an order","action":"ask","app":"\#(Self.app)"}"#), "\(ask.json)")
        #expect(ask.text.hasPrefix("! Dry run") && ask.text.contains("a person approves the tap"), "\(ask.text)")
    }

    @Test("a dry run on a guarded control exits as the tap would before anyone is asked: never refuses, and so does ask unattended")
    func dryRunExitsAsTheTapWould() async throws {
        let never = try await dryRun(["--label", "Change password"], loaded: Self.rules())
        #expect(never.failure?.reason == .guardedControl)
        #expect(never.json.contains(#""ok":false"#) && never.json.contains(#""action":"never""#) && never.json.contains(#""dispatched":"no""#), "\(never.json)")

        let unattended = try await dryRun(["--id", "order-confirm"], loaded: Self.rules(), unattended: true)
        #expect(unattended.failure?.reason == .personRequired)
        #expect(unattended.json.contains(#""rule":"Place an order""#), "\(unattended.json)")
    }

    @Test("in a recording run, an unattended dry run's person_required adds no person step, while the real tap's refusal adds one")
    func dryRunQueuesNoPersonStep() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        let queue = PersonStepQueue(environment: fixture.environment(), command: "tap", arguments: ["--id", "order-confirm"])

        let dry = try await dryRun(["--id", "order-confirm"], loaded: Self.rules(), unattended: true, queue: queue)
        #expect(dry.failure?.reason == .personRequired && dry.failure?.ask != nil)
        #expect(fixture.manifest().isEmpty)
        #expect(try RunRegistry.status(all: false, in: fixture.environment()).runs.first?.personSteps == 0)

        let real = try await dryRun(["--id", "order-confirm"], loaded: Self.rules(), unattended: true, dryRun: false, queue: queue)
        #expect(real.failure?.reason == .personRequired)
        #expect(fixture.manifest().map(\.reason) == ["person_required"])
        #expect(try RunRegistry.status(all: false, in: fixture.environment()).runs.first?.personSteps == 1)
    }

    @Test("guard check marks a rule live only when its control and screen are up in an app on screen with rules in force")
    func checkLive() {
        let set = GuardSet(app: Self.app, state: .ready, rules: [Self.order, Self.password])
        let seen: [String: (screen: Bool, control: Bool)] = ["Place an order": (true, true), "Password": (true, false)]
        let json = GuardReport.check([set], file: nil, front: Self.app, seen: seen, appsOnScreen: [Self.app], json: true)
        #expect(json.contains(#""name":"Place an order","action":"ask","onScreen":true,"screenUp":true,"live":true"#), "\(json)")
        #expect(json.contains(#""name":"Password","action":"never","onScreen":false,"screenUp":true,"live":false"#), "\(json)")
        #expect(!GuardReport.live(Self.order, in: set, seen: (true, true), appsOnScreen: ["com.example.other"]))
        #expect(!GuardReport.live(Self.order, in: GuardSet(app: Self.app, state: .missing), seen: (true, true), appsOnScreen: nil))
        #expect(!GuardReport.check([set], file: nil, front: nil, seen: [:], json: true).contains("\"live\":true"))
    }

    @Test("with no rules anywhere, input is sent without one more read of the screen")
    func noRulesCostsNothing() async {
        let result = await send(.tapAt(x: 100, y: 620), loaded: GuardSources.Loaded())
        #expect(result.sent == [.perform(.tapAt(x: 100, y: 620))])
        #expect(result.reads == 0)
        #expect(result.failure == nil)
    }

    @Test("a tree the command read a moment ago is used again, so a guarded tap reads the screen once")
    func reusesAFreshTree() async throws {
        let backend = FakeDeviceBackend(trees: [Self.screen])
        let loaded = Self.rules()
        try await GuardSources.$source.withValue({ loaded }) {
            try await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
                try await DispatchTracker.$current.withValue(DispatchTracker()) {
                    _ = try await backend.accessibilityTree(for: Self.device)
                    try await backend.performTracked(.tapAt(x: 100, y: 320), on: Self.device)
                    #expect(backend.treeReads == 1)
                    // After an input the screen may have changed, so the next check reads again.
                    try await backend.performTracked(.tapAt(x: 100, y: 320), on: Self.device)
                    #expect(backend.treeReads == 2)
                }
            }
        }
    }

    /// A simulator whose mapping of input points never returns, as a hung orientation read leaves it.
    private final class HungMapping: FakeDeviceBackend {
        override func deviceCoordinates(for points: [(x: Double, y: Double)], tree: UITree?, on id: DeviceID) async throws -> [(x: Double, y: Double)] {
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
    }

    private final class Fires: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []
        func record(_ message: String) { lock.withLock { messages.append(message) } }
        var all: [String] { lock.withLock { messages } }
    }

    @Test("the guard's placing of a coordinate input on screen stops waiting on a read that never returns, with nothing sent")
    func hungMappingEndsAsHung() async throws {
        let fires = Fires()
        let backend = HungMapping(trees: [Self.screen])
        let loaded = Self.rules()
        let task = Task { @MainActor in
            try await DeviceWatchdog.$make.withValue({ DeviceWatchdog(grace: 0.05, readBound: 0) { fires.record($0) } }) {
                try await GuardSources.$source.withValue({ loaded }) {
                    try await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
                        try await DispatchTracker.$current.withValue(DispatchTracker()) {
                            try await backend.performTracked(.tapAt(x: 100, y: 320), on: Self.device)
                        }
                    }
                }
            }
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while fires.all.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fires.all.count == 1)
        #expect(fires.all.first?.contains(Self.device.rawValue) == true)
        #expect(backend.session.calls.isEmpty)
    }

    @Test("a coordinate tap on a never control sends nothing and says whose tap it is")
    func neverIsRefused() async {
        let result = await send(.tapAt(x: 100, y: 720), loaded: Self.rules())
        #expect(result.sent.isEmpty)
        #expect(result.dispatched == .no)
        #expect(result.failure?.reason == .guardedControl)
        #expect(result.failure?.userFacingDescription.contains("\"Password\"") == true)
        #expect(result.failure?.userFacingDescription.contains("Offsider sent nothing") == true)
    }

    @Test("a tap beside the guarded controls goes through, and so does a hardware button")
    func freeInputPasses() async {
        #expect(await send(.tapAt(x: 100, y: 320), loaded: Self.rules()).sent == [.perform(.tapAt(x: 100, y: 320))])
        let button = await send(.shortButtonPress(.home), loaded: Self.rules())
        #expect(button.sent == [.perform(.shortButtonPress(.home))])
        #expect(button.reads == 0)
    }

    @Test("an ask control waits for the person, naming the control, the rule and the login")
    func askIsApproved() async {
        let asks = Asks(approves: true)
        let result = await send(.tapAt(x: 100, y: 620), loaded: Self.rules(), asks: asks)
        #expect(result.sent == [.perform(.tapAt(x: 100, y: 620))])
        #expect(result.failure == nil)
        #expect(asks.reasons.count == 1)
        #expect(asks.reasons.first?.contains("Buy now") == true)
        #expect(asks.reasons.first?.contains("Place an order") == true)
        #expect(asks.reasons.first?.contains("tester") == true)
    }

    @Test("an ask nobody approves sends nothing and hands the agent the words to pass on")
    func askIsDeclined() async {
        let result = await send(.tapAt(x: 100, y: 620), loaded: Self.rules(), asks: Asks(approves: false))
        #expect(result.sent.isEmpty)
        #expect(result.dispatched == .no)
        #expect(result.failure?.reason == .personRequired)
        #expect(result.failure?.ask?.hasPrefix("Can you ") == true)
    }

    @Test("an ask is never offered for an account Offsider did not sign in, a login the rules leave out, or a personal phone")
    func askNeedsATestAccountOnATestDevice() async {
        for (signedIn, askUsers, testDevice) in [(nil, nil, nil), ("owner", ["tester"], nil), ("tester", nil, false)] as [(String?, [String]?, Bool?)] {
            let asks = Asks(approves: true)
            let result = await send(.tapAt(x: 100, y: 620), loaded: Self.rules(askUsers: askUsers), asks: asks, signedIn: signedIn, testDevice: testDevice)
            #expect(result.sent.isEmpty)
            #expect(asks.reasons.isEmpty)
            #expect(result.failure?.reason == .guardedControl)
            #expect(result.failure?.ask?.contains(PersonAsk.devicePlaceholder) == true)
        }
        let allowed = await send(.tapAt(x: 100, y: 620), loaded: Self.rules(askUsers: ["tester"]), testDevice: true)
        #expect(allowed.sent.count == 1)
    }

    @Test("a test device managed policy keeps from being driven whole names the key, not personal use")
    func managedTestDeviceNamesTheKey() async {
        let asks = Asks(approves: true)
        let result = await send(
            .tapAt(x: 100, y: 620), loaded: Self.rules(askUsers: ["tester"]), asks: asks, testDevice: false, testDeviceOff: ManagedRefusalText.testDevicesOff
        )
        #expect(result.sent.isEmpty)
        #expect(asks.reasons.isEmpty)
        #expect(result.failure?.reason == .guardedControl)
        let message = result.failure?.userFacingDescription ?? ""
        #expect(message.contains("your organisation does not allow test devices (allowTestDevices)"))
        #expect(message.contains("administrator of this Mac"))
        #expect(!message.contains("not a test device"))
    }

    @Test("a drag from a guarded control, and Return while one is on screen, are caught too")
    func otherInputs() async {
        let drag = await send(.swipe(100, yStart: 720, xEnd: 300, yEnd: 720, delta: 10, duration: 0.3), loaded: Self.rules())
        #expect(drag.failure?.reason == .guardedControl)
        let key = await send(.shortKeyPress(40), loaded: Self.rules())
        #expect(key.sent.isEmpty)
        #expect(key.failure?.reason == .guardedControl)
        let letter = await send(.shortKeyPress(4), loaded: Self.rules())
        #expect(letter.sent.count == 1)
    }

    @Test("a guarded app sharing the screen with another is still judged, and an app that is not on screen is left alone")
    func everyAppOnScreenIsJudged() {
        func node(_ package: String, _ id: String, y: Double) -> UINode {
            UINode(role: .button, id: id, label: id, frame: FakeUI.frame(20, y, 200, 44), native: .android(AndroidNativeAttributes(package: package)))
        }
        let split = UITree(platform: .android, device: "emulator-5554", roots: [node("com.example.other", "other", y: 100), node(Self.app, "order-confirm", y: 600)])
        #expect(AppGuard.appsOnScreen(split) == ["com.example.other", Self.app])
        #expect(AppGuard.appsOnScreen(Self.screen) == nil)
    }

    @Test("a label the mask file hides stays hidden in the guard's refusal")
    func refusalMasksLabels() async throws {
        let masks = OutputMasks { try! TreeValueMask(plan: MaskPlan(ids: [], labels: [], labelsContaining: ["password"], texts: [], emails: false)) }
        let result = await OutputMasks.$current.withValue(masks) { await send(.tapAt(x: 100, y: 720), loaded: Self.rules()) }
        #expect(result.failure?.reason == .guardedControl)
        #expect(result.failure?.userFacingDescription.contains("Change password") == false)
        #expect(result.failure?.userFacingDescription.contains("[redacted]") == true)
    }

    @Test("every input path that skips the tracked session checks the guard itself")
    func sessionlessPathsAreGuarded() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Offsider")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        var unguarded: [String] = []
        for file in files where !file.path.contains("/Platform/") && !file.path.contains("/Resources/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains(".sendDetachedTouch(") || text.contains(".setRangeValue("), !text.contains("AppGuard.check(") { unguarded.append(file.lastPathComponent) }
        }
        #expect(unguarded.isEmpty, "\(unguarded) send input outside TrackedInputSession without AppGuard.check")
    }

    @Test("approvals changed outside Offsider stop input to their app until a person approves again")
    func changedSealStopsInput() async {
        let result = await send(.tapAt(x: 100, y: 320), loaded: Self.rules(sealIntact: false))
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .guardedControl)
        #expect(result.failure?.hint == "offsider guard approve --app \(Self.app)")
    }

    @Test("unattended, an ask control refuses at once naming the control and the rule, and nobody is asked")
    func askUnattended() async {
        let asks = Asks(approves: true)
        let result = await Unattended.$isOn.withValue(true) { await send(.tapAt(x: 100, y: 620), loaded: Self.rules(), asks: asks) }
        #expect(result.sent.isEmpty)
        #expect(result.dispatched == .no)
        #expect(asks.reasons.isEmpty)
        #expect(result.failure?.reason == .personRequired)
        #expect(result.failure?.userFacingDescription.contains("Place an order") == true)
        #expect(result.failure?.userFacingDescription.contains("OFFSIDER_UNATTENDED is on, so nobody was asked") == true)
        #expect(result.failure?.ask?.hasPrefix("Can you tap ") == true)
        #expect(result.failure?.ask?.contains("Buy now") == true)
    }

    @Test("an approvals seal the Keychain would not read stops input as unreadable, never as rules changed outside Offsider")
    func unreadableSealStopsInput() async {
        var loaded = Self.rules(sealIntact: false)
        loaded.sealUnreadable = "the login Keychain is locked"
        let result = await send(.tapAt(x: 100, y: 320), loaded: loaded)
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .keychainLocked)
        #expect(result.failure?.userFacingDescription.contains("could not be read from the login Keychain (the login Keychain is locked)") == true)
        #expect(result.failure?.userFacingDescription.contains("changed outside Offsider") == false)
        #expect(result.failure?.hint == nil)
    }

    @Test("a guard file that cannot be read stops input, naming the file")
    func brokenFileStopsInput() async {
        var loaded = GuardSources.Loaded()
        loaded.problem = "/repo/offsider.guard.json: unknown key allow; use apps, ask, never or askUsers."
        let result = await send(.tapAt(x: 100, y: 320), loaded: loaded)
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .usage)
        #expect(result.failure?.userFacingDescription.contains("/repo/offsider.guard.json") == true)
    }
}

@Suite("Guard rules on disk")
struct GuardSourcesTests {
    private struct FakeSeal: GuardSealing {
        var record: GuardSealRecord?
        func stored() throws -> GuardSealRecord? { record }
        func store(_ record: GuardSealRecord) throws {}
    }

    private static func repository(_ text: String?) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-guard-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("app/src"), withIntermediateDirectories: true)
        if let text { try Data(text.utf8).write(to: folder.appendingPathComponent(GuardConfig.fileName)) }
        return folder.path
    }

    @Test("the file is found from a folder inside the repository")
    func findsFileFromSubfolder() throws {
        let root = try Self.repository(GuardConfigTests.example)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let loaded = GuardSources.load(from: root + "/app/src", store: nil, seal: FakeSeal())
        #expect(loaded.file?.path == root + "/" + GuardConfig.fileName)
        #expect(loaded.problem == nil)
        #expect(loaded.set(for: "com.mpalmes.offsider.playground").state == .unapproved)
        #expect(loaded.set(for: "com.example.other").state == .missing)
    }

    @Test("no file and no approvals is empty, and a broken file is a problem, never silence")
    func emptyAndBroken() throws {
        let bare = try Self.repository(nil)
        defer { try? FileManager.default.removeItem(atPath: bare) }
        #expect(GuardSources.load(from: bare, store: nil, seal: FakeSeal()).isEmpty)
        let broken = try Self.repository(#"{"apps": ["com.example.app"], "allow": []}"#)
        defer { try? FileManager.default.removeItem(atPath: broken) }
        let loaded = GuardSources.load(from: broken, store: nil, seal: FakeSeal())
        #expect(!loaded.isEmpty)
        #expect(loaded.problem?.contains("unknown key allow") == true)
    }

    @Test("a seal that no longer matches the approvals names every app it covered")
    func brokenSeal() {
        let approvals = GuardApprovals().approving(GuardConfig(apps: ["com.example.app"], rules: [AppGuardTests.order]), source: nil, now: Date(timeIntervalSince1970: 0))
        let snapshot = GuardApprovalsSnapshot(approvals: approvals, data: approvals.encoded())
        #expect(FakeSeal(record: GuardSealRecord(data: snapshot.data, apps: approvals.apps)).check(snapshot).intact)
        let stale = FakeSeal(record: GuardSealRecord(data: Data("older".utf8), apps: ["com.example.removed"])).check(snapshot)
        #expect(!stale.intact)
        #expect(stale.apps == ["com.example.app", "com.example.removed"])
        #expect(!FakeSeal(record: nil).check(snapshot).intact)
        #expect(FakeSeal(record: nil).check(.missing).intact)
    }
}
