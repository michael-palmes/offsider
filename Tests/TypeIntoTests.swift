import ArgumentParser
import Foundation
import OffsiderCore
@testable import OffsiderIOSDevice
import Testing
@testable import Offsider

@Suite("type --into-id and --require-focus-id")
@MainActor
struct TypeIntoTests {
    static let android = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let simulator = DeviceID(rawValue: UUID().uuidString, platform: .ios)

    static func form(focused: String?, keyboard: Bool = false, platform: DevicePlatform = .android) -> UITree {
        func field(_ id: String, y: Double) -> UINode {
            FakeUI.node(.textField, id: id, label: id, frame: FakeUI.frame(20, y, 360, 44), state: UIState(focused: focused == id ? true : nil), platform: platform)
        }
        var children = [field("first-field", y: 200), field("second-field", y: 300)]
        if keyboard { children.append(FakeUI.node(.keyboard, frame: FakeUI.frame(0, 574, 402, 300), platform: platform)) }
        return FakeUI.tree(platform: platform, children)
    }

    /// Runs `body` with its own tree cache in which the test devices saw no recent input, so the transition guard acts at once; `seen` is the last read, which spares a target already in place its still check.
    static func quiet<T>(seen: UITree? = nil, _ body: () async throws -> T) async throws -> T {
        let fixture = try TreeCacheFixture()
        for device in [android, simulator, iPhone] {
            let roots = seen?.roots
            try fixture.write(TreeCacheRecord(
                platform: device.platform, device: device.rawValue, command: "tap", writtenAt: fixture.now - 5, treeReadAt: roots == nil ? nil : fixture.now - 5,
                treeRole: roots == nil ? nil : .read, appFrame: roots.flatMap(UITree.applicationFrame(in:)), roots: roots
            ))
        }
        return try await fixture.run(body)
    }

    static func focus(_ arguments: [String], trees: [UITree], device: DeviceID = android, warnings: Box<[String]> = Box([])) async throws -> [InputEvent] {
        let backend = FakeDeviceBackend(platform: device.platform, trees: trees)
        var sent: [InputEvent] = []
        try await quiet(seen: backend.trees.first) {
            try await Type.parse(arguments + ["text", "--device", device.rawValue]).ensureFocus(
                backend: backend, device: device, logger: OffsiderLogger(), clock: ScriptedClock().poll, warn: { warnings.value.append($0) }
            ) { sent.append($0) }
        }
        return sent
    }

    final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    @Test("--into-id taps the field and returns once it has focus")
    func confirmedTapsOnce() async throws {
        let sent = try await Self.focus(["--into-id", "second-field"], trees: [Self.form(focused: "first-field"), Self.form(focused: "first-field"), Self.form(focused: "second-field")])
        #expect(sent == [.tapAt(x: 200, y: 322)])
    }

    @Test("on an iOS simulator a keyboard that appears after the tap, with the field still on screen, confirms focus with no warning")
    func simulatorKeyboard() async throws {
        let warnings = Box<[String]>([])
        let sent = try await Self.focus(
            ["--into-id", "second-field"], trees: [Self.form(focused: nil, platform: .ios), Self.form(focused: nil, keyboard: true, platform: .ios)],
            device: Self.simulator, warnings: warnings
        )
        #expect(sent.count == 1)
        #expect(warnings.value.isEmpty)
    }

    @Test("on an iOS simulator a keyboard already up before the tap cannot prove focus: it warns, then types into the tapped field")
    func simulatorKeyboardAlreadyUp() async throws {
        let warnings = Box<[String]>([])
        let sent = try await Self.focus(
            ["--into-id", "second-field"], trees: [Self.form(focused: nil, keyboard: true, platform: .ios)], device: Self.simulator, warnings: warnings
        )
        #expect(sent == [.tapAt(x: 200, y: 322)])
        #expect(warnings.value == ["the keyboard was already up, so the iOS simulator cannot confirm which field has focus; check with assert --has-value."])

        let backend = FakeDeviceBackend(platform: .ios, trees: [Self.form(focused: nil, keyboard: true, platform: .ios)])
        backend.valuesAfterKeys = ["second-field": "hi"]
        try await Self.quiet { try await Type.parse(["--into-id", "second-field", "hi", "--device", Self.simulator.rawValue])
            .execute(on: DeviceRouter.Route(backend: backend, device: Self.simulator), progress: nil, logger: OffsiderLogger()) }
        #expect(backend.session.calls.count == 2)
        #expect(backend.session.calls.first == .perform(.tapAt(x: 200, y: 322)))
    }

    @Test("on an iOS simulator a keyboard that never appears is exit 5 focus_not_confirmed, and nothing is typed")
    func simulatorNoKeyboard() async throws {
        let backend = FakeDeviceBackend(platform: .ios, trees: [Self.form(focused: nil, platform: .ios)])
        let error = await #expect(throws: CLIError.self) {
            try await Self.quiet { try await Type.parse(["--into-id", "second-field", "hi", "--device", Self.simulator.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.simulator), progress: nil, logger: OffsiderLogger()) }
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(error?.exitCode == .unverified)
        #expect(backend.session.calls == [.perform(.tapAt(x: 200, y: 322))])
    }

    @Test("a field that never takes focus is exit 5 focus_not_confirmed, and the command types nothing")
    func neverConfirmed() async throws {
        let backend = FakeDeviceBackend(platform: .android, trees: [Self.form(focused: "first-field")])
        let error = await #expect(throws: CLIError.self) {
            try await Self.quiet { try await Type.parse(["--into-id", "second-field", "--replace", "secret", "--device", Self.android.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: nil, logger: OffsiderLogger()) }
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(error?.exitCode == .unverified)
        #expect(backend.session.calls == [.perform(.tapAt(x: 200, y: 322))])
    }

    @Test("--require-focus-id with another field focused is exit 2 focus_mismatch naming that field, and sends nothing")
    func mismatch() async throws {
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--require-focus-id", "second-field"], trees: [Self.form(focused: "first-field")])
        }
        #expect(error?.reason == .focusMismatch)
        #expect(error?.exitCode == .selectorNotFound)
        #expect(error?.candidates.first?.id == "first-field")
        #expect(try await Self.focus(["--require-focus-id", "first-field"], trees: [Self.form(focused: "first-field")]).isEmpty)
    }

