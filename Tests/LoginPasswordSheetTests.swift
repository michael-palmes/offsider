import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

/// Android's saved-password sheet over a sign-in form, in made-up trees: the system's own ids, a header as an autofill service draws it, and the playground's package.
@MainActor
@Suite("login past a saved-password sheet")
struct LoginPasswordSheetTests {
    static let app = "com.mpalmes.offsider.playground.rn"
    static let username = "tester@example.com"
    static let password = "correct-horse"
    static let title = "Use your saved password for Playground?"
    static let cancel = UIPoint(x: 101, y: 822)

    static func node(_ role: UIRole, id: String? = nil, label: String? = nil, frame: UIFrame, package: String = "android", children: [UINode] = []) -> UINode {
        UINode(role: role, id: id, label: label, frame: frame, enabled: true, native: .android(AndroidNativeAttributes(resourceId: id, package: package)), children: children)
    }

    /// The sheet as Android lays it out; `decline` nil leaves out its no button.
    static func sheet(decline: String? = "Cancel") -> UINode {
        var children = [
            node(.text, id: "com.google.android.gms:id/title", label: title, frame: FakeUI.frame(16, 520, 370, 30)),
            node(.list, id: "android:id/autofill_dialog_list", frame: FakeUI.frame(16, 560, 370, 120), children: [
                node(.text, label: username, frame: FakeUI.frame(16, 570, 370, 40)),
            ]),
            node(.button, id: "android:id/autofill_dialog_yes", label: "Continue", frame: FakeUI.frame(216, 800, 170, 44)),
        ]
        if let decline { children.append(node(.button, id: "android:id/autofill_dialog_no", label: decline, frame: FakeUI.frame(16, 800, 170, 44))) }
        return node(.window, id: "android:id/autofill_dialog_picker", frame: FakeUI.frame(0, 500, 402, 374), children: children)
    }

    /// Another Play services window over the form, which Offsider names and never taps.
    static func otherPlayServicesWindow() -> UINode {
        node(.window, frame: FakeUI.frame(0, 500, 402, 374), package: "com.google.android.gms", children: [
            node(.text, id: "com.google.android.gms:id/title", label: "Choose an account", frame: FakeUI.frame(16, 520, 370, 30), package: "com.google.android.gms"),
            node(.button, id: "com.google.android.gms:id/cancel", label: "Cancel", frame: FakeUI.frame(16, 800, 170, 44), package: "com.google.android.gms"),
        ])
    }

    /// The sign-in form in the playground's window, with `over` drawn on top.
    static func screen(emailValue: String? = nil, passwordValue: String? = nil, submitEnabled: Bool = false, over: UINode? = nil) -> UITree {
        let form = SignInFixture.tree(emailValue: emailValue, passwordValue: passwordValue, submitEnabled: submitEnabled)
        let window = node(.application, frame: FakeUI.frame(0, 0, 402, 874), package: app, children: form.roots.map(inApp))
        return UITree(platform: .android, device: "emulator-5554", roots: [window] + (over.map { [$0] } ?? []))
    }

    /// The fixture's node as the playground's own, with its id as the resource id.
    static func inApp(_ node: UINode) -> UINode {
        var copy = node
        copy.native = .android(AndroidNativeAttributes(resourceId: node.id, package: app))
        copy.children = node.children.map(inApp)
        return copy
    }

    static var bullets: String { String(repeating: String(SecureText.bullet), count: password.count) }

    /// Both ways typing stops because the sheet took or hid the field, each before any text goes out.
    static let focusLost: [FailureReason] = [.noFocusedField, .focusNotConfirmed]

    static func stopped(_ reason: FailureReason) -> CLIError {
        CLIError(errorDescription: "The field did not take the text.", reason: reason)
    }

    func run(_ script: LoginScript) async throws -> LoginReport {
        script.foregrounds = [Self.app]
        let credential = try #require(LoginCredential(username: Self.username, password: Self.password))
        return try await LoginFlow.run(app: Self.app, key: "dev", credential: credential, profile: nil, timeout: 15, services: script.services)
    }

    @Test("--fill declines a sheet over the form before it types, as a sign-in does")
    func fillDeclinesFirst() async throws {
        let script = LoginScript(trees: [
            Self.screen(over: Self.sheet()),
            Self.screen(),
            Self.screen(emailValue: Self.username),
        ])
        script.foregrounds = [Self.app]
        let credential = try #require(LoginCredential(username: Self.username, password: Self.password))
        _ = try await LoginFlow.fill(.identity, app: Self.app, key: "dev", credential: credential, profile: nil, intoID: nil, replace: false, services: script.services)
        #expect(script.declineTaps == [Self.cancel])
        #expect(script.typed == [Self.username])
    }

