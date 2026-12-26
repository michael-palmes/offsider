import ArgumentParser
import CoreGraphics
import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

/// A scripted device that answers `alert`'s reads: `answers` until a tap is sent, `afterTap` from then on; in each, a read takes the next answer and the last one repeats.
@MainActor
final class PromptBackend: FakeDeviceBackend, AppPromptReading, AppPromptCapturing, SystemWindowOwnerReading {
    enum Answer {
        case prompt(AppPrompt)
        case refusal(AppPromptRefusal)
    }

    var answers: [Answer] = []
    var afterTap: [Answer] = [.refusal(.notShown(front: nil))]
    var stillThere = true
    /// The prompt a capture finds over the app a test device is held to.
    var overSelectedApp: AppPrompt?
    /// The app the window manager names beneath a focused system window; nil names none.
    var beneathSystemWindow: String?
    private(set) var promptReads = 0
    private(set) var focusReads = 0
    private var readsAfterTap = 0

    func appBeneathSystemWindow(on id: DeviceID) async throws -> String? {
        focusReads += 1
        return beneathSystemWindow
    }

    func appPrompt(for app: String, on id: DeviceID) async throws -> (prompt: AppPrompt, tree: UITree) {
        let answer: Answer
        if session.calls.isEmpty {
            answer = answers[min(promptReads, answers.count - 1)]
        } else {
            answer = afterTap[min(readsAfterTap, afterTap.count - 1)]
            readsAfterTap += 1
        }
        promptReads += 1
        switch answer {
        case .prompt(let prompt): return (prompt, try await accessibilityTree(for: id))
        case .refusal(let refusal): throw refusal
        }
    }

    func stillInFront(_ prompt: AppPrompt, on id: DeviceID) async throws -> Bool { stillThere }

    func promptOverSelectedApp(on id: DeviceID) async throws -> AppPrompt? { overSelectedApp }
}

@MainActor
@Suite("alert")
struct AlertCommandTests {
    static let app = AlertFixtures.android
    static let device = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let phone = DeviceID(rawValue: PolicyFixtures.serial, platform: .android)

    static let tree = AlertFixtures.androidDialog()
    static let prompt = AndroidPermissionPrompt.read(tree, app: app, token: "1a2b")!
    static let gone = PromptBackend.Answer.refusal(.notShown(front: app))

    /// `answers` before the tap; after it, `afterTap`, which by default is the prompt gone.
    static func backend(_ answers: [PromptBackend.Answer], afterTap: [PromptBackend.Answer] = [gone]) -> PromptBackend {
        let backend = PromptBackend(platform: .android, trees: [tree])
        backend.answers = answers
        backend.afterTap = afterTap
        return backend
    }

    /// A clock that moves only when the command sleeps, so a test's time is the time the command chose to wait.
    static func sleepingClock() -> PollClock {
        let time = Locked<TimeInterval>(0)
        return PollClock(now: { time.withLock { $0 } }, sleep: { duration in
            time.withLock { $0 += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
        })
    }

    /// Runs the command's work on `backend` with `loaded` guard rules; returns the report or the failure, and what reached the device.
    static func run(
        _ choice: AppPrompt.Choice?, on backend: PromptBackend, loaded: GuardSources.Loaded = GuardSources.Loaded(),
        environment: AppGuard.Environment = AppGuard.Environment(confirm: { _ in }, signedIn: { _, _ in "tester" }, isTestDevice: { _ in nil }), clock: PollClock? = nil
    ) async -> (report: AlertReport?, failure: CLIError?, sent: [RecordingInputSession.Call]) {
        var report: AlertReport?
        var failure: CLIError?
        await GuardSources.$source.withValue({ loaded }) {
            await AppGuard.$environment.withValue(environment) {
                await DispatchTracker.$current.withValue(DispatchTracker()) {
                    await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
                        do {
                            report = try await AlertCommand.perform(choice, app: app, on: DeviceRouter.Route(backend: backend, device: device), clock: clock ?? sleepingClock())
                        } catch {
                            failure = error as? CLIError ?? CLIError(errorDescription: "\(error)")
                        }
                    }
                }
            }
        }
        return (report, failure, backend.session.calls)
    }

    static func rules(_ rules: [GuardRule], for app: String = app) -> GuardSources.Loaded {
        var loaded = GuardSources.Loaded()
        loaded.approvals = GuardApprovals().approving(GuardConfig(apps: [app], rules: rules), source: nil, now: Date(timeIntervalSince1970: 0))
        return loaded
    }

    static func centre(_ label: String) -> RecordingInputSession.Call {
        let frame = prompt.buttons.first { $0.label == label }!.frame
        return .perform(.tapAt(x: frame.center.x, y: frame.center.y))
    }

    // MARK: Arguments

    @Test("an unknown action, no --app, choose with no text and a text on another action are usage errors", arguments: [
        ["grant", "--app", app, "--device", "emulator-5554"],
        ["accept", "--device", "emulator-5554"],
        ["choose", "--app", app, "--device", "emulator-5554"],
        ["choose", " ", "--app", app, "--device", "emulator-5554"],
        ["deny", "Allow", "--app", app, "--device", "emulator-5554"],
    ])
    func usage(arguments: [String]) {
        #expect(throws: (any Error).self) { try AlertCommand.parse(arguments) }
    }

    @Test("each action parses to what it does to the prompt")
    func plans() throws {
        #expect(try AlertCommand.parse(["show", "--app", Self.app, "--device", "emulator-5554"]).plan().choice == nil)
        #expect(try AlertCommand.parse(["accept", "--app", Self.app, "--device", "emulator-5554"]).plan().choice == .accept)
        #expect(try AlertCommand.parse(["deny", "--app", Self.app, "--device", "emulator-5554"]).plan().choice == .deny)
        #expect(try AlertCommand.parse(["choose", "Only this time", "--app", Self.app, "--device", "emulator-5554"]).plan().choice == .label("Only this time"))
    }

    // MARK: Devices