    @Test("--require-focus-id on an iOS simulator reads the field's own focus")
    func requireFocusOnSimulator() async throws {
        #expect(try await Self.focus(["--require-focus-id", "first-field"], trees: [Self.form(focused: "first-field", platform: .ios)], device: Self.simulator).isEmpty)
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--require-focus-id", "first-field"], trees: [Self.form(focused: nil, platform: .ios)], device: Self.simulator)
        }
        #expect(error?.reason == .focusMismatch)
    }

    @Test("on an iOS simulator the field's own focus confirms the tap with no keyboard, as with a hardware keyboard connected")
    func simulatorFieldFocusWithoutKeyboard() async throws {
        let warnings = Box<[String]>([])
        let sent = try await Self.focus(
            ["--into-id", "second-field"], trees: [Self.form(focused: nil, platform: .ios), Self.form(focused: "second-field", platform: .ios)],
            device: Self.simulator, warnings: warnings
        )
        #expect(sent == [.tapAt(x: 200, y: 322)])
        #expect(warnings.value.isEmpty)
    }

    @Test("on an iOS simulator with the keyboard already up, the field's own focus confirms the tap with no warning; another field's focus refuses")
    func simulatorKeyboardUpFieldFocus() async throws {
        let warnings = Box<[String]>([])
        let sent = try await Self.focus(
            ["--into-id", "second-field"],
            trees: [Self.form(focused: "first-field", keyboard: true, platform: .ios), Self.form(focused: "second-field", keyboard: true, platform: .ios)],
            device: Self.simulator, warnings: warnings
        )
        #expect(sent.count == 1)
        #expect(warnings.value.isEmpty)

        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-id", "second-field"], trees: [Self.form(focused: "first-field", keyboard: true, platform: .ios)], device: Self.simulator)
        }
        #expect(error?.reason == .focusNotConfirmed)
    }

    @Test("a simulator field that never takes focus names the hardware keyboard as a reason no keyboard showed")
    func simulatorNoFocusMessage() async throws {
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-id", "second-field"], trees: [Self.form(focused: nil, platform: .ios)], device: Self.simulator)
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(error?.userFacingDescription.contains("hardware keyboard") == true)
    }

    static let iPhone = DeviceID(rawValue: IOSDeviceFixtures.phone, platform: .ios)

    /// The device runner's snapshot, whose password field holds keyboard focus.
    static func runnerTree() throws -> UITree {
        let snapshot = try IOSAccessibilityMapping.tree(fromJSON: try IOSDeviceFixtures.data("runner-snapshot.json"))
        return UITree(platform: .ios, device: iPhone.rawValue, roots: snapshot.roots)
    }

    @Test("on a physical iPhone the runner's keyboard focus satisfies --require-focus-id and confirms --into-id")
    func physicalDeviceFocus() async throws {
        let tree = try Self.runnerTree()

        #expect(try await Self.focus(["--require-focus-id", "password"], trees: [tree], device: Self.iPhone).isEmpty)
        #expect(try await Self.focus(["--into-id", "password"], trees: [tree], device: Self.iPhone) == [.tapAt(x: 215, y: 382)])
    }

    /// A control over a hidden input: a button the tree lists, which never reports focus; the keyboard rises for the input beneath it.
    static func codeEntry(keyboard: Bool) -> UITree {
        var children = [FakeUI.node(.button, id: "code-entry", label: "Enter code", frame: FakeUI.frame(20, 200, 360, 56), platform: .ios)]
        if keyboard { children.append(FakeUI.node(.keyboard, frame: FakeUI.frame(0, 574, 402, 300), platform: .ios)) }
        return FakeUI.tree(platform: .ios, children)
    }

    static func focusCheck(_ arguments: [String], trees: [UITree], device: DeviceID) async throws -> Type.FocusCheck {
        let backend = FakeDeviceBackend(platform: device.platform, trees: trees)
        return try await quiet(seen: backend.trees.first) {
            try await Type.parse(arguments + ["text", "--device", device.rawValue]).ensureFocus(
                backend: backend, device: device, logger: OffsiderLogger(), clock: ScriptedClock().poll, warn: { _ in }
            ) { _ in }
        }
    }

    @Test("on a physical iPhone a keyboard that rises after the tap, with the control still listed, confirms focus on a field that may be a password field")
    func physicalDeviceKeyboard() async throws {
        let check = try await Self.focusCheck(["--into-id", "code-entry"], trees: [Self.codeEntry(keyboard: false), Self.codeEntry(keyboard: true)], device: Self.iPhone)
        #expect(check.secure == .unknown)

        let simulator = try await Self.focusCheck(["--into-id", "code-entry"], trees: [Self.codeEntry(keyboard: false), Self.codeEntry(keyboard: true)], device: Self.simulator)
        #expect(simulator.secure == nil)
    }

    @Test("on a physical iPhone a field's own focus is not in doubt, and a keyboard that was already up proves nothing")
    func physicalDeviceKeyboardAlreadyUp() async throws {
        let own = try await Self.focusCheck(
            ["--into-id", "second-field"], trees: [Self.form(focused: nil, platform: .ios), Self.form(focused: "second-field", keyboard: true, platform: .ios)], device: Self.iPhone
        )
        #expect(own.secure == nil)

        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-id", "code-entry"], trees: [Self.codeEntry(keyboard: true)], device: Self.iPhone)
        }
        #expect(error?.reason == .focusNotConfirmed)
    }

    @Test("a physical iPhone's field that never takes focus says no keyboard appeared, without the simulator's hardware keyboard")
    func physicalDeviceNoFocusMessage() async throws {
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-id", "code-entry"], trees: [Self.codeEntry(keyboard: false)], device: Self.iPhone)
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(error?.userFacingDescription.contains("no keyboard appeared") == true)
        #expect(error?.userFacingDescription.contains("simulator") == false)
    }

    static let playground = "com.mpalmes.offsider.playground"

    /// An iPhone on an Xcode 27 host: the tree and the focused element come from the scripted runner, taps and keys go to the scripted broker.
    static func brokerBackend(plainField: Bool) throws -> (IOSDeviceBackend, FakeRunnerTransport, FakeSessionLink) {
        var snapshot = try IOSDeviceFixtures.data("runner-snapshot.json")
        if plainField {
            snapshot = Data(String(decoding: snapshot, as: UTF8.self).replacingOccurrences(of: #""SecureTextField""#, with: #""TextField""#).utf8)
        }
        let transport = FakeRunnerTransport(snapshot: snapshot)
        let link = FakeSessionLink.broker(udid: IOSDeviceFixtures.phone)
        var host = IOSDeviceHost.fake(try FakeDevicectl.listing("devicectl-list-xcode26.json"))
        host.runnerConnector = FakeRunnerConnector(transport: transport)
        host.sessionConnector = FakeSessionConnector(link: link)
        let backend = IOSDeviceBackend(host: host) { _, _ in }
        backend.input.coreDeviceVersion = { CoreDeviceVersion("651.13.4") }
        return (backend, transport, link)
    }

    static func keyRequests(_ link: FakeSessionLink) -> Int {
        link.requests.filter { if case .keys = $0 { return true } else { return false } }.count
    }

    @Test("type on a physical iPhone sends the text as broker keys, then asks the runner once for the focused element, and never to type")
    func physicalDeviceReadBack() async throws {
        let (backend, transport, link) = try Self.brokerBackend(plainField: true)
        transport.focused = ["type": "TextField", "AXUniqueId": "password", "AXValue": "new", "focused": true, "frame": ["x": 16, "y": 360, "width": 398, "height": 44]]

        try await Self.quiet { try await Type.parse(["--require-focus-id", "password", "--replace", "new", "--app", Self.playground, "--device", Self.iPhone.rawValue])
            .execute(on: DeviceRouter.Route(backend: backend, device: Self.iPhone), progress: nil, logger: OffsiderLogger()) }

        #expect(Self.keyRequests(link) == 1)
        #expect(transport.calls.filter { $0.path == "/focused" }.count == 1)
        #expect(!transport.calls.contains { $0.path == "/type" })
    }

    @Test("a password field on a physical iPhone takes text as broker keys, and the runner is never asked for its focused element")
    func physicalDevicePasswordUnread() async throws {
        let (backend, transport, link) = try Self.brokerBackend(plainField: false)

        try await Self.quiet { try await Type.parse(["--require-focus-id", "password", "new", "--app", Self.playground, "--device", Self.iPhone.rawValue])
            .execute(on: DeviceRouter.Route(backend: backend, device: Self.iPhone), progress: nil, logger: OffsiderLogger()) }

        #expect(Self.keyRequests(link) == 1)
        #expect(!transport.calls.contains { $0.path == "/focused" || $0.path == "/type" })
    }

    @Test("--replace into a password field on a physical iPhone is still refused, with no key sent and nothing asked of the runner's typing", arguments: [
        ["--into-id", "password"], ["--require-focus-id", "password"],
    ])
    func physicalDevicePasswordReplaceRefused(focus: [String]) async throws {
        let (backend, transport, link) = try Self.brokerBackend(plainField: false)

        let error = await #expect(throws: (any Error).self) {
            try await Self.quiet { try await Type.parse(focus + ["--replace", "new", "--app", Self.playground, "--device", Self.iPhone.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.iPhone), progress: nil, logger: OffsiderLogger()) }
        }
        #expect((error as? IOSDeviceError)?.kind == .secureFieldRefused)
        #expect(Self.keyRequests(link) == 0)
        #expect(!transport.calls.contains { $0.path == "/type" || $0.path == "/focused" })
    }

    /// An iPhone on an Xcode 26 host, so the tree, the focus tap and the text all reach the scripted runner.
    /// With `plainField`, the snapshot's focused password field is an ordinary text field, which a batch type step may fill.
    static func runnerBackend(plainField: Bool = false) throws -> (IOSDeviceBackend, FakeRunnerTransport) {
        var snapshot = try IOSDeviceFixtures.data("runner-snapshot.json")
        if plainField {
            snapshot = Data(String(decoding: snapshot, as: UTF8.self).replacingOccurrences(of: #""SecureTextField""#, with: #""TextField""#).utf8)
        }
        let transport = FakeRunnerTransport(snapshot: snapshot)
        return (try RunnerClientTests.backend(transport).0, transport)
    }

    /// The runner calls after its connection ping, as `path app` lines.
    static func appCalls(_ transport: FakeRunnerTransport) -> [String] {
        transport.calls.filter { $0.path != "/ping" }.map { "\($0.path) \($0.body["app"].map { "\($0)" } ?? "-")" }
    }

    static func quietOutput() -> BatchOutput {
        BatchOutput(json: true, write: { _ in }, writeError: { _ in })
    }

    @Test("type --app on a physical iPhone reads that app's tree for the field and sends the tap and the text to it", arguments: [
        ["--into-id", "password"], ["--require-focus-id", "password"],
    ])
    func physicalDeviceApp(focus: [String]) async throws {
        // A plain field: --replace into a password field is refused before the runner is asked.
        let (backend, transport) = try Self.runnerBackend(plainField: true)

        try await Self.quiet { try await Type.parse(focus + ["--replace", "new", "--app", Self.playground, "--device", Self.iPhone.rawValue])
            .execute(on: DeviceRouter.Route(backend: backend, device: Self.iPhone), progress: nil, logger: OffsiderLogger()) }

        let calls = Self.appCalls(transport)
        #expect(calls.first == "/snapshot \(Self.playground)" && calls.last == "/type \(Self.playground)", "\(calls)")
        #expect(calls.allSatisfy { $0.hasSuffix(" \(Self.playground)") }, "\(calls)")
        #expect(calls.contains("/tap-point \(Self.playground)") == (focus[0] == "--into-id"))
    }

    @Test("a batch type step's --app reaches its focus read, its tap and its text, through a session opened before the step")
    func batchStepApp() async throws {
        let (backend, transport) = try Self.runnerBackend(plainField: true)
        let context = BatchContext(backend: backend, device: Self.iPhone, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
        let session = try await backend.openInputSession(for: Self.iPhone)

        try await Self.quiet { try await Batch.runSteps(
            ["type --into-id password --replace new --app \(Self.playground)"],
            context: context, session: session, continueOnError: false, output: Self.quietOutput(), logger: OffsiderLogger()
        ) }

        let calls = Self.appCalls(transport)
        #expect(calls.contains("/tap-point \(Self.playground)") && calls.last == "/type \(Self.playground)", "\(calls)")
        #expect(calls.allSatisfy { $0.hasSuffix(" \(Self.playground)") }, "\(calls)")
    }

    @Test("a batch step's --app reads that app afresh instead of the front app's cached tree, and later steps keep it")
    func batchStepAppDropsCache() async throws {
        let (backend, transport) = try Self.runnerBackend()
        let context = BatchContext(backend: backend, device: Self.iPhone, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200)
        let session = try await backend.openInputSession(for: Self.iPhone)

        try await Self.quiet { try await Batch.runSteps(
            ["describe-ui", "describe-ui --app \(Self.playground)", "assert --id password"],
            context: context, session: session, continueOnError: false, output: Self.quietOutput(), logger: OffsiderLogger()
        ) }

        #expect(Self.appCalls(transport) == ["/snapshot -", "/snapshot \(Self.playground)"])
    }

    @Test("text the simulator keyboard cannot type fails before the focus tap, so nothing is sent")
    func unsupportedTextSendsNoTap() async throws {
        let backend = FakeDeviceBackend(platform: .ios, trees: [Self.form(focused: nil, keyboard: false, platform: .ios)])

        await #expect(throws: (any Error).self) {
            try await Self.quiet { try await Type.parse(["--into-id", "second-field", "price €5", "--device", Self.simulator.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.simulator), progress: nil, logger: OffsiderLogger()) }
        }

        #expect(backend.session.calls.isEmpty)
    }

    /// Runs `type` with `--verify-id done --json` as the CLI does and returns the refusal and the JSON report.
    static func verifyIDRefusal(trees: [UITree], tracker: DispatchTracker) async throws -> (message: String?, report: [String: Any], backend: FakeDeviceBackend) {
        let backend = FakeDeviceBackend(platform: .android, trees: trees)
        let command = try Type.parse(["--into-id", "second-field", "hi", "--verify-id", "done", "--json", "--device", Self.android.rawValue])
        var written = Data()
        let thrown = await #expect(throws: ReportedFailure.self) {
            try await DispatchTracker.$current.withValue(tracker) {
                try await VerifyOutput.reportingFailures(command: "type", target: "text", options: command.verification, scope: CommandScope(), write: { written.append($0) }) { progress in
                    try await Self.quiet(seen: backend.trees.first) { try await command.execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: progress, logger: OffsiderLogger()) }
                }
            }
        }
        let report = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        return ((thrown?.underlying as? CLIError)?.userFacingDescription, report, backend)
    }

    static func done() -> UINode {
        FakeUI.node(.text, id: "done", label: "Done", frame: FakeUI.frame(20, 500, 360, 44), platform: .android)
    }

    @Test("--verify-id already on screen with --into-id is refused before the focus tap, and the JSON says nothing was dispatched")
    func verifyIDPresentBeforeFocus() async throws {
        var form = Self.form(focused: nil)
        form.roots[0].children.append(Self.done())

        let (message, report, backend) = try await Self.verifyIDRefusal(trees: [form], tracker: DispatchTracker())

        #expect(message?.hasSuffix("cannot show the input worked. Nothing was sent.") == true)
        #expect(report["dispatched"] as? String == "no")
        #expect(backend.session.calls.isEmpty)
    }

    @Test("--verify-id the focus tap brought on screen is refused with only that tap sent, and the JSON agrees")
    func verifyIDPresentAfterFocus() async throws {
        var focused = Self.form(focused: "second-field")
        focused.roots[0].children.append(Self.done())

        let (message, report, backend) = try await Self.verifyIDRefusal(trees: [Self.form(focused: nil), focused], tracker: DispatchTracker())

        #expect(message?.hasSuffix("Only earlier input, such as the tap that focused the field, was sent.") == true)
        #expect(report["dispatched"] as? String == "yes")
        #expect(backend.session.calls == [.perform(.tapAt(x: 200, y: 322))])
    }

    /// An Android form under Gboard as the helper reads it: the keyboard's root view spans the screen, its window's bounds start at `keysTop`.
    static func gboardForm(keysTop: Double, focused: String = "first-field", keys: UIFrame = FakeUI.frame(1.9, 639.2, 40.8, 58.7)) -> UITree {
        let (width, height) = (411.4, 923.4)
        func field(_ id: String, y: Double) -> UINode {
            FakeUI.node(.textField, id: id, label: id, frame: FakeUI.frame(16, y, 379.4, 44.2), state: UIState(focused: focused == id ? true : nil), platform: .android)
        }
        let app = FakeUI.node(.application, label: "Playground", frame: FakeUI.frame(0, 0, width, height), platform: .android, children: [
            field("first-field", y: 194.3), field("second-field", y: 254.1),
        ])
        let key = FakeUI.node(.button, label: "q", frame: keys, platform: .android)
        let keyboard = FakeUI.node(.keyboard, label: "Gboard", frame: FakeUI.frame(0, 54.1, width, height - 54.1), platform: .android, children: [key])
        var tree = UITree(platform: .android, device: android.rawValue, roots: [app, keyboard])
        tree.windows = [
            UIWindowInfo(id: 1, kind: "application", layer: 0, title: "Playground", active: true, focused: true, package: "com.example", bounds: FakeUI.frame(0, 0, width, height)),
            UIWindowInfo(id: 2, kind: "inputMethod", layer: 1, title: "Gboard", active: false, focused: false, package: nil, bounds: FakeUI.frame(0, keysTop, width, height - keysTop)),
        ]
        return tree
    }

    static let coveredMessage = "The keyboard covers --id 'second-field' at (205.7, 276.2), so the tap would press a key. Hide the keyboard with `offsider button back` (or scroll the target above it), then retry. Nothing was sent."

    @Test("on Android a field under the keyboard's keys, inside its window's bounds, is refused once a second look still finds them, before the focus tap")
    func androidFieldUnderKeyboard() async throws {
        let backend = FakeDeviceBackend(platform: .android, trees: [Self.gboardForm(keysTop: 55.8, keys: FakeUI.frame(0, 240, 411.4, 300))])

        let error = await #expect(throws: CLIError.self) {
            try await Self.quiet { try await Type.parse(["--into-id", "second-field", "--replace", "second", "--device", Self.android.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: nil, logger: OffsiderLogger()) }
        }

        #expect(error?.reason == .targetUnderKeyboard)
        #expect(error?.userFacingDescription == Self.coveredMessage)
        #expect(error?.hint == "offsider button back --device \(Self.android.rawValue)")
        #expect(backend.session.calls.isEmpty)
        #expect(backend.treeReads > 1)
    }

    @Test("on Android a keyboard window that spans the screen with no keys listed yet does not cover a field")
    func androidScreenWideWindowWithoutKeys() async throws {
        func form(_ focused: String) -> UITree {
            var tree = Self.gboardForm(keysTop: 54.1, focused: focused)
            tree.roots[1].children = []
            return tree
        }
        let sent = try await Self.focus(["--into-id", "second-field"], trees: [form("first-field"), form("second-field")])

        #expect(sent == [.tapAt(x: 205.7, y: 276.2)])
    }

    @Test("on Android the keyboard's root view spanning the screen does not cover a field above its window's bounds")
    func androidFieldAboveKeys() async throws {
        let sent = try await Self.focus(["--into-id", "second-field"], trees: [
            Self.gboardForm(keysTop: 587), Self.gboardForm(keysTop: 587, focused: "second-field"),
        ])

        #expect(sent == [.tapAt(x: 205.7, y: 276.2)])
    }

    @Test("on Android a floating keyboard whose window spans the screen covers only its strip of keys, so a field above it is tapped")
    func androidFloatingKeyboard() async throws {
        let toolbar = FakeUI.frame(30.6, 797.5, 790, 48)
        let sent = try await Self.focus(["--into-id", "second-field"], trees: [
            Self.gboardForm(keysTop: 55.8, keys: toolbar), Self.gboardForm(keysTop: 55.8, focused: "second-field", keys: toolbar),
        ])

        #expect(sent == [.tapAt(x: 205.7, y: 276.2)])
    }

    @Test("on Android a key of the keyboard is never covered by its own keyboard")
    func androidKeyIsNotCovered() async throws {
        let tree = Self.gboardForm(keysTop: 587)
        let backend = FakeDeviceBackend(platform: .android, trees: [tree])

        try await Tap.parse(["--label", "q", "--no-settle", "--device", Self.android.rawValue])
            .execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: nil, logger: OffsiderLogger())

        #expect(backend.session.calls.count == 1)
    }

    @Test("on an iOS simulator a field under the keyboard is refused without a hit-test read, and the text is never typed")
    func simulatorFieldUnderKeyboard() async throws {
        let field = FakeUI.node(.textField, id: "low-field", label: "low-field", frame: FakeUI.frame(20, 700, 360, 44))
        let keyboard = FakeUI.node(.keyboard, frame: FakeUI.frame(0, 590, 402, 226), children: [
            FakeUI.node(.button, label: "v", frame: FakeUI.frame(182.3, 705, 39.3, 54)),
        ])
        let backend = FakeDeviceBackend(platform: .ios, trees: [FakeUI.tree([field, keyboard])])

        let error = await #expect(throws: CLIError.self) {
            try await Self.quiet { try await Type.parse(["--into-id", "low-field", "hi", "--device", Self.simulator.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.simulator), progress: nil, logger: OffsiderLogger()) }
        }

        #expect(error?.reason == .targetUnderKeyboard)
        #expect(error?.userFacingDescription.hasPrefix("The keyboard covers --id 'low-field' at (200, 722)") == true)
        #expect(backend.session.calls.isEmpty)
        #expect(backend.treeReads > 1)
    }

    @Test("on an iOS simulator whose hit-test answers with the field beneath the keyboard, type --into-id and tap --allow-covered still refuse")
    func simulatorHitTestBeneathKeyboard() async throws {
        let field = FakeUI.node(.textField, id: "low-field", label: "low-field", frame: FakeUI.frame(20, 700, 360, 44))
        let keyboard = FakeUI.node(.keyboard, frame: FakeUI.frame(0, 590, 402, 226), children: [
            FakeUI.node(.button, label: "v", frame: FakeUI.frame(182.3, 705, 39.3, 54)),
        ])
        // Listed last, the field is what the fake's hit-test answers with.
        let tree = FakeUI.tree([keyboard, field])
        let typing = HitTestingFakeBackend(trees: [tree])
        let tapping = HitTestingFakeBackend(trees: [tree])

        let typeError = await #expect(throws: CLIError.self) {
            try await Self.quiet { try await Type.parse(["--into-id", "low-field", "hi", "--device", Self.simulator.rawValue])
                .execute(on: DeviceRouter.Route(backend: typing, device: Self.simulator), progress: nil, logger: OffsiderLogger()) }
        }
        let tapError = await #expect(throws: CLIError.self) {
            try await Tap.parse(["--id", "low-field", "--allow-covered", "--no-settle", "--device", Self.simulator.rawValue])
                .execute(on: DeviceRouter.Route(backend: tapping, device: Self.simulator), progress: nil, logger: OffsiderLogger())
        }

        #expect(typeError?.reason == .targetUnderKeyboard)
        #expect(tapError?.reason == .targetUnderKeyboard)
        #expect(typing.session.calls.isEmpty && tapping.session.calls.isEmpty)
    }

    @Test("tap refuses the field under the Android keyboard with type's message, without --fail-if-covered")
    func tapSharesTheRefusal() async throws {
        let backend = FakeDeviceBackend(platform: .android, trees: [Self.gboardForm(keysTop: 55.8, keys: FakeUI.frame(0, 240, 411.4, 300))])

        let error = await #expect(throws: CLIError.self) {
            try await Tap.parse(["--id", "second-field", "--no-settle", "--device", Self.android.rawValue])
                .execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: nil, logger: OffsiderLogger())
        }

        #expect(error?.reason == .targetUnderKeyboard)
        #expect(error?.exitCode == .failure)
        #expect(error?.userFacingDescription == Self.coveredMessage)
        #expect(backend.session.calls.isEmpty)
    }

    /// Two label-only fields stacked with a 1 pt overlap, as a form with a negative margin lays them out.
    static func stacked(focused: String?, keyboard: Bool = false, platform: DevicePlatform = .ios) -> UITree {
        func field(_ label: String, y: Double) -> UINode {
            FakeUI.node(.textField, label: label, frame: FakeUI.frame(20, y, 360, 44), state: UIState(focused: focused == label ? true : nil), platform: platform)
        }
        return FakeUI.tree(platform: platform, [field("Email", y: 200), field("Password", y: 243)] + (keyboard ? [FakeUI.node(.keyboard, frame: FakeUI.frame(0, 574, 402, 300), platform: platform)] : []))
    }

    @Test("a neighbour holding focus, sharing a sliver of an id-less field's frame, does not confirm the tap", arguments: [DevicePlatform.ios, .android])
    func neighbourKeepsFocus(platform: DevicePlatform) async throws {
        let device = platform == .ios ? Self.simulator : Self.android
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-label", "Password"], trees: [Self.stacked(focused: "Email", platform: platform)], device: device)
        }
        #expect(error?.reason == .focusNotConfirmed)
    }

    @Test("an id-less field that takes focus on a later poll confirms the tap")
    func neighbourLosesFocusLate() async throws {
        let sent = try await Self.focus(
            ["--into-label", "Password"], trees: [Self.stacked(focused: "Email"), Self.stacked(focused: "Email"), Self.stacked(focused: "Password")], device: Self.simulator
        )
        #expect(sent.count == 1)
    }

    @Test("an id-less wrapper matched by label is confirmed by the text field inside it or a focused web view filling it")
    func wrapperConfirmed() {
        let query = AccessibilityQuery.label("Email")
        let wrapper = FakeUI.node(.group, label: "Email", frame: FakeUI.frame(20, 200, 360, 60))
        let inner = FakeUI.node(.textField, frame: FakeUI.frame(30, 210, 340, 40), state: UIState(focused: true))
        #expect(Type.hasFocus(wrapper, query: query, in: FakeUI.tree([inner]), keyboardOnly: false))
        let web = FakeUI.node(.group, frame: FakeUI.frame(0, 100, 402, 700), state: UIState(focused: true))
        #expect(Type.hasFocus(wrapper, query: query, in: FakeUI.tree([web]), keyboardOnly: false))
    }

    @Test("a focused web view around a field proves nothing for a secret, as another of its fields may hold the keys")
    func webViewProvesNoSecret() {
        let query = AccessibilityQuery.label("Password")
        let field = FakeUI.node(.textField, label: "Password", frame: FakeUI.frame(20, 300, 360, 44))
        let web = FakeUI.node(.group, frame: FakeUI.frame(0, 100, 402, 700), state: UIState(focused: true))
        let tree = FakeUI.tree([web])
        #expect(Type.hasFocus(field, query: query, in: tree, keyboardOnly: false))
        InputSecrecy.$isSecret.withValue(true) {
            #expect(!Type.hasFocus(field, query: query, in: tree, keyboardOnly: false))
        }
    }

    @Test("a keyboard already up and no element named focused warns for plain text, but refuses a secret and types nothing")
    func unprovenFocusRefusesSecret() async throws {
        let backend = FakeDeviceBackend(platform: .ios, trees: [Self.form(focused: nil, keyboard: true, platform: .ios)])
        let error = await #expect(throws: CLIError.self) {
            try await Self.quiet {
                try await InputSecrecy.$isSecret.withValue(true) {
                    try await Type.parse(["--into-id", "second-field", "--replace", "secret", "--device", Self.simulator.rawValue])
                        .execute(on: DeviceRouter.Route(backend: backend, device: Self.simulator), progress: nil, logger: OffsiderLogger())
                }
            }
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(backend.session.calls == [.perform(.tapAt(x: 200, y: 322))])
    }

    @Test("a keyboard element left below the screen neither proves a tap's focus nor counts as already up, plain or secret")
    func offScreenKeyboard() async throws {
        var tree = Self.form(focused: nil, platform: .ios)
        tree.roots[0].children.append(FakeUI.node(.keyboard, frame: FakeUI.frame(0, 918, 402, 226)))
        let error = await #expect(throws: CLIError.self) {
            _ = try await Self.focus(["--into-id", "second-field"], trees: [tree], device: Self.simulator)
        }
        #expect(error?.reason == .focusNotConfirmed)
        #expect(error?.userFacingDescription.contains("hardware keyboard") == true)
    }

    @Test("with no frame to compare, only a focused node matching the query confirms the tap")
    func framelessMatch() {
        let query = AccessibilityQuery.label("Password")
        func node(_ label: String, focused: Bool) -> UINode {
            var node = FakeUI.node(.textField, label: label, state: UIState(focused: focused ? true : nil))
            node.frame = nil
            return node
        }
        let field = node("Password", focused: false)
        let email = node("Email", focused: true)
        let password = node("Password", focused: true)
        #expect(!Type.hasFocus(field, query: query, in: FakeUI.tree([email]), keyboardOnly: false))
        #expect(Type.hasFocus(field, query: query, in: FakeUI.tree([password]), keyboardOnly: false))
    }

    /// Twin ids as a wrapper and the text field inside it report them.
    static func twins(focused: Bool = false, platform: DevicePlatform = .ios) -> UITree {
        let inner = FakeUI.node(.textField, id: "card", frame: FakeUI.frame(40, 410, 300, 30), state: UIState(focused: focused ? true : nil), platform: platform)
        let wrapper = FakeUI.node(.textField, id: "card", frame: FakeUI.frame(20, 400, 360, 60), platform: platform, children: [inner])
        return FakeUI.tree(platform: platform, [wrapper])
    }

    @Test("--into-id with nested twin ids is ambiguous alone; --nth chooses by tree order and focus on the twin confirms it")
    func twinIDs() async throws {
        await #expect(throws: (any Error).self) {
            _ = try await Self.focus(["--into-id", "card"], trees: [Self.twins(), Self.twins(focused: true)], device: Self.simulator)
        }

        #expect(try await Self.focus(["--into-id", "card", "--nth", "1"], trees: [Self.twins(), Self.twins(focused: true)], device: Self.simulator) == [.tapAt(x: 200, y: 430)])
        #expect(try await Self.focus(["--into-id", "card", "--nth", "2"], trees: [Self.twins(), Self.twins(focused: true)], device: Self.simulator) == [.tapAt(x: 190, y: 425)])
    }

    @Test("--into-id --topmost takes the first twin a hit-test reaches, as tap --topmost does")
    func twinIDsTopmost() async throws {
        let backend = HitTestingFakeBackend(platform: .ios, trees: [Self.twins(), Self.twins(focused: true)])
        let inner = Self.twins().roots[0].children[0].children[0]
        backend.hits = { _ in inner }
        var sent: [InputEvent] = []
        try await Self.quiet {
            try await Type.parse(["--into-id", "card", "--topmost", "text", "--device", Self.simulator.rawValue]).ensureFocus(
                backend: backend, device: Self.simulator, logger: OffsiderLogger(), clock: ScriptedClock().poll, warn: { _ in }
            ) { sent.append($0) }
        }
        #expect(sent == [.tapAt(x: 200, y: 430)])
        #expect(backend.hitTests > 0)
    }

    @Test("--nth and --topmost need an --into-* selector, exclude each other, and --nth starts at 1")
    func pickValidation() {
        for arguments in [["x", "--nth", "1"], ["x", "--topmost"], ["x", "--require-focus-id", "a", "--nth", "1"], ["x", "--into-id", "a", "--nth", "1", "--topmost"], ["x", "--into-id", "a", "--nth", "0"]] {
            #expect(throws: (any Error).self) { try Type.parse(arguments + ["--device", "emulator-5554"]) }
        }
        #expect(throws: Never.self) { try Type.parse(["x", "--into-label", "a", "--nth", "2", "--device", "emulator-5554"]) }
    }

    /// Takes text as Android and a physical iPhone do, and counts the tree reads before the first text.
    final class TextSessionBackend: FakeDeviceBackend {
        let text = RecordingTextInputSession()
        override func openInputSession(for id: DeviceID) async throws -> any InputSession {
            CountingSession(inner: text) { [unowned self] in
                if self.readsBeforeInput == nil { self.readsBeforeInput = self.treeReads }
            }
        }
        private(set) var readsBeforeInput: Int?
    }

    final class CountingSession: TextInputSession {
        let inner: RecordingTextInputSession
        let onText: () -> Void
        var device: DeviceID { inner.device }
        init(inner: RecordingTextInputSession, onText: @escaping () -> Void) {
            self.inner = inner
            self.onText = onText
        }
        func perform(_ event: InputEvent) async throws { try await inner.perform(event) }
        func typeText(_ text: String) async throws {
            onText()
            try await inner.typeText(text)
        }
        func replaceText(_ text: String) async throws {
            onText()
            try await inner.replaceText(text)
        }
        func close() async {}
    }

    /// Runs `type` under `--verify` as the CLI does; true when it reported a failure.
    static func verifying(_ arguments: [String], backend: FakeDeviceBackend, device: DeviceID) async throws -> Bool {
        let command = try Type.parse(arguments + ["--json", "--device", device.rawValue])
        do {
            try await VerifyOutput.reportingFailures(command: "type", target: "text", options: command.verification, scope: CommandScope(), write: { _ in }) { progress in
                try await Self.quiet(seen: backend.trees.first) { try await command.execute(on: DeviceRouter.Route(backend: backend, device: device), progress: progress, logger: OffsiderLogger()) }
            }
            return false
        } catch is ExitCode {
            return true
        }
    }

    static let quietChange = ["--verify-ignore-text", "--verify-timeout", "0.5"]

    @Test("type --verify-ignore-text on a simulator with nothing else changing sends the text once, as a second go would double it")
    func verifyDoesNotRetypeOnSimulator() async throws {
        let backend = FakeDeviceBackend(platform: .ios, trees: [Self.form(focused: "first-field", platform: .ios)])
        #expect(try await Self.verifying(["hello"] + Self.quietChange, backend: backend, device: Self.simulator))
        #expect(backend.session.calls.count == 1)
    }

    @Test("type --verify-ignore-text through an input session sends the text once too")
    func verifyDoesNotRetypeThroughSession() async throws {
        let backend = TextSessionBackend(platform: .android, trees: [Self.form(focused: "first-field")])
        #expect(try await Self.verifying(["hello"] + Self.quietChange, backend: backend, device: Self.android))
        #expect(backend.text.calls == [.typeText("hello")])
    }

    @Test("--stdin text under --verify is not resent when nothing changes")
    func verifyDoesNotResendStdin() throws {
        let options = try Type.parse(["--stdin", "--verify", "--device", "emulator-5554"]).verification
        #expect(options.resolvedRetries(replacing: false) == 0)
    }

    @Test("--replace keeps its retry, since it ends the same however often it runs; --retries asks for one outright")
    func replaceAndExplicitRetries() async throws {
        let replacing = TextSessionBackend(platform: .android, trees: [Self.form(focused: "first-field")])
        #expect(try await Self.verifying(["hello", "--replace"] + Self.quietChange, backend: replacing, device: Self.android))
        #expect(replacing.text.calls == [.replaceText("hello"), .replaceText("hello")])
        let asked = TextSessionBackend(platform: .android, trees: [Self.form(focused: "first-field")])
        #expect(try await Self.verifying(["hello", "--retries", "1"] + Self.quietChange, backend: asked, device: Self.android))
        #expect(asked.text.calls.count == 2)
    }

    @Test("plain type --verify and --require-focus-id --verify read twice before the text: the focus read, then the baseline", arguments: [["hello"], ["hello", "--require-focus-id", "first-field"]])
    func verifyReusesFocusRead(arguments: [String]) async throws {
        let focused = Self.form(focused: "first-field")
        var changed = focused
        changed.roots[0].children[0].value = "hello"
        let backend = TextSessionBackend(platform: .android, trees: [focused, focused, changed])
        #expect(!(try await Self.verifying(arguments + ["--verify"], backend: backend, device: Self.android)))
        #expect(backend.readsBeforeInput == 2)
    }

    @Test("plain type --verify on a simulator reads twice before its keys too")
    func verifyReusesFocusReadOnSimulator() async throws {
        let focused = Self.form(focused: "first-field", platform: .ios)
        var changed = focused
        changed.roots[0].children[0].value = "hello"
        let backend = FakeDeviceBackend(platform: .ios, trees: [focused, focused, changed])
        var readsBeforeKeys: Int?
        backend.session.onPerform = { _ in readsBeforeKeys = readsBeforeKeys ?? backend.treeReads }
        #expect(!(try await Self.verifying(["hello", "--verify"], backend: backend, device: Self.simulator)))
        #expect(readsBeforeKeys == 2)
    }

    @Test("--into-id --verify reads afresh after its focus tap, as the keyboard may still be moving")
    func verifyReadsAfterFocusTap() async throws {
        let focused = Self.form(focused: "second-field")
        var changed = focused
        changed.roots[0].children[1].value = "hello"
        let backend = TextSessionBackend(platform: .android, trees: [Self.form(focused: nil), focused, focused, focused, changed])
        #expect(!(try await Self.verifying(["hello", "--into-id", "second-field", "--verify"], backend: backend, device: Self.android)))
        #expect((backend.readsBeforeInput ?? 0) >= 4)
    }

    @Test("the focus options exclude each other")
    func exclusive() {
        #expect(throws: (any Error).self) { try Type.parse(["--into-id", "a", "--require-focus-id", "a", "x", "--device", "emulator-5554"]) }
        #expect(throws: (any Error).self) { try Type.parse(["--into-id", "a", "--into-label", "b", "x", "--device", "emulator-5554"]) }
    }

    @Test("a batch type step focuses the field before its text, and reads it back after")
    func batchStep() async throws {
        let context = BatchContext(
            backend: FakeDeviceBackend(platform: .android, trees: [Self.form(focused: "second-field")]), device: Self.android,
            axCachePolicy: .perBatch, typeSubmissionMode: .composite, typeChunkSize: 2
        )
        let primitives = try await Type.parse(["--into-id", "second-field", "hi", "--device", "x"]).toBatchPrimitives(context: context, logger: OffsiderLogger())
        guard primitives.count == 3, case .run = primitives[0], case .text("hi", replace: false) = primitives[1], case .run = primitives[2] else {
            Issue.record("expected focus, text, then the read-back, got \(primitives)")
            return
        }
    }
}