    @Test("a sheet over the form before typing is declined by its own Cancel alone, then the login types and submits")
    func declinedBeforeTyping() async throws {
        let script = LoginScript(trees: [
            Self.screen(over: Self.sheet()),
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        let report = try await run(script)
        #expect(script.declineTaps == [Self.cancel])
        #expect(script.typed == [Self.username, Self.password])
        #expect(script.tapsBeforeType.first == 1)
        #expect(report.passwordSheet == .declined)
        #expect(report.jsonLine().contains(#""passwordSheet":"declined""#))
        #expect(report.textLine().contains("declined the saved-password sheet"))
    }

    @Test("a sheet whose window stops the first read, as on a test device held to the app, is read behind and declined")
    func declinedBehindRefusedRead() async throws {
        let script = LoginScript(trees: [
            Self.screen(over: Self.sheet()),
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        script.nextReadError = CLIError(errorDescription: "A system window covers the app.", reason: .commandFailed)
        let report = try await run(script)
        #expect(script.declineTaps == [Self.cancel])
        #expect(report.passwordSheet == .declined)
    }

    @Test("a decline the gate made is reported, though the flow saw no sheet")
    func gateDeclineReported() async throws {
        let script = LoginScript(trees: [
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        script.foregrounds = [Self.app]
        let credential = try #require(LoginCredential(username: Self.username, password: Self.password))
        let report = try await LoginFlow.run(app: Self.app, key: "dev", credential: credential, profile: nil, timeout: 15, sheetDeclined: true, services: script.services)
        #expect(report.passwordSheet == .declined)
        #expect(script.declineTaps.isEmpty)
    }

    @Test("a sheet that opens as the field is tapped is declined, and the same text is typed once more", arguments: focusLost)
    func declinedAfterFocus(reason: FailureReason) async throws {
        let script = LoginScript(trees: [
            Self.screen(),
            Self.screen(over: Self.sheet()),
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        script.typeErrors = [Self.stopped(reason)]
        let report = try await run(script)
        #expect(script.declineTaps == [Self.cancel])
        #expect(script.typed == [Self.username, Self.password])
        #expect(report.passwordSheet == .declined)
        #expect(report.submitted)
    }

    @Test("a sheet with no decline control is named with its fix in place of the lost focus, and nothing on it is tapped", arguments: focusLost)
    func notClosable(reason: FailureReason) async throws {
        let script = LoginScript(trees: [Self.screen(), Self.screen(over: Self.sheet(decline: nil))])
        script.typeErrors = [Self.stopped(reason)]
        let stopped = try #require(await #expect(throws: LoginFailure.self) { try await self.run(script) })
        #expect(stopped.reason == .systemPromptInFront)
        #expect(stopped.failureMessage.contains(Self.title))
        #expect(stopped.failureMessage.contains("never picks a saved login"))
        #expect(stopped.ask == "Can you close the \"\(Self.title)\" sheet on \(PersonAsk.devicePlaceholder)?")
        #expect(script.taps.isEmpty)
        #expect(script.typed.isEmpty)
        #expect(script.deviceNotes == 1)
    }

    @Test("a sheet already up with no decline stops the login before anything is typed")
    func notClosableBeforeTyping() async throws {
        let script = LoginScript(trees: [Self.screen(over: Self.sheet(decline: nil))])
        let error = try #require(await #expect(throws: CLIError.self) { try await self.run(script) })
        #expect(error.reason == .systemPromptInFront)
        #expect(error.ask?.contains("Can you close") == true)
        #expect(script.taps.isEmpty)
        #expect(script.typed.isEmpty)
    }

    @Test("a decline that leaves the sheet up says so and stops with the ask")
    func sheetStays() async throws {
        let stuck = Self.screen(over: Self.sheet())
        let script = LoginScript(trees: [stuck, stuck])
        let error = try #require(await #expect(throws: CLIError.self) { try await self.run(script) })
        #expect(error.reason == .systemPromptInFront)
        #expect(error.userFacingDescription.contains("tapped Cancel and the sheet stayed"))
        #expect(script.declineTaps == [Self.cancel])
        #expect(script.typed.isEmpty)
    }

    @Test("another Play services window over the form is named after the focus fails, never tapped", arguments: focusLost)
    func otherPlayServicesNamed(reason: FailureReason) async throws {
        let script = LoginScript(trees: [Self.screen(), Self.screen(over: Self.otherPlayServicesWindow())])
        script.typeErrors = [Self.stopped(reason)]
        let stopped = try #require(await #expect(throws: LoginFailure.self) { try await self.run(script) })
        #expect(stopped.reason == .systemPromptInFront)
        #expect(stopped.failureMessage.contains("Choose an account"))
        #expect(script.taps.isEmpty)
    }

    @Test("on a phone in personal use nothing changes: the sheet is never read or tapped, and the lost focus stands", arguments: focusLost)
    func personalPhoneUnchanged(reason: FailureReason) async throws {
        let script = LoginScript(trees: [Self.screen(over: Self.sheet()), Self.screen(over: Self.sheet())])
        script.declinesPrompts = false
        script.typeErrors = [Self.stopped(reason)]
        let stopped = try #require(await #expect(throws: LoginFailure.self) { try await self.run(script) })
        #expect(stopped.reason == reason)
        #expect(script.typed.isEmpty)
        #expect(script.taps.isEmpty)
        #expect(script.declineTaps.isEmpty)
    }

    @Test("with no sheet the login runs as before, its report naming none")
    func noSheetUnchanged() async throws {
        let script = LoginScript(trees: [
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        let report = try await run(script)
        #expect(script.declineTaps.isEmpty)
        #expect(report.passwordSheet == nil)
        #expect(!report.jsonLine().contains("passwordSheet"))
    }

    @Test("a lost focus with no sheet on screen is the error it was, and nothing is typed again", arguments: focusLost)
    func focusFailureWithoutSheet(reason: FailureReason) async throws {
        let script = LoginScript(trees: [Self.screen(), Self.screen()])
        script.typeErrors = [Self.stopped(reason)]
        let stopped = try #require(await #expect(throws: LoginFailure.self) { try await self.run(script) })
        #expect(stopped.reason == reason)
        #expect(script.taps.isEmpty)
        #expect(script.typed.isEmpty)
    }

    @Test("text that may have reached a field is never typed again, even with the sheet up", arguments: [FailureReason.textNotAccepted, .commandFailed])
    func sentTextNotRepeated(reason: FailureReason) async throws {
        let script = LoginScript(trees: [Self.screen(), Self.screen(over: Self.sheet())])
        script.typeErrors = [Self.stopped(reason)]
        let stopped = try #require(await #expect(throws: LoginFailure.self) { try await self.run(script) })
        #expect(stopped.reason == reason)
        #expect(script.declineTaps.isEmpty)
        #expect(script.typed.isEmpty)
    }

    @Test("with the real focus wait, a sheet that hides the password field is declined, and the password goes out once, into that field")
    func realTypingSendsPasswordOnce() async throws {
        let form = Self.screen(emailValue: Self.username)
        let backend = TypeKeyboardFocusTests.StagedBackend([
            form,
            Self.alone(),
            form,
            Self.focusing("password-field", in: form),
        ])
        backend.beneath = Self.app
        let route = DeviceRouter.Route(backend: backend, device: DeviceID(rawValue: "emulator-5554", platform: .android))
        let services = LoginCommand.services(
            on: route, app: Self.app, logger: OffsiderLogger(), nothingPersonal: true, step: { _, _ in }, ask: { _ in }, recordingLive: { _ in false }
        )
        let field = try #require(form.roots.flatMap { $0.flattened() }.first { $0.id == "password-field" })
        let declined = try await TypeIntoTests.quiet { try await LoginFlow.type(Self.password, into: field, services: services) }

        let tap = RecordingTextInputSession.Call.perform(.tapAt(x: 200.5, y: 338.5))
        #expect(declined)
        #expect(backend.text.calls == [tap, .perform(.tapAt(x: Self.cancel.x, y: Self.cancel.y)), tap, .replaceText(Self.password)])
    }

    /// `tree` with the field `id` holding the focus.
    static func focusing(_ id: String, in tree: UITree) -> UITree {
        func focus(_ node: UINode) -> UINode {
            var copy = node
            if node.id == id { copy.state.focused = true }
            copy.children = node.children.map(focus)
            return copy
        }
        var copy = tree
        copy.roots = tree.roots.map(focus)
        return copy
    }

    // MARK: The reader

    @Test("the sheet is found by Android's own ids: its decline is the no button, its title the header, never a saved login's row")
    func readsTheSheet() throws {
        let found = try #require(SavePrompts.fillDialog(in: Self.screen(over: Self.sheet())))
        #expect(found.kind == .fill)
        #expect(found.declineLabel == "Cancel")
        #expect(found.decline == Self.cancel)
        #expect(found.title == Self.title)
        #expect(found.summary.contains(Self.username) == false)
        #expect(found.ask.contains(Self.username) == false)
    }

    @Test("a header that names the account is redacted in the summary and the ask")
    func headerRedacted() throws {
        var sheet = Self.sheet()
        sheet.children[0].label = "Use the password saved for \(Self.username)?"
        let found = try #require(SavePrompts.fillDialog(in: Self.screen(over: sheet)))
        #expect(found.summary.contains(Self.username) == false)
        #expect(found.ask.contains(Self.username) == false)
    }

    @Test("a button's own text read before the header never becomes the sheet's title")
    func titleIsTheHeader() throws {
        var sheet = Self.sheet()
        sheet.children.insert(Self.node(.text, label: "No thanks", frame: FakeUI.frame(16, 760, 170, 30)), at: 0)
        let found = try #require(SavePrompts.fillDialog(in: Self.screen(over: sheet)))
        #expect(found.title == Self.title)
    }

    // MARK: The sheet a read walked alone

    /// The sheet as a device's read gives it while it holds the focus: its window alone, none of the app's.
    static func alone(_ sheet: UINode? = nil) -> UITree {
        UITree(platform: .android, device: "emulator-5554", roots: [sheet ?? Self.sheet()])
    }

    @Test("a sheet walked alone is declined before typing once the window manager names the app beneath it")
    func declinedWhenWalkedAlone() async throws {
        let script = LoginScript(trees: [
            Self.alone(),
            Self.screen(),
            Self.screen(emailValue: Self.username),
            Self.screen(emailValue: Self.username, passwordValue: Self.bullets, submitEnabled: true),
        ])
        script.appBeneathSheet = Self.app
        let report = try await run(script)
        #expect(script.declineTaps == [Self.cancel])
        #expect(script.typed == [Self.username, Self.password])
        #expect(report.passwordSheet == .declined)
    }

    @Test("a sheet walked alone with no app named beneath it is never tapped")
    func aloneWithoutOwnerUntouched() async throws {
        let script = LoginScript(trees: [Self.alone(), Self.alone()])
        await #expect(throws: (any Error).self) { _ = try await self.run(script) }
        #expect(script.taps.isEmpty)
        #expect(script.typed.isEmpty)
    }

    @Test("a sheet walked alone that is still there after its decline is not taken for closed")
    func aloneStays() async throws {
        let script = LoginScript(trees: [Self.alone(), Self.alone()])
        script.appBeneathSheet = Self.app
        let error = try #require(await #expect(throws: CLIError.self) { try await self.run(script) })
        #expect(error.reason == .systemPromptInFront)
        #expect(error.userFacingDescription.contains("tapped Cancel and the sheet stayed"))
        #expect(script.typed.isEmpty)
    }

    @Test("login proves the app beneath a sheet walked alone from the window manager, only for the app it signs in to, and asks nothing when the read lists the app")
    func loginProvesTheApp() async throws {
        let device = DeviceID(rawValue: "emulator-5554", platform: .android)
        let backend = SheetOwnerBackend(platform: .android, trees: [])
        let route = DeviceRouter.Route(backend: backend, device: device)
        backend.beneath = Self.app
        #expect(await LoginCommand.fillSheet(in: Self.alone(), over: Self.app, on: route)?.decline == Self.cancel)
        #expect(await LoginCommand.fillSheet(in: Self.alone(), over: nil, on: route) != nil)
        #expect(await LoginCommand.fillSheet(in: Self.alone(), over: "com.example.other", on: route) == nil)
        backend.beneath = nil
        #expect(await LoginCommand.fillSheet(in: Self.alone(), over: Self.app, on: route) == nil)
        let reads = backend.focusReads
        #expect(await LoginCommand.fillSheet(in: Self.screen(over: Self.sheet()), over: Self.app, on: route) != nil)
        #expect(await LoginCommand.fillSheet(in: Self.screen(), over: Self.app, on: route) == nil)
        #expect(backend.focusReads == reads)
    }

    /// The gate a sign-in runs on an emulator showing `trees`, the window manager naming `beneath` under a focused system window.
    func gate(_ trees: [UITree], beneath: String?, requiredApp: String? = nil, device: String = "emulator-5554") async throws -> (LoginCommand.Gated?, (any Error)?, SheetOwnerBackend) {
        let store = MemoryLoginCredentialStore()
        try store.save(try #require(LoginCredential(username: Self.username, password: Self.password)), app: Self.app, key: "dev", isDefault: true)
        let backend = SheetOwnerBackend(platform: .android, trees: trees, advanceTreeOnInput: true)
        backend.beneath = beneath
        do {
            let gated = try await LoginCommand.gate(
                on: DeviceRouter.Route(backend: backend, device: DeviceID(rawValue: device, platform: .android)), profile: nil, key: "dev", where: [], waitTurnstile: nil,
                logger: OffsiderLogger(), store: store, requiredApp: requiredApp, step: { _, _ in }, ask: { _ in }, onPrepared: {}, keychainWillRead: { _ in }, keychainDidRead: {},
                recordingLive: { _ in false }
            )
            return (gated, nil, backend)
        } catch {
            return (nil, error, backend)
        }
    }

    @Test("on an emulator the gate declines a sheet its read walked alone, then reads the app beneath, where it named android before")
    func gateDeclinesSheetAlone() async throws {
        let (gated, error, backend) = try await gate([Self.alone(), Self.screen()], beneath: Self.app)
        #expect(error == nil, "\(error.map { "\($0)" } ?? "")")
        #expect(gated?.app == Self.app)
        #expect(gated?.sheetDeclined == true)
        #expect(backend.session.calls == [.perform(.tapAt(x: Self.cancel.x, y: Self.cancel.y))])
    }

    @Test("the gate taps nothing on a sheet over another app than --app, or with no app named beneath it")
    func gateLeavesOtherSheets() async throws {
        let other = try await gate([Self.alone(), Self.screen()], beneath: Self.app, requiredApp: "com.example.other")
        #expect((other.1 as? CLIError)?.reason == .foregroundChanged)
        #expect(other.2.session.calls.isEmpty)
        let unnamed = try await gate([Self.alone(), Self.screen()], beneath: nil)
        #expect(unnamed.1 != nil)
        #expect(unnamed.2.session.calls.isEmpty)
    }

    @Test("no sheet without an app's window beneath it, none from an app's own ids, and no decline that lasts")
    func readerRefuses() throws {
        let alone = Self.alone()
        #expect(SavePrompts.fillDialog(in: alone) == nil)
        #expect(SavePrompts.holdsFillDialog(alone))
        #expect(SavePrompts.fillDialog(in: alone, beneath: Self.app)?.declineLabel == "Cancel")
        let besideAnother = UITree(platform: .android, device: "emulator-5554", roots: [
            Self.node(.application, frame: FakeUI.frame(0, 0, 402, 400), package: "com.example.other", children: [
                Self.node(.button, id: "other", label: "Sign in", frame: FakeUI.frame(16, 100, 200, 44), package: "com.example.other"),
            ]),
            Self.sheet(),
        ])
        #expect(SavePrompts.fillDialog(in: besideAnother, beneath: Self.app) == nil)
        let imitation = Self.node(.window, id: "android:id/autofill_dialog_picker", frame: FakeUI.frame(0, 500, 402, 374), package: Self.app, children: [
            Self.node(.button, id: "android:id/autofill_dialog_no", label: "Cancel", frame: FakeUI.frame(16, 800, 170, 44), package: Self.app),
        ])
        #expect(SavePrompts.fillDialog(in: Self.screen(over: imitation)) == nil)
        #expect(!SavePrompts.holdsFillDialog(Self.alone(imitation)))
        #expect(SavePrompts.fillDialog(in: Self.alone(imitation), beneath: Self.app) == nil)
        let lasting = try #require(SavePrompts.fillDialog(in: Self.screen(over: Self.sheet(decline: "Never"))))
        #expect(lasting.decline == nil)
        #expect(SavePrompts.fillDialog(in: Self.screen()) == nil)
    }
}

/// A scripted Android device whose window manager names `beneath` under a focused system window.
@MainActor
final class SheetOwnerBackend: FakeDeviceBackend, SystemWindowOwnerReading {
    var beneath: String?
    private(set) var focusReads = 0

    func appBeneathSystemWindow(on id: DeviceID) async throws -> String? {
        focusReads += 1
        return beneath
    }
}