    @Test("a phone in personal use is refused in one line before anything is read, and the prompt is the user's")
    func personalPhone() {
        let entry = PolicyFixtures.entry(.android, key: PolicyFixtures.serial, expires: nil, apps: [Self.app])
        let gate = DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [entry])))
        let backend = Self.backend([.prompt(Self.prompt)])
        let error = #expect(throws: CLIError.self) { try AlertCommand.requireDevice(DeviceRouter.Route(backend: backend, device: Self.phone, allowance: entry), gate: gate) }
        #expect(error?.reason == .personRequired)
        #expect(error?.userFacingDescription.contains("is in personal use, not a test device") == true)
        #expect(error?.userFacingDescription.contains("\n") == false)
        #expect(error?.ask == "Can you answer the prompt on \(PersonAsk.devicePlaceholder)?")
        #expect(backend.promptReads == 0 && backend.treeReads == 0)
    }

    @Test("a test device a person chose passes, and stops being one when managed policy turns test devices off")
    func testDevice() throws {
        let entry = DeviceAllowance(platform: .android, key: PolicyFixtures.serial, name: "Test phone", added: PolicyFixtures.added, expires: nil, apps: [], testDevice: true)
        let route = DeviceRouter.Route(backend: Self.backend([.prompt(Self.prompt)]), device: Self.phone, allowance: entry)
        try AlertCommand.requireDevice(route, gate: .fixed(PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [entry]))))

        let managed = ManagedDevicePolicy(allowTestDevices: false)
        let error = #expect(throws: CLIError.self) {
            try AlertCommand.requireDevice(route, gate: DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: managed, list: DeviceAllowList(entries: [entry]))))
        }
        #expect(error?.reason == .personRequired)
        #expect(error?.userFacingDescription.contains("your organisation does not allow test devices (allowTestDevices)") == true)
        #expect(error?.userFacingDescription.contains("administrator of this Mac") == true)
        #expect(error?.userFacingDescription.contains("personal use") == false)
    }

    @Test("an iPhone or iPad test device passes, and under managed policy that keeps it from being driven whole the refusal names the key, never personal use", arguments: [
        (ManagedDevicePolicy(allowTestDevices: false), "your organisation does not allow test devices (allowTestDevices)"),
        (ManagedDevicePolicy(allowedBundleIDs: [AlertFixtures.ios], allowTestDevices: true), "your organisation limits the apps on this Mac (allowedBundleIDs)"),
    ])
    func iPhoneTestDevice(managed: ManagedDevicePolicy, names: String) throws {
        let entry = DeviceAllowance(platform: .ios, key: PolicyFixtures.phone, name: "Test iPhone", added: PolicyFixtures.added, expires: nil, apps: [], team: "ABCDE12345", testDevice: true)
        let route = DeviceRouter.Route(backend: PromptBackend(platform: .ios, trees: []), device: DeviceID(rawValue: PolicyFixtures.phone, platform: .ios), allowance: entry)
        try AlertCommand.requireDevice(route, gate: .fixed(PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [entry]))))

        let error = #expect(throws: CLIError.self) {
            try AlertCommand.requireDevice(route, gate: DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: managed, list: DeviceAllowList(entries: [entry]))))
        }
        #expect(error?.reason == .personRequired)
        #expect(error?.userFacingDescription.contains(names) == true, "\(error?.userFacingDescription ?? "")")
        #expect(error?.userFacingDescription.contains("personal use") == false)
    }

    @Test("a simulator and an emulator pass; a backend that cannot read prompts says what to use on a test device")
    func otherDevices() throws {
        try AlertCommand.requireDevice(DeviceRouter.Route(backend: Self.backend([.prompt(Self.prompt)]), device: Self.device))
        let entry = DeviceAllowance(platform: .ios, key: PolicyFixtures.phone, name: "Test iPhone", added: PolicyFixtures.added, expires: nil, apps: [], team: "ABCDE12345", testDevice: true)
        let route = DeviceRouter.Route(backend: FakeDeviceBackend(trees: []), device: DeviceID(rawValue: PolicyFixtures.phone, platform: .ios), allowance: entry)
        let error = #expect(throws: CLIError.self) {
            try AlertCommand.requireDevice(route, gate: .fixed(PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: [entry]))))
        }
        #expect(error?.reason == .notSupported)
        #expect(error?.hint == "offsider describe-ui --summary --device \(PolicyFixtures.phone)")
    }

    // MARK: Reading and answering

    @Test("show reads the prompt and sends nothing")
    func show() async {
        let result = await Self.run(nil, on: Self.backend([.prompt(Self.prompt)]))
        #expect(result.report?.prompt == Self.prompt)
        #expect(result.report?.chosen == nil)
        #expect(result.sent.isEmpty)
    }

    @Test("deny, accept and choose each tap their one button's middle, once", arguments: [
        (AppPrompt.Choice.deny, "Don’t allow"), (.accept, "While using the app"), (.label("Only this time"), "Only this time"),
    ])
    func answers(choice: AppPrompt.Choice, label: String) async {
        let result = await Self.run(choice, on: Self.backend([.prompt(Self.prompt)]))
        #expect(result.failure == nil)
        #expect(result.sent == [Self.centre(label)])
        #expect(result.report?.chosen?.label == label)
        #expect(result.report?.action == choice.word)
        #expect(result.report?.next == nil)
    }

    @Test("a text no button has is selector_not_found with the buttons as candidates, and nothing is sent")
    func unknownLabel() async {
        let result = await Self.run(.label("Always"), on: Self.backend([.prompt(Self.prompt)]))
        #expect(result.failure?.reason == .selectorNotFound)
        #expect(result.failure?.candidates.map(\.label) == ["While using the app", "Only this time", "Don’t allow"])
        #expect(result.sent.isEmpty)
    }

    @Test("accept on a prompt with no grant Offsider can tell names the buttons and choose, and sends nothing")
    func noAcceptButton() async {
        var prompt = Self.prompt
        prompt.buttons = prompt.buttons.map { AppPrompt.Button(label: $0.label, role: $0.role == .accept ? .other : $0.role, frame: $0.frame) }
        let result = await Self.run(.accept, on: Self.backend([.prompt(prompt)]))
        #expect(result.failure?.reason == .selectorAmbiguous)
        #expect(result.failure?.hint == "offsider alert choose \"<label>\" --app \(Self.app) --device emulator-5554")
        #expect(result.sent.isEmpty)
    }

    @Test("what is in front in place of the app's prompt is named, with the exit an agent can branch on, and nothing is sent", arguments: [
        (AppPromptRefusal.notShown(front: app), FailureReason.alertNotShown, "\(app) itself is in front"),
        (.notShown(front: "com.example.launcher"), .alertNotShown, "com.example.launcher is in front"),
        (.otherApp(requester: "com.example.other", why: "com.example.other raised it"), .systemPromptInFront, "com.example.other raised it"),
        (.nothingBeneath(alert: #""Allow Playground to access your camera?""#), .systemPromptInFront, "no app is beneath the alert"),
        (.notPermission(what: "the system prompt \"Save Password?\" from SafariViewService"), .systemPromptInFront, "Save Password?"),
        (.unreadable(why: "none of its buttons carries a permission button id"), .notSupported, "does not know its layout"),
    ])
    func refusals(refusal: AppPromptRefusal, reason: FailureReason, names: String) async {
        let result = await Self.run(.accept, on: Self.backend([.refusal(refusal)]))
        #expect(result.failure?.reason == reason)
        #expect(result.failure?.userFacingDescription.contains(names) == true, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.failure?.userFacingDescription.contains("\n") == false)
        #expect(result.sent.isEmpty)
    }

    @Test("another app's prompt names the command that reads it for that app")
    func otherAppHint() {
        let failure = AlertCommand.failure(.otherApp(requester: "com.example.other", why: "com.example.other raised it"), app: Self.app, device: Self.device)
        #expect(failure.hint == "offsider alert show --app com.example.other --device emulator-5554")
        #expect(failure.reason.exitCode == .deviceUnavailable)
        #expect(FailureReason.alertNotShown.exitCode == .selectorNotFound)
    }

    @Test("a prompt that left before the tap is foreground_changed, and nothing is sent")
    func leftBeforeTheTap() async {
        let backend = Self.backend([.prompt(Self.prompt)])
        backend.stillThere = false
        let result = await Self.run(.deny, on: backend)
        #expect(result.failure?.reason == .foregroundChanged)
        #expect(result.sent.isEmpty)
    }

    @Test("a button whose middle lies outside the prompt's box, as on a prompt that scrolls, is not tapped")
    func clippedButton() async {
        var prompt = Self.prompt
        prompt.frame = UIFrame(x: 85, y: 266, width: 681, height: 150)
        let result = await Self.run(.accept, on: Self.backend([.prompt(prompt)]))
        #expect(result.failure?.reason == .targetOffScreen)
        #expect(result.sent.isEmpty)
    }

    @Test("with nothing readable in front, the refusal still names the app and says nothing was sent")
    func nothingReadable() {
        let failure = AlertCommand.failure(.notShown(front: nil), app: Self.app, device: Self.device)
        #expect(failure.userFacingDescription == "No permission prompt for \(Self.app) is in front on emulator-5554. Nothing was sent.")
    }

    /// The prompt with every button `rows` rows below where it comes to rest, as a read mid-slide gives it.
    static func sliding(_ rows: Double) -> AppPrompt {
        var moved = prompt
        moved.buttons = moved.buttons.map { AppPrompt.Button(label: $0.label, role: $0.role, frame: UIFrame(x: $0.frame.x, y: $0.frame.y + rows * 60, width: $0.frame.width, height: $0.frame.height)) }
        return moved
    }

    @Test("a prompt still sliding in is not tapped where a button was: the tap waits for two reads that agree and lands on the button at rest")
    func waitsForThePromptToSettle() async {
        // One row off is exactly where the next button down will be.
        let result = await Self.run(.accept, on: Self.backend([.prompt(Self.sliding(1)), .prompt(Self.sliding(0.5)), .prompt(Self.prompt)]))
        #expect(result.failure == nil)
        #expect(result.sent == [Self.centre("While using the app")])
    }

    @Test("a prompt that never stops moving is screen_not_idle after three seconds on the clock, with nothing sent")
    func neverSettles() async {
        let moving = (0..<40).map { PromptBackend.Answer.prompt(Self.sliding(Double($0) / 10)) }
        let result = await Self.run(.accept, on: Self.backend(moving))
        #expect(result.failure?.reason == .screenNotIdle)
        #expect(result.sent.isEmpty)
    }

    /// The prompt where a move began, as Android's tree holds a moving window there: every button `rows` rows below rest, above when negative.
    static func held(_ rows: Double, _ motion: AppPrompt.Motion = .animating) -> AppPrompt {
        var held = sliding(rows)
        held.motion = motion
        return held
    }

    @Test("a prompt the device calls moving is not tapped where its tree holds it, though reads agree: the tap lands on the button at rest")
    func waitsForAMovingPrompt() async {
        let result = await Self.run(.accept, on: Self.backend([.prompt(Self.held(2.5)), .prompt(Self.held(2.5)), .prompt(Self.held(2.5)), .prompt(Self.prompt)]))
        #expect(result.failure == nil)
        #expect(result.sent == [Self.centre("While using the app")])
    }

    @Test("frames off their layout with nothing animating that stay put for a second are taken as still and answered, never left to time out")
    func heldFramesAreAnsweredInTheEnd() async throws {
        let result = await Self.run(.accept, on: Self.backend([.prompt(Self.held(2.5, .offFrame))]))
        #expect(result.failure == nil)
        let frame = try #require(Self.held(2.5).buttons.first { $0.label == "While using the app" }).frame
        #expect(result.sent == [.perform(.tapAt(x: frame.center.x, y: frame.center.y))])
    }

    @Test("a long animation that holds the frames above rest, where deny would meet a button that allows, is waited out: deny taps at rest")
    func longAnimationIsWaitedOut() async {
        // Seven animating reads pass a second; the tree then lags for two more before it jumps to rest.
        let slide = Array(repeating: PromptBackend.Answer.prompt(Self.held(-1)), count: 7) + Array(repeating: .prompt(Self.held(-1, .offFrame)), count: 2)
        let result = await Self.run(.deny, on: Self.backend(slide + [.prompt(Self.prompt)]))
        #expect(result.failure == nil)
        #expect(result.sent == [Self.centre("Don’t allow")])
    }

    @Test("an animation that outlasts the settle time is screen_not_idle with nothing sent, and the hint is the whole command to run again", arguments: [
        (AppPrompt.Choice.deny, "deny"), (.label("Don't allow"), #"choose 'Don'\''t allow'"#),
    ])
    func endlessAnimation(choice: AppPrompt.Choice, words: String) async {
        let result = await Self.run(choice, on: Self.backend([.prompt(Self.held(-1))]))
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .screenNotIdle)
        let retry = "offsider alert \(words) --app \(Self.app) --device emulator-5554"
        #expect(result.failure?.hint == retry)
        #expect(result.failure?.userFacingDescription.contains("`\(retry)`") == true)
    }

    @Test("a prompt that shows a moment after the first read is still read; none at all is alert_not_shown after the second read")
    func latePrompt() async {
        let late = Self.backend([Self.gone, .prompt(Self.prompt)])
        let shown = await Self.run(nil, on: late)
        #expect(shown.report?.prompt == Self.prompt)

        let none = Self.backend([Self.gone])
        let missing = await Self.run(nil, on: none)
        #expect(missing.failure?.reason == .alertNotShown)
        #expect(none.promptReads == 2)
    }

    static let nothingBeneath = PromptBackend.Answer.refusal(.nothingBeneath(alert: AppPrompt.shown(title: prompt.title)))

    @Test("a read with no app beneath the prompt is looked at again, at first and while the prompt settles, and the tap then lands", arguments: [
        [nothingBeneath, .prompt(prompt)],
        [.prompt(prompt), nothingBeneath, .prompt(prompt)],
        [nothingBeneath, .prompt(prompt), nothingBeneath, nothingBeneath, .prompt(prompt)],
    ])
    func looksAgainWithNoAppBeneath(answers: [PromptBackend.Answer]) async {
        let result = await Self.run(.accept, on: Self.backend(answers))
        #expect(result.failure == nil)
        #expect(result.sent == [Self.centre("While using the app")])
    }

    @Test("a prompt that never has an app beneath it is still refused: after the second look, or once the settle time is up, with nothing sent")
    func neverAnAppBeneath() async {
        let missing = Self.backend([Self.nothingBeneath])
        let result = await Self.run(.accept, on: missing)
        #expect(result.failure?.reason == .systemPromptInFront)
        #expect(missing.promptReads == 2 && result.sent.isEmpty)

        let lost = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt), Self.nothingBeneath]))
        #expect(lost.failure?.reason == .systemPromptInFront)
        #expect(lost.sent.isEmpty)
    }

    @Test("after the tap, a read with no app beneath the prompt is a prompt still up, never one that has gone")
    func nothingBeneathIsStillUp() async {
        let stuck = await Self.run(.deny, on: Self.backend([.prompt(Self.prompt)], afterTap: [Self.nothingBeneath]))
        #expect(stuck.failure?.reason == .notVerified)

        let answered = await Self.run(.deny, on: Self.backend([.prompt(Self.prompt)], afterTap: [Self.nothingBeneath, Self.gone]))
        #expect(answered.failure == nil && answered.report?.next == nil)
    }

    @Test("after the tap, another alert with no app beneath it is not the prompt that was answered, which has gone")
    func anotherAlertOverTheHomeScreen() async {
        let other = PromptBackend.Answer.refusal(.nothingBeneath(alert: AppPrompt.shown(title: "Allow Clock to send you notifications?")))
        let answered = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)], afterTap: [other]))
        #expect(answered.failure == nil && answered.sent.count == 1)
    }

    @Test("a prompt that leaves while it is being read is named as gone, with nothing sent")
    func leavesWhileSettling() async {
        let result = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt), Self.gone]))
        #expect(result.failure?.reason == .alertNotShown)
        #expect(result.sent.isEmpty)
    }

    @Test("no prompt follows only once the prompt has been gone a full second on the clock, however fast the reads come back")
    func watchesOnAClock() async {
        let backend = Self.backend([.prompt(Self.prompt)])
        let result = await Self.run(.deny, on: backend)
        #expect(result.report?.next == nil && result.failure == nil)
        // Two reads that agree before the tap, then one each 250 ms until the second is up: none of them alone ends the watch.
        #expect(backend.promptReads == 2 + Int(AlertCommand.followWait / 0.25))
    }

    @Test("a second prompt that shows after a read saw none, within that second, is still the next prompt")
    func nextPromptAfterAGap() async {
        var second = Self.prompt
        second.title = "Allow Playground to send you notifications?"
        let result = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)], afterTap: [Self.gone, Self.gone, .prompt(second)]))
        #expect(result.report?.next?.title == "Allow Playground to send you notifications?")
    }

    @Test("a prompt still up after the tap is not_verified; the next prompt an app raises is reported")
    func afterTheTap() async {
        let stuck = await Self.run(.deny, on: Self.backend([.prompt(Self.prompt)], afterTap: [.prompt(Self.prompt)]))
        #expect(stuck.failure?.reason == .notVerified)
        #expect(stuck.sent.count == 1)

        var second = Self.prompt
        second.title = "Allow Playground to send you notifications?"
        let followed = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)], afterTap: [.prompt(second)]))
        #expect(followed.report?.next?.title == "Allow Playground to send you notifications?")
        #expect(followed.report?.textLines.contains("Another prompt followed:") == true)
    }

    // MARK: Save-password prompts

    static func saveNode(_ role: UIRole, id: String, label: String, frame: UIFrame, package: String = "android") -> UINode {
        UINode(role: role, id: id, label: label, frame: frame, enabled: true, native: .android(AndroidNativeAttributes(resourceId: id, package: package)))
    }

    static func screen(over app: String = app, dialog: [UINode]) -> UITree {
        let form = UINode(role: .application, frame: FakeUI.frame(0, 0, 1080, 2400), native: .android(AndroidNativeAttributes(package: app)), children: [
            saveNode(.secureTextField, id: "password-field", label: "Password", frame: FakeUI.frame(40, 600, 1000, 120), package: app),
        ])
        let window = UINode(role: .window, frame: FakeUI.frame(0, 1700, 1080, 700), native: .android(AndroidNativeAttributes(package: "android")), children: dialog)
        return UITree(platform: .android, device: "emulator-5554", roots: dialog.isEmpty ? [form] : [form, window])
    }

    static func saveDialog(decline: String, y: Double = 2100) -> [UINode] {
        [
            saveNode(.text, id: "android:id/autofill_save_title", label: "Save password to Example?", frame: FakeUI.frame(40, y - 200, 900, 60)),
            saveNode(.button, id: "android:id/autofill_save_no", label: decline, frame: FakeUI.frame(500, y, 200, 120)),
            saveNode(.button, id: "android:id/autofill_save_yes", label: "Save", frame: FakeUI.frame(740, y, 200, 120)),
        ]
    }

    static func keyboard() -> UINode {
        UINode(role: .keyboard, frame: FakeUI.frame(0, 1500, 1080, 900), native: .android(AndroidNativeAttributes(package: "com.example.keyboard")), children: [
            saveNode(.button, id: "key-q", label: "q", frame: FakeUI.frame(0, 1600, 100, 120), package: "com.example.keyboard"),
        ])
    }

    @Test("deny declines the saved-password sheet over the app by the system's no button, never Continue or a saved login")
    func declinesPasswordSheet() async {
        let sheet = [
            Self.saveNode(.text, id: "com.google.android.gms:id/title", label: "Use your saved password for Playground?", frame: FakeUI.frame(40, 1800, 900, 60)),
            UINode(role: .list, id: "android:id/autofill_dialog_list", frame: FakeUI.frame(40, 1880, 1000, 160), native: .android(AndroidNativeAttributes(resourceId: "android:id/autofill_dialog_list", package: "android")), children: [
                Self.saveNode(.text, id: "row", label: "tester@example.com", frame: FakeUI.frame(40, 1900, 1000, 100)),
            ]),
            Self.saveNode(.button, id: "android:id/autofill_dialog_no", label: "Cancel", frame: FakeUI.frame(40, 2100, 400, 120)),
            Self.saveNode(.button, id: "android:id/autofill_dialog_yes", label: "Continue", frame: FakeUI.frame(640, 2100, 400, 120)),
        ]
        let result = await Self.run(.deny, on: Self.saveBackend([Self.screen(dialog: sheet), Self.screen(dialog: [])]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [.perform(.tapAt(x: 240, y: 2160))])
        #expect(result.report?.chosen?.label == "Cancel")
        #expect(result.report?.prompt.title == "Use your saved password for Playground?")
    }

    @Test("a sheet whose header Play services draws and Offsider redacts, with no decline, is named and never tapped")
    func redactedPasswordSheetWithoutDecline() async {
        let sheet = UINode(role: .window, id: "android:id/autofill_dialog_picker", frame: FakeUI.frame(0, 1700, 1080, 700), native: .android(AndroidNativeAttributes(resourceId: "android:id/autofill_dialog_picker", package: "android")), children: [
            Self.saveNode(.text, id: "com.google.android.gms:id/title", label: "Use the password saved for tester@example.com?", frame: FakeUI.frame(40, 1800, 900, 60), package: "com.google.android.gms"),
            Self.saveNode(.button, id: "android:id/autofill_dialog_yes", label: "Continue", frame: FakeUI.frame(640, 2100, 400, 120)),
        ])
        var screen = Self.screen(dialog: [])
        screen.roots.append(sheet)
        let result = await Self.run(.deny, on: Self.saveBackend([screen, screen]))
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .systemPromptInFront)
        #expect(result.failure?.userFacingDescription.contains("tester@example.com") == false)
    }

    @Test("the keyboard on screen beside the app does not stop the decline")
    func saveDialogWithKeyboardUp() async {
        var screen = Self.screen(dialog: Self.saveDialog(decline: "Not now"))
        screen.roots.insert(Self.keyboard(), at: 1)
        var after = Self.screen(dialog: [])
        after.roots.append(Self.keyboard())
        let result = await Self.run(.deny, on: Self.saveBackend([screen, after]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [.perform(.tapAt(x: 600, y: 2160))])
    }

    @Test("a password manager's own save sheet over the app is declined by its Not now, never its Save")
    func passwordManagerSheetDeclined() async {
        let manager = "com.example.passwords"
        let sheet = [
            Self.saveNode(.header, id: "sheet-title", label: "Save password?", frame: FakeUI.frame(40, 1800, 900, 60), package: manager),
            Self.saveNode(.button, id: "not-now", label: "Not now", frame: FakeUI.frame(40, 2100, 200, 120), package: manager),
            Self.saveNode(.button, id: "save", label: "Save", frame: FakeUI.frame(740, 2100, 200, 120), package: manager),
        ]
        let result = await Self.run(.deny, on: Self.saveBackend([Self.screen(dialog: sheet), Self.screen(dialog: [])]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [.perform(.tapAt(x: 140, y: 2160))])
    }

    @Test("a dialog still sliding up is tapped only once two reads agree, where it came to rest")
    func saveDialogSettlesBeforeTap() async {
        let screens = [2400.0, 2250, 2100, 2100].map { Self.screen(dialog: Self.saveDialog(decline: "Not now", y: $0)) } + [Self.screen(dialog: [])]
        let backend = PromptBackend(platform: .android, trees: screens)
        backend.answers = [.refusal(.notShown(front: Self.app))]
        let result = await Self.run(.deny, on: backend)
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [.perform(.tapAt(x: 600, y: 2160))])
    }

    static func saveBackend(_ screens: [UITree]) -> PromptBackend {
        let backend = PromptBackend(platform: .android, trees: screens, advanceTreeOnInput: true)
        backend.answers = [.refusal(.notShown(front: app))]
        return backend
    }

    @Test("deny with no permission prompt declines Android's own save dialog over the app by its decline alone, Never included", arguments: ["Not now", "Never"])
    func declinesSaveDialog(decline: String) async {
        let result = await Self.run(.deny, on: Self.saveBackend([Self.screen(dialog: Self.saveDialog(decline: decline)), Self.screen(dialog: [])]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [.perform(.tapAt(x: 600, y: 2160))])
        #expect(result.report?.savePrompt == true)
        #expect(result.report?.chosen?.label == decline)
        #expect(result.report?.action == "deny")
        #expect(result.report?.prompt.title == "Save password to Example?")
    }

    @Test("show names a save dialog over the app by its title and its decline alone, never Save, and sends nothing")
    func showNamesSaveDialog() async throws {
        let result = await Self.run(nil, on: Self.saveBackend([Self.screen(dialog: Self.saveDialog(decline: "Not now"))]))
        let report = try #require(result.report)
        #expect(result.sent.isEmpty)
        #expect(report.savePrompt && report.chosen == nil)
        #expect(report.prompt.title == "Save password to Example?")
        #expect(report.prompt.buttons.map(\.label) == ["Not now"] && report.prompt.buttons.map(\.role) == [.deny])
        #expect(report.textLines.first == #"Password prompt over \#(Self.app): "Save password to Example?""#)
        #expect(report.jsonLine(device: Self.device).contains(#""action":"show","kind":"password""#))
    }

    @Test("accept and choose never answer a save dialog: they say Offsider only declines it, name deny, and send nothing", arguments: [
        AppPrompt.Choice.accept, .label("Save"),
    ])
    func onlyDenyDeclines(choice: AppPrompt.Choice) async {
        let result = await Self.run(choice, on: Self.saveBackend([Self.screen(dialog: Self.saveDialog(decline: "Not now"))]))
        #expect(result.failure?.reason == .systemPromptInFront)
        #expect(result.failure?.hint == "offsider alert deny --app \(Self.app) --device emulator-5554")
        #expect(result.failure?.userFacingDescription.contains("only ever declines it, never Save") == true)
        #expect(result.sent.isEmpty)
    }

    // MARK: The saved-password sheet as a device reads it

    static let sheetTitle = "Use your saved password for Playground?"
    static let savedAccount = "tester@example.com"

    /// Android's saved-password sheet as a read walks it when it holds the focus: its window alone, none of the app's; `package` other than android makes a look-alike.
    static func sheetAlone(decline: String? = "No thanks", package: String = "android") -> UITree {
        var children = [
            saveNode(.text, id: "com.google.android.gms:id/title", label: sheetTitle, frame: FakeUI.frame(40, 1800, 900, 60), package: package),
            UINode(role: .list, id: "android:id/autofill_dialog_list", frame: FakeUI.frame(40, 1880, 1000, 160), native: .android(AndroidNativeAttributes(resourceId: "android:id/autofill_dialog_list", package: package)), children: [
                saveNode(.text, id: "row", label: savedAccount, frame: FakeUI.frame(40, 1900, 1000, 100), package: package),
            ]),
            saveNode(.button, id: "android:id/autofill_dialog_yes", label: "Continue", frame: FakeUI.frame(640, 2100, 400, 120), package: package),
        ]
        if let decline { children.append(saveNode(.button, id: "android:id/autofill_dialog_no", label: decline, frame: FakeUI.frame(40, 2100, 400, 120), package: package)) }
        let window = UINode(role: .window, id: "android:id/autofill_dialog_picker", frame: FakeUI.frame(0, 1700, 1080, 700), native: .android(AndroidNativeAttributes(resourceId: "android:id/autofill_dialog_picker", package: package)), children: children)
        return UITree(platform: .android, device: "emulator-5554", roots: [window])
    }

    static let noThanks = RecordingInputSession.Call.perform(.tapAt(x: 240, y: 2160))

    /// `screens` before the tap, then after it; the window manager names `beneath` under the focused sheet.
    static func sheetBackend(_ screens: [UITree], beneath: String? = app) -> PromptBackend {
        let backend = saveBackend(screens)
        backend.beneathSystemWindow = beneath
        return backend
    }

    @Test("show names the sheet a read walked alone, over the app the window manager names: its title and its no button, never Continue or a saved login")
    func showsSheetAlone() async throws {
        let backend = Self.sheetBackend([Self.sheetAlone()])
        let result = await Self.run(nil, on: backend)
        let report = try #require(result.report, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent.isEmpty)
        #expect(report.savePrompt)
        #expect(report.prompt.title == Self.sheetTitle)
        #expect(report.prompt.buttons.map(\.label) == ["No thanks"] && report.prompt.buttons.map(\.role) == [.deny])
        let json = report.jsonLine(device: Self.device)
        #expect(json.contains(#""kind":"password""#))
        #expect(!json.contains("Continue") && !json.contains(Self.savedAccount))
        #expect(backend.focusReads == 1)
    }

    @Test("deny declines the sheet a read walked alone by its no button, then sees it gone")
    func deniesSheetAlone() async throws {
        let result = await Self.run(.deny, on: Self.sheetBackend([Self.sheetAlone(), Self.screen(dialog: [])]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [Self.noThanks])
        #expect(result.report?.chosen?.label == "No thanks")
        #expect(result.report?.savePrompt == true)
    }

    @Test("accept and choose never press Continue or a saved login on the sheet: each says why, names deny and sends nothing", arguments: [
        AppPrompt.Choice.accept, .label("Continue"), .label(savedAccount),
    ])
    func sheetNeverAccepted(choice: AppPrompt.Choice) async {
        let result = await Self.run(choice, on: Self.sheetBackend([Self.sheetAlone()]))
        #expect(result.sent.isEmpty)
        #expect(result.failure?.reason == .systemPromptInFront)
        #expect(result.failure?.hint == "offsider alert deny --app \(Self.app) --device emulator-5554")
        #expect(result.failure?.userFacingDescription.contains("never Continue or a saved login") == true)
        #expect(result.failure?.userFacingDescription.contains(Self.savedAccount) == false)
        #expect(result.failure?.ask == nil)
    }

    @Test("choose with the sheet's own decline label declines it, as deny does")
    func chooseDeclineLabel() async {
        let result = await Self.run(.label("No  thanks"), on: Self.sheetBackend([Self.sheetAlone(), Self.screen(dialog: [])]))
        #expect(result.failure == nil, "\(result.failure?.userFacingDescription ?? "")")
        #expect(result.sent == [Self.noThanks])
        #expect(result.report?.chosen?.label == "No thanks")
    }

    @Test("show and accept keep the refusal for a permission prompt they cannot read, with no save-prompt read", arguments: [AppPrompt.Choice?.none, .accept])
    func unreadableKeepsRefusal(choice: AppPrompt.Choice?) async {
        let backend = Self.sheetBackend([Self.sheetAlone()])
        backend.answers = [.refusal(.unreadable(why: "an unknown layout"))]
        let result = await Self.run(choice, on: backend)
        #expect(result.failure?.reason == .notSupported)
        #expect(backend.treeReads == 0)
        #expect(result.sent.isEmpty)
    }

    @Test("a sheet with no no button is named for a person by show, and deny sends nothing")
    func sheetWithoutDecline() async throws {
        let shown = await Self.run(nil, on: Self.sheetBackend([Self.sheetAlone(decline: nil)]))
        #expect(shown.report?.prompt.buttons.isEmpty == true)
        let denied = await Self.run(.deny, on: Self.sheetBackend([Self.sheetAlone(decline: nil)]))
        #expect(denied.failure?.reason == .systemPromptInFront)
        #expect(denied.failure?.ask?.contains("Can you close") == true)
        #expect(denied.sent.isEmpty)
    }

    @Test("a look-alike from another package with the sheet's ids is not the sheet: nothing is named or sent", arguments: [nil, AppPrompt.Choice.deny])
    func lookAlikeSheet(choice: AppPrompt.Choice?) async {
        for package in ["com.example.lookalike", Self.app] {
            let backend = Self.sheetBackend([Self.sheetAlone(package: package)])
            let result = await Self.run(choice, on: backend)
            #expect(result.failure?.reason == .alertNotShown)
            #expect(result.sent.isEmpty)
            #expect(backend.focusReads == 0)
        }
    }

    @Test("the sheet over another app, or with no one app named beneath it, is left alone", arguments: [
        (nil, "com.example.other"), (AppPrompt.Choice.deny, "com.example.other"), (nil, nil), (AppPrompt.Choice.deny, nil),
    ] as [(AppPrompt.Choice?, String?)])
    func sheetOverAnotherApp(choice: AppPrompt.Choice?, beneath: String?) async {
        let result = await Self.run(choice, on: Self.sheetBackend([Self.sheetAlone()], beneath: beneath))
        #expect(result.failure?.reason == .alertNotShown)
        #expect(result.sent.isEmpty)
    }

    @Test("a read that lists another app's window beside the sheet is left alone, whatever the window manager says")
    func sheetBesideAnotherApp() async {
        var screen = Self.sheetAlone()
        screen.roots.insert(UINode(role: .application, frame: FakeUI.frame(0, 0, 1080, 1600), native: .android(AndroidNativeAttributes(package: "com.example.other")), children: [
            Self.saveNode(.button, id: "other-button", label: "Sign in", frame: FakeUI.frame(40, 300, 400, 120), package: "com.example.other"),
        ]), at: 0)
        let result = await Self.run(.deny, on: Self.sheetBackend([screen]))
        #expect(result.failure?.reason == .alertNotShown)
        #expect(result.sent.isEmpty)
    }

    @Test("a sheet still up after its no button is tapped is not_verified")
    func sheetStaysAfterDeny() async {
        let result = await Self.run(.deny, on: Self.sheetBackend([Self.sheetAlone(), Self.sheetAlone()]))
        #expect(result.failure?.reason == .notVerified)
        #expect(result.sent == [Self.noThanks])
    }

    @Test("a save dialog over another app is left alone, with nothing sent")
    func saveDialogOverAnotherApp() async {
        let result = await Self.run(.deny, on: Self.saveBackend([Self.screen(over: "com.example.other", dialog: Self.saveDialog(decline: "Not now"))]))
        #expect(result.failure?.reason == .alertNotShown)
        #expect(result.sent.isEmpty)
    }

    @Test("a save dialog with another app beside this one, as in split screen, is left alone")
    func saveDialogBesideAnotherApp() async {
        var screen = Self.screen(dialog: Self.saveDialog(decline: "Never"))
        screen.roots.append(UINode(role: .application, frame: FakeUI.frame(0, 1200, 1080, 400), native: .android(AndroidNativeAttributes(package: "com.example.other")), children: [
            Self.saveNode(.button, id: "other-button", label: "Sign in", frame: FakeUI.frame(40, 1300, 400, 120), package: "com.example.other"),
        ]))
        let result = await Self.run(.deny, on: Self.saveBackend([screen]))
        #expect(result.failure?.reason == .alertNotShown)
        #expect(result.sent.isEmpty)
    }

    @Test("a save dialog whose other button is not a decline is named for a person, and Save is never tapped")
    func saveDialogWithNoDecline() async {
        let result = await Self.run(.deny, on: Self.saveBackend([Self.screen(dialog: Self.saveDialog(decline: "Update"))]))
        #expect(result.failure?.reason == .systemPromptInFront)
        #expect(result.failure?.userFacingDescription.contains("never taps Save") == true)
        #expect(result.failure?.ask?.contains("Save password to Example?") == true)
        #expect(result.sent.isEmpty)
    }

    @Test("a save dialog still up after the decline is not_verified after one tap")
    func saveDialogStays() async {
        let stuck = Self.screen(dialog: Self.saveDialog(decline: "Not now"))
        let result = await Self.run(.deny, on: Self.saveBackend([stuck, stuck]))
        #expect(result.failure?.reason == .notVerified)
        #expect(result.sent.count == 1)
    }

    // MARK: The app guard

    static let never = GuardRule(name: "Camera access", action: .never, control: GuardMatcher(label: "While using the app"))
    static let ask = GuardRule(name: "Camera access", action: .ask, control: GuardMatcher(labelContains: "this time"))

    @Test("a never rule on the button refuses accept and choose with nothing sent, though the app has no element on screen")
    func neverRule() async {
        let accept = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.never]))
        #expect(accept.failure?.reason == .guardedControl)
        #expect(accept.failure?.userFacingDescription.contains("\"Camera access\"") == true)
        #expect(accept.sent.isEmpty)

        let choose = await Self.run(.label("While using the app"), on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.never]))
        #expect(choose.failure?.reason == .guardedControl)
        #expect(choose.sent.isEmpty)
    }

    @Test("deny passes whatever the rules say, and rules for another app do not hold this one")
    func denyPasses() async {
        let strict = GuardRule(name: "Every answer", action: .never, control: GuardMatcher(labelContains: "allow"))
        let deny = await Self.run(.deny, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([strict]))
        #expect(deny.failure == nil)
        #expect(deny.sent == [Self.centre("Don’t allow")])

        let other = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.never], for: "com.example.other"))
        #expect(other.failure == nil)
        #expect(other.sent == [Self.centre("While using the app")])
    }

    @Test("an ask rule waits for a person: approved it taps, declined or with no saved login it sends nothing")
    func askRule() async {
        let asked = Locked<[String]>([])
        let approving = AppGuard.Environment(confirm: { reason in asked.withLock { $0.append(reason) } }, signedIn: { _, _ in "tester" }, isTestDevice: { _ in nil })
        let approved = await Self.run(.label("Only this time"), on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.ask]), environment: approving)
        #expect(approved.failure == nil)
        #expect(approved.sent == [Self.centre("Only this time")])
        #expect(asked.withLock { $0 }.count == 1)

        let declining = AppGuard.Environment(confirm: { _ in throw CLIError.personRequired("declined", ask: "Can you approve it?") }, signedIn: { _, _ in "tester" }, isTestDevice: { _ in nil })
        let declined = await Self.run(.label("Only this time"), on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.ask]), environment: declining)
        #expect(declined.failure?.reason == .personRequired)
        #expect(declined.sent.isEmpty)

        let signedOut = AppGuard.Environment(confirm: { _ in }, signedIn: { _, _ in nil }, isTestDevice: { _ in nil })
        let refused = await Self.run(.label("Only this time"), on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.ask]), environment: signedOut)
        #expect(refused.failure?.reason == .guardedControl)
        #expect(refused.sent.isEmpty)
    }

    @Test("a rule for a screen holds accept, since the screen beneath a prompt cannot be read, and a whole-screen rule holds every grant")
    func screenRulesCountAsShowing() async {
        let scoped = GuardRule(name: "Camera on checkout", action: .never, control: GuardMatcher(label: "While using the app"), screen: GuardMatcher(id: "checkout-screen"))
        let onScreen = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([scoped]))
        #expect(onScreen.failure?.reason == .guardedControl)
        #expect(onScreen.sent.isEmpty)

        let lookOnly = GuardRule(name: "Statements", action: .never, screen: GuardMatcher(id: "statements-screen"))
        let whole = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([lookOnly]))
        #expect(whole.failure?.reason == .guardedControl)
        #expect(whole.sent.isEmpty)
    }

    @Test("approved rules changed outside Offsider, or a rules file that cannot be read, stop accept rather than open it")
    func brokenRulesFailClosed() async {
        var changed = Self.rules([Self.never])
        changed.sealIntact = false
        changed.sealedApps = [Self.app]
        let sealed = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: changed)
        #expect(sealed.failure?.reason == .guardedControl)
        #expect(sealed.sent.isEmpty)

        var unreadable = GuardSources.Loaded()
        unreadable.problem = "Could not read offsider.guard.json: not valid JSON."
        let broken = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: unreadable)
        #expect(broken.failure?.reason == .usage)
        #expect(broken.sent.isEmpty)
    }

    // MARK: Evidence

    @Test("an answer is one line in the run's timeline with the prompt's title and the button; show records nothing; a refused accept keeps the title and no button")
    func timeline() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        try await fixture.command(fixture.recorder("alert", arguments: ["show", "--app", Self.app])) {
            _ = await Self.run(nil, on: Self.backend([.prompt(Self.prompt)]))
        }
        #expect(fixture.manifest().isEmpty)

        try await fixture.command(fixture.recorder("alert", arguments: ["accept", "--app", Self.app])) {
            _ = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]))
        }
        let line = try #require(fixture.manifest().last)
        #expect(line.command == "alert" && line.file == nil && line.exit == 0)
        #expect(line.prompt == Self.prompt.title)
        #expect(line.button == "While using the app")
        #expect(line.device == "emulator-5554")

        try await fixture.command(fixture.recorder("alert", arguments: ["accept", "--app", Self.app])) {
            _ = await Self.run(.accept, on: Self.backend([.prompt(Self.prompt)]), loaded: Self.rules([Self.never]))
        }
        let refused = try #require(fixture.manifest().last)
        #expect(refused.prompt == Self.prompt.title && refused.button == nil)
        #expect(EvidenceRecorder.records("alert"))
    }
}