@Suite("type --verify reads the text back")
@MainActor
struct TypeReadBackTests {
    /// The `--into-id second-field` flow's reads: before the focus tap, focused three times, then the field holding `value`.
    private static func trees(value: String, role: UIRole = .textField) -> [UITree] {
        func form(focused: Bool, value: String?) -> UITree {
            var tree = TypeIntoTests.form(focused: focused ? "second-field" : nil)
            tree.roots[0].children[1].role = role
            tree.roots[0].children[1].value = value
            return tree
        }
        return [form(focused: false, value: nil), form(focused: true, value: nil), form(focused: true, value: nil), form(focused: true, value: nil), form(focused: true, value: value)]
    }

    private static func type(_ text: String, landing value: String, role: UIRole = .textField) async throws -> (report: [String: Any], failed: Bool, sent: Int, capture: ConsoleCapture) {
        let backend = TypeIntoTests.TextSessionBackend(platform: .android, trees: Self.trees(value: value, role: role))
        let capture = ConsoleCapture()
        let command = try Type.parse([text, "--into-id", "second-field", "--verify", "--verify-timeout", "0.5", "--json", "--device", TypeIntoTests.android.rawValue])
        var failed = false
        try await DispatchTracker.$current.withValue(DispatchTracker()) {
            try await Console.$current.withValue(capture.console(out: .agent, err: .agent)) {
                do {
                    try await VerifyOutput.reportingFailures(command: "type", target: "text", options: command.verification, scope: CommandScope()) { progress in
                        try await TypeIntoTests.quiet(seen: backend.trees.first) { try await command.execute(on: DeviceRouter.Route(backend: backend, device: TypeIntoTests.android), progress: progress, logger: OffsiderLogger()) }
                    }
                } catch is ExitCode {
                    failed = true
                }
            }
        }
        let report = try #require(try JSONSerialization.jsonObject(with: Data(capture.out.utf8)) as? [String: Any])
        return (report, failed, backend.text.calls.filter { $0 == .typeText(text) }.count, capture)
    }

    @Test("a field holding dropped keys exits 5 with text_differs, sent once")
    func droppedKeysDiffer() async throws {
        let result = try await Self.type("display", landing: "splay")

        #expect(result.failed)
        #expect(result.report["exitCode"] as? Int == 5)
        #expect(result.report["note"] as? String == "text_differs")
        #expect(result.report["textCheck"] as? String == "differs")
        #expect(result.report["dispatched"] as? String == "yes")
        #expect(result.sent == 1)
    }

    @Test("a formatter's separators still match, so the phone number verifies")
    func formattedTextMatches() async throws {
        let result = try await Self.type("0412345678", landing: "0412 345 678")

        #expect(!result.failed)
        #expect(result.report["verified"] as? Bool == true)
        #expect(result.report["textCheck"] as? String == "match")
    }

    @Test("a password field is never judged, and nothing printed holds the text or its length")
    func secureFieldUnknown() async throws {
        let result = try await Self.type("hunter22", landing: SecureText.masked("hunter22") ?? "", role: .secureTextField)

        #expect(!result.failed)
        #expect(result.report["textCheck"] as? String == "unknown")
        let printed = result.capture.out + result.capture.err
        #expect(!printed.contains("hunter22"))
        #expect(!printed.contains("8 character"))
    }
}

@Suite("Typed text against the field's value")
struct TypedTextTests {
    @Test("dropped or swapped keys differ, a formatter's separators and capitals match, a count of digits says nothing", arguments: [
        ("display", "", "splay", false, TextCheck.differs),
        ("display", "", "dispaly", false, .differs),
        ("0412345678", "", "0412 345 678", false, .match),
        ("hello world", "", "Hello World", false, .match),
        ("123456", "", "2 of 6 digits", false, .unknown),
        ("def", "abc", "abcdef", false, .match),
        ("def", "abc", "abcde", false, .differs),
        ("hl", "hello", "hello", false, .differs),
        ("123456", "old", "old123456", true, .differs),
        ("0412345678", "old", "+61 0412 345 678", true, .differs),
        ("0412345678", "old", "(0412) 345-678", true, .match),
        ("", "old", "", true, .match),
        ("", "old", "Find items", true, .unknown),
        ("seattle", "Search", "Seattle", false, .match),
    ])
    func judge(sent: String, before: String, after: String, replacing: Bool, expected: TextCheck) {
        #expect(TypedText.judge(sent: sent, before: before, after: after, replacing: replacing) == expected)
    }

    @Test("a field with no value, or text longer than a read may hold, is unknown")
    func unknownWithoutAValue() {
        #expect(TypedText.judge(sent: "hello", before: nil, after: nil, replacing: false) == .unknown)
        let long = String(repeating: "a", count: TypedText.longest + 1)
        #expect(TypedText.judge(sent: long, before: nil, after: long, replacing: true) == .unknown)
    }
}