/// A value shared with a `@Sendable` closure.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

@Suite("A capture of a permission prompt", .personOutput)
@MainActor
struct AlertCaptureTests {
    static let device = DeviceID(rawValue: PolicyFixtures.serial, platform: .android)

    /// The dialog at (85, 266) 681 x 354 on an 852 x 883 pt screen, captured white at one pixel per point.
    static func capture(prompt: AppPrompt?, arguments: [String] = []) async throws -> (report: ScreenshotReport, image: CGImage) {
        let backend = PromptBackend(
            platform: .android, trees: [AlertCommandTests.tree],
            screenshots: [try ScreenImage.encode(TestImages.make(width: 852, height: 883, background: 255), as: .png)],
            screen: UIScreenInfo(width: 852, height: 883, scale: 1, rotation: .portrait)
        )
        backend.overSelectedApp = prompt
        let path = ScreenshotMaskTests.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let command = try Screenshot.parse(arguments + ["--output", path, "--app", AlertCommandTests.app, "--device", device.rawValue])
        let report = try await command.take(try command.request(), on: DeviceRouter.Route(backend: backend, device: device), masks: try command.maskPlan(environment: ["OFFSIDER_MASK_SECURE": "0"]))
        return (report, try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path))))
    }

    @Test("with the named app's prompt in front, everything outside the prompt is painted and the report says maskUnproven prompt")
    func paintsOutsideThePrompt() async throws {
        let (report, image) = try await Self.capture(prompt: AlertCommandTests.prompt)
        #expect(report.maskUnproven == "prompt")
        for point in [(10, 10), (400, 200), (400, 700), (40, 400), (800, 400), (850, 880)] {
            #expect(ScreenshotMaskTests.pixel(image, point.0, point.1) == ScreenshotMaskTests.black, "\(point)")
        }
        for point in [(90, 270), (425, 430), (760, 615)] {
            #expect(ScreenshotMaskTests.pixel(image, point.0, point.1) == ScreenshotMaskTests.white, "\(point)")
        }
        let json = try #require(JSONSerialization.jsonObject(with: Data(report.jsonLine().utf8)) as? [String: Any])
        #expect(json["maskUnproven"] as? String == "prompt")
    }

    @Test("with no prompt, the capture is as it was: nothing painted, nothing unproven")
    func noPromptNoPaint() async throws {
        let (report, image) = try await Self.capture(prompt: nil)
        #expect(report.maskUnproven == nil)
        #expect(ScreenshotMaskTests.pixel(image, 10, 10) == ScreenshotMaskTests.white)
    }
}
