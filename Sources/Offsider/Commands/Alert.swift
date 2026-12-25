import ArgumentParser
import Foundation
import OffsiderCore

struct AlertCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "alert",
        abstract: "Read or answer the permission prompt the system shows for one app.",
        discussion: """
        For the prompt an app raises over itself: Android's runtime permission dialog, or an iOS alert such as \
        “App” Would Like to Send You Notifications. Only on a simulator, an emulator or a test device; on a phone \
        in personal use the prompt is the user's, and nothing is read or sent.

        `show` prints the prompt's text and each button, with the one `accept` and `deny` would pick, and changes \
        nothing. `deny` picks the declining button. `accept` picks the granting button with the narrowest grant that \
        lasts: While using the app on Android, Allow While Using App or Allow on iOS; never a broader grant (All \
        the time, Always Allow, Allow Full Access), a one-time grant or a photo picker. `choose "<label>"` picks \
        the one button with exactly that text. Android buttons are told apart by their ids, so a device language \
        changes nothing; iOS buttons by their English labels (a privacy prompt's ids decide in another language, \
        between two buttons only), and on iOS `accept` and `deny` act only on a privacy prompt or a title shaped \
        like a permission request (“App” Would Like to …, Allow “App” to …): otherwise use `choose`.

        It acts only when the system says the prompt belongs to --app: on Android the app that started the dialog, \
        by name and uid; on an iOS simulator a SpringBoard alert over that app alone, whose title names the app \
        first; on an iPhone or iPad, SpringBoard's alert with that app's process in front beneath it and no other \
        app active, whose title names the app first. Anything else the system drew in front exits 7 \
        (system_prompt_in_front), naming it; no prompt exits 2 (alert_not_shown). A crash dialog, an update prompt \
        and a lock screen are never answered. With no permission prompt up, `show` names a save-password prompt or \
        Android's saved-password sheet over --app and `deny` declines it, by its decline alone (Not Now, Not now, \
        No thanks, the sheet's no button, or Android's own Never), never Save, Continue or a saved login; `accept` \
        refuses one, and so does `choose` unless it names the decline.

        `accept` and `choose` are held to the app's guard rules (offsider.guard.json): a `never` rule refuses, an \
        `ask` rule waits for a person at the Mac, and a rule that makes a screen look-only holds too, since the \
        screen beneath a prompt cannot be read. `deny` always passes. The answer outlives the command: reset it \
        with `offsider permission reset`. In an evidence run each answer is a line in the timeline.

        Examples:
          offsider alert show --app com.example.app --device DEVICE_ID
          offsider alert accept --app com.example.app --device DEVICE_ID
          offsider alert choose "Only this time" --app com.example.app --device emulator-5554
        """
    )

    enum Action: String, CaseIterable {
        case show, accept, deny, choose
    }

    @Argument(help: ArgumentHelp("show, accept, deny or choose.", valueName: "action"))
    var action: String

    @Argument(help: ArgumentHelp("For choose: the exact text of one button.", valueName: "label"))
    var label: String?

    @Option(name: .customLong("app"), help: ArgumentHelp("The app the prompt is for: its bundle ID or Android package (required).", valueName: "id"), transform: AppID.parse)
    var app: String?

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    /// How long an answered prompt may take to leave the screen.
    static let leaveWait: TimeInterval = 4
    /// How long a prompt may take to stop moving after it shows, and how far apart the two reads that must agree are taken.
    /// How long a prompt may take to show before `alert` says none is up.
    static let lateWait: TimeInterval = 0.6
    static let settleWait: TimeInterval = 3
    static let settlePoll: Duration = .milliseconds(200)
    /// How long frames off where the system laid the prompt out may stay the same, with nothing animating, before they count as still: the tree catches up well within it, and one that never lines up with its window must not block every answer.
    static let heldWait: TimeInterval = 1
    /// How long after the answer an app's next prompt may take to show; a prompt gone for less is not yet "none follows".
    static let followWait: TimeInterval = 1
    static let leavePoll: Duration = .milliseconds(250)
    static let androidSystemPackages: Set<String> = ["android", "com.android.systemui"]

    func validate() throws {
        _ = try plan()
    }

    /// What to do with the prompt; nil only reads it.
    func plan() throws -> (app: String, choice: AppPrompt.Choice?) {
        guard let action = Action(rawValue: action.trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw ValidationError("Unknown action '\(self.action)'. Use show, accept, deny or choose.")
        }
        guard let app else {
            throw ValidationError("alert \(action.rawValue) needs --app with the bundle ID or package of the app the prompt is for; Offsider never answers whatever is in front.")
        }
        if action != .choose, label != nil { throw ValidationError("Only choose takes a button's text; alert \(action.rawValue) takes none.") }
        switch action {
        case .show: return (app, nil)
        case .accept: return (app, .accept)
        case .deny: return (app, .deny)
        case .choose:
            guard let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError("alert choose needs the exact text of one button, as `offsider alert show` prints it.")
            }
            return (app, .label(label))
        }
    }

    func run() async throws {
        let (app, choice) = try plan()
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        // `show` only reads: an Android tree read locks the device, as `wait` does; an iOS read never does.
        let locking = choice != nil || DeviceIDClassifier.classify(deviceOption.id).platform == .android
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog, locking: locking)
        try await Self.requireDevice(route)
        let console = Console.current
        let outcome = try await console.progress(choice == nil ? "Reading the prompt" : "Answering the prompt") {
            try await watchdog.guardingTreeStart(on: route)
            return try await Self.perform(choice, app: app, on: route, watchdog: watchdog)
        }
        let device = route.device
        let text = json ? outcome.jsonLine(device: device) : outcome.textLines.joined(separator: "\n")
        var notices: [Notice] = []
        if outcome.savePrompt {
            if let chosen = outcome.chosen, SavePrompts.isLasting(chosen.label) {
                notices.append(.note("Stays after this command", agent: "Never stays after this command: the device's autofill service stops offering to save passwords for \(app) until it is cleared in that service's settings.", mark: .keep))
            }
        } else if outcome.chosen != nil, device.isPhysicalIOSDevice {
            // `permission` cannot change an iPhone's privacy settings, and a reinstall resets only this app's.
            notices.append(.note("Stays after this command", agent: "The answer stays after this command; change it in Settings on the device, or reinstall \(app) to make it ask again.", mark: .keep))
        } else if outcome.chosen != nil {
            let service = device.isPhysicalAndroidDevice ? "<service>" : "all"
            let undo = "offsider permission reset \(service) --app \(app) --device \(device.rawValue)"
            notices.append(DevicePersonView.lasting("Stays after this command", undo: undo, label: "Reset", agent: "The answer stays after this command; `\(undo)` makes the app ask again."))
        }
        DevicePersonView.emit(text, json: json, person: Self.personBlocks(outcome), notices: notices, console: console)
    }

    /// A simulator, an emulator or a test device a person chose; a phone in personal use is refused before anything is read.
    @MainActor
    static func requireDevice(_ route: DeviceRouter.Route, gate: DevicePolicyGate = .current) throws {
        guard let allowance = route.allowance else { return }
        let device = route.device.rawValue
        let policy = gate.policy()
        guard policy.drivesWhole(allowance) else {
            if let off = policy.testDeviceOff(allowance) {
                throw CLIError(
                    errorDescription: "\(device) is a test device, but \(off), so Offsider read and sent nothing. The prompt is the user's to answer; ask the administrator of this Mac to change it.",
                    reason: .personRequired, ask: "Can you answer the prompt on \(PersonAsk.devicePlaceholder)?"
                )
            }
            throw CLIError(
                errorDescription: "\(device) is in personal use, not a test device, and Offsider answers a system prompt only on a simulator, an emulator or a test device, so it read and sent nothing. The prompt is the user's to answer.",
                reason: .personRequired, ask: "Can you answer the prompt on \(PersonAsk.devicePlaceholder)?"
            )
        }
        guard route.backend is any AppPromptReading else {
            let read = "offsider describe-ui --summary --device \(device)"
            throw CLIError(
                errorDescription: "alert does not reach \(device). On this test device, read the prompt with `\(read)` and answer it with `offsider tap --label <button> --device \(device)`.",
                reason: .notSupported, hint: read
            )
        }
    }

    /// Reads the prompt for `app`, and with a `choice` answers it: guard first, then one more look at what is in front, then the tap.
    @MainActor
    static func perform(_ choice: AppPrompt.Choice?, app: String, on route: DeviceRouter.Route, watchdog: DeviceWatchdog = DeviceWatchdog(), clock: PollClock = .live) async throws -> AlertReport {
        let device = route.device
        guard let backend = route.backend as? any AppPromptReading else {
            throw CLIError(errorDescription: "alert is not available for \(device.rawValue).", reason: .notSupported)
        }
        try await route.backend.prepare()
        var read: (prompt: AppPrompt, tree: UITree)
        do {
            read = try await firstRead(app, on: backend, device: device, watchdog: watchdog, clock: clock)
            guard let choice else { return AlertReport(prompt: read.prompt) }
            read = try await settled(read, choice: choice, on: backend, device: device, watchdog: watchdog, clock: clock)
        } catch let refusal as AppPromptRefusal {
            if let answered = try await answerSavePrompt(choice, after: refusal, app: app, on: route, watchdog: watchdog, clock: clock) { return answered }
            throw failure(refusal, app: app, device: device)
        }
        guard let choice else { return AlertReport(prompt: read.prompt) }
        let button = try Self.button(choice, in: read.prompt, device: device)
        guard read.prompt.frame.contains(button.frame.center) else {
            throw CLIError(
                errorDescription: "The button \(TerminalText.quoted(SelectorText.truncated(button.label, limit: 80))) is not wholly inside the prompt on \(device.rawValue), as on a prompt that scrolls, so a tap could miss it and nothing was sent. Turn the device upright, or answer it by hand.",
                reason: .targetOffScreen
            )
        }
        let recorder = EvidenceRecorder.current
        let token = try recorder.begin(device: device, kind: "alert")
        recorder.update(token) { $0.prompt = SelectorText.truncated(read.prompt.title, limit: 200) }
        if choice != .deny {
            try await AppGuard.check(answering: read.prompt, with: button, in: read.tree, device: device)
        }
        if let answering = backend as? any AppPromptAnswering {
            // The answer checks the prompt again in the same step as the tap.
            defer { DeviceActivityLedger.current.recordInput(on: device) }
            try await DispatchTracker.current.sending { try await answering.answer(read.prompt, with: button, on: device) }
        } else {
            let point = try await watchdog.inputPoints([(x: button.frame.center.x, y: button.frame.center.y)], tree: read.tree, backend: route.backend, device: device)[0]
            guard try await watchdog.guardingInputRead(of: device, { try await backend.stillInFront(read.prompt, on: device) }) else {
                throw CLIError(
                    errorDescription: "The prompt for \(app) left or changed on \(device.rawValue) before Offsider answered it, so nothing was sent. Run `offsider alert show --app \(app) --device \(device.rawValue)` to see what is there now.",
                    reason: .foregroundChanged, hint: "offsider alert show --app \(app) --device \(device.rawValue)"
                )
            }
            try await route.backend.performTracked(.tapAt(x: point.x, y: point.y), on: device)
        }
        recorder.update(token) { $0.button = SelectorText.truncated(button.label, limit: 80) }
        let next = try await Self.afterAnswer(read.prompt, on: backend, device: device, watchdog: watchdog, clock: clock)
        return AlertReport(prompt: read.prompt, action: choice.word, chosen: button, next: next)
    }

    /// With no permission prompt for `app` up, a save-password prompt or saved-password sheet over it: `show` names it, `deny` and a `choose` of its decline decline it, and the rest refuse, as Offsider only ever declines one. Nil when none is over the app, or the read for it fails.
    @MainActor
    static func answerSavePrompt(_ choice: AppPrompt.Choice?, after refusal: AppPromptRefusal, app: String, on route: DeviceRouter.Route, watchdog: DeviceWatchdog, clock: PollClock) async throws -> AlertReport? {
        if choice == .deny { return try await declineSavePrompt(app: app, on: route, watchdog: watchdog, clock: clock) }
        if case .unreadable = refusal { return nil }
        let read: (prompt: SavePrompt, tree: UITree)?
        do {
            read = try await savePrompt(over: app, on: route, watchdog: watchdog)
        } catch let error where error is CancellationError {
            throw error
        } catch {
            return nil
        }
        guard let found = read else { return nil }
        let shown = shownPrompt(found.prompt, tree: found.tree, app: app, device: route.device)
        guard let choice else { return AlertReport(prompt: shown, savePrompt: true) }
        if case .label = choice, (try? shown.button(for: choice))?.role == .deny {
            return try await declineSavePrompt(app: app, on: route, watchdog: watchdog, clock: clock)
        }
        let device = route.device.rawValue
        let never = found.prompt.kind == .fill ? "Continue or a saved login" : "Save"
        let deny = "offsider alert deny --app \(app) --device \(device)"
        let way = found.prompt.decline == nil ? "It has no decline control Offsider can tap." : "Decline it with `\(deny)`."
        throw CLIError(
            errorDescription: "\(InputPersonView.sentence(found.prompt.summary)) is over \(app) on \(device), not a permission prompt. Offsider only ever declines it, never \(never), so nothing was sent. \(way)",
            reason: .systemPromptInFront, hint: found.prompt.decline == nil ? nil : deny, ask: found.prompt.ask, asksPerson: found.prompt.decline == nil
        )
    }

    /// A save-password prompt as `alert` prints it: its title and its decline alone, never Save, Continue or a saved login.
    static func shownPrompt(_ found: SavePrompt, tree: UITree, app: String, device: DeviceID) -> AppPrompt {
        let title = found.title ?? (found.kind == .fill ? "Saved password" : "Save password")
        let buttons = found.decline.map { point in
            [AppPrompt.Button(label: found.declineLabel ?? "its decline control", role: .deny, frame: found.declineFrame ?? UIFrame(x: point.x, y: point.y, width: 0, height: 0))]
        } ?? []
        return AppPrompt(app: app, title: title, buttons: buttons, frame: tree.viewport ?? buttons.first?.frame ?? UIFrame(x: 0, y: 0, width: 0, height: 0), source: device.platform == .android ? "android" : nil)
    }

    @MainActor
    static func declineSavePrompt(app: String, on route: DeviceRouter.Route, watchdog: DeviceWatchdog, clock: PollClock) async throws -> AlertReport? {
        let device = route.device
        guard let found = try await savePrompt(over: app, on: route, watchdog: watchdog) else { return nil }
        let named = InputPersonView.sentence(found.prompt.summary)
        guard let point = found.prompt.decline else {
            let never = found.prompt.kind == .fill ? "never picks a saved login" : "never taps Save"
            throw CLIError(
                errorDescription: "\(named) is over \(app) on \(device.rawValue), and Offsider found no decline control on it, and \(never). Nothing was sent.",
                reason: .systemPromptInFront, ask: found.prompt.ask
            )
        }
        let label = found.prompt.declineLabel ?? "its decline control"
        let prompt = shownPrompt(found.prompt, tree: found.tree, app: app, device: device)
        let title = prompt.title
        let button = prompt.buttons[0]
        let recorder = EvidenceRecorder.current
        let token = try recorder.begin(device: device, kind: "alert")
        recorder.update(token) { $0.prompt = SelectorText.truncated(title, limit: 200) }
        let show = "offsider describe-ui --summary --device \(device.rawValue)"
        var latest = found
        let started = clock.now()
        while true {
            try await clock.sleep(settlePoll)
            guard let again = try await savePrompt(over: app, on: route, watchdog: watchdog), again.prompt.kind == found.prompt.kind, again.prompt.title == found.prompt.title,
                  again.prompt.declineLabel == found.prompt.declineLabel, again.prompt.decline != nil else {
                throw CLIError(
                    errorDescription: "\(named) over \(app) left or changed on \(device.rawValue) before Offsider declined it, so nothing was sent. Run `\(show)` to see what is there now.",
                    reason: .foregroundChanged, hint: show
                )
            }
            if again.prompt == latest.prompt { latest = again; break }
            latest = again
            guard clock.now() - started < settleWait else {
                throw CLIError(
                    errorDescription: "\(named) over \(app) on \(device.rawValue) was still moving after \(WaitLoop.seconds(settleWait)), so nothing was sent. Run alert deny again once it is still.",
                    reason: .screenNotIdle
                )
            }
        }
        let target = latest.prompt.decline ?? point
        let physical = try await watchdog.inputPoints([(x: target.x, y: target.y)], tree: latest.tree, backend: route.backend, device: device)[0]
        try await route.backend.performTracked(.tapAt(x: physical.x, y: physical.y), on: device)
        recorder.update(token) { $0.button = SelectorText.truncated(label, limit: 80) }
        let tapped = clock.now()
        repeat {
            try await clock.sleep(leavePoll)
            do {
                let gone = found.prompt.kind == .fill
                    ? !SavePrompts.holdsFillDialog(try await watchdog.guardingRead(of: device) { try await route.backend.accessibilityTree(for: device) })
                    : try await savePrompt(over: app, on: route, watchdog: watchdog) == nil
                if gone {
                    return AlertReport(prompt: prompt, action: AppPrompt.Choice.deny.word, chosen: button, savePrompt: true)
                }
            } catch let error where error is CancellationError {
                throw error
            } catch {}
        } while clock.now() - tapped < leaveWait
        throw CLIError(
            errorDescription: "Offsider tapped \(TerminalText.quoted(label)), but \(found.prompt.summary) over \(app) is still on \(device.rawValue) after \(WaitLoop.seconds(leaveWait)). Check it with `\(show)`.",
            reason: .notVerified, hint: show
        )
    }

    /// A save-password prompt or saved-password sheet over `app`, which must have an element on screen beneath it, or for Android's sheet holding the focus be the app the window manager names beneath it; Android's own save dialog may offer its lasting Never here, as `deny` runs only where no person's saved passwords are at stake.
    @MainActor
    static func savePrompt(over app: String, on route: DeviceRouter.Route, watchdog: DeviceWatchdog) async throws -> (prompt: SavePrompt, tree: UITree)? {
        let tree = try await watchdog.guardingRead(of: route.device) { try await route.backend.accessibilityTree(for: route.device) }
        if route.device.platform == .android, SavePrompts.holdsFillDialog(tree), AppGuard.appsOnScreen(tree)?.contains(app) != true {
            // The sheet holds the focus, so the read walked it alone: the window manager names the app beneath it.
            guard let reader = route.backend as? any SystemWindowOwnerReading,
                  try await watchdog.guardingRead(of: route.device, { try await reader.appBeneathSystemWindow(on: route.device) }) == app,
                  let sheet = SavePrompts.fillDialog(in: tree, beneath: app) else { return nil }
            return (sheet, tree)
        }
        guard let present = AppGuard.appsOnScreen(tree), present.contains(app) else { return nil }
        let found = route.device.platform == .android
            ? SavePrompts.android(in: tree, app: app, lastingDecline: true) ?? SavePrompts.fillDialog(in: tree)
            : await LoginCommand.savePrompt(in: tree, app: app, on: route)
        guard let found, found.savesPassword else { return nil }
        if route.device.platform == .android, !appsBeside(app, in: tree, prompt: found).isEmpty { return nil }
        return (found, tree)
    }

    /// Android packages on screen besides `app`, as in split screen: System UI, the keyboard and the prompt's own window aside.
    static func appsBeside(_ app: String, in tree: UITree, prompt: SavePrompt) -> Set<String> {
        let all = tree.roots.flatMap { $0.flattened() }
        let keyboards = Set(all.filter { $0.role == .keyboard }.flatMap { $0.flattened() }.compactMap(androidPackage))
        var apps: Set<String> = []
        for root in tree.roots {
            let nodes = root.flattened()
            let holdsPrompt = nodes.contains { node in
                (prompt.declineFrame != nil && node.frame == prompt.declineFrame) || (prompt.title != nil && node.normalizedLabel == prompt.title)
                    || (prompt.kind == .fill && SavePrompts.isFillDialogNode(node))
            }
            if !holdsPrompt { apps.formUnion(nodes.compactMap(androidPackage)) }
        }
        return apps.subtracting(androidSystemPackages).subtracting(keyboards).subtracting([app])
    }

    private static func androidPackage(_ node: UINode) -> String? {
        guard case .android(let attributes) = node.native, let package = attributes.package, !package.isEmpty else { return nil }
        return package
    }

    /// The prompt, read once more after `lateWait` when none was up or no app was listed beneath it: either can take a moment to show, as on a screen just woken.
    @MainActor
    static func firstRead(_ app: String, on backend: any AppPromptReading, device: DeviceID, watchdog: DeviceWatchdog, clock: PollClock) async throws -> (prompt: AppPrompt, tree: UITree) {
        do {
            return try await watchdog.guardingRead(of: device, extra: DeviceClaims.current.longestWait) { try await backend.appPrompt(for: app, on: device) }
        } catch let refusal as AppPromptRefusal where refusal.mayPass {
            try await clock.sleep(.milliseconds(Int(lateWait * 1000)))
            return try await watchdog.guardingRead(of: device) { try await backend.appPrompt(for: app, on: device) }
        }
    }

    /// A prompt slides in, and a button read mid-slide is one row off: answers only a prompt that two reads `settlePoll` apart give the same text and frames, both still, within `settleWait`. Frames merely off their layout count as still once unchanged for `heldWait`; an animation in flight never does, however long it holds them.
    @MainActor
    static func settled(
        _ first: (prompt: AppPrompt, tree: UITree), choice: AppPrompt.Choice, on backend: any AppPromptReading, device: DeviceID, watchdog: DeviceWatchdog, clock: PollClock
    ) async throws -> (prompt: AppPrompt, tree: UITree) {
        var read = first
        let started = clock.now()
        var unchangedSince = started
        while true {
            try await clock.sleep(settlePoll)
            let again: (prompt: AppPrompt, tree: UITree)
            do {
                again = try await watchdog.guardingRead(of: device) { try await backend.appPrompt(for: first.prompt.app, on: device) }
            } catch AppPromptRefusal.nothingBeneath where clock.now() - started < settleWait {
                unchangedSince = clock.now()
                continue
            }
            var held = again.prompt
            held.motion = read.prompt.motion
            if held != read.prompt || again.prompt.motion == .animating {
                unchangedSince = clock.now()
            } else if again.prompt.motion == .still && read.prompt.motion == .still || clock.now() - unchangedSince >= heldWait {
                return again
            }
            read = again
            guard clock.now() - started < settleWait else { break }
        }
        var label = ""
        if case .label(let text) = choice { label = " " + DeviceLeaseRules.shellQuoted(text) }
        let retry = "offsider alert \(choice.word)\(label) --app \(first.prompt.app) --device \(device.rawValue)"
        throw CLIError(
            errorDescription: "The prompt for \(first.prompt.app) on \(device.rawValue) was still moving after \(WaitLoop.seconds(settleWait)), so a tap could land on the wrong button and nothing was sent. Run `\(retry)` again once it is still.",
            reason: .screenNotIdle, hint: retry
        )
    }

    /// Watches the screen on a clock, never by counting reads: the next prompt when the app asks again, nil once the prompt has gone and `followWait` has passed, exit 5 when it never leaves.
    @MainActor
    static func afterAnswer(_ answered: AppPrompt, on backend: any AppPromptReading, device: DeviceID, watchdog: DeviceWatchdog = DeviceWatchdog(), clock: PollClock) async throws -> AppPrompt? {
        let tapped = clock.now()
        var gone = false
        while true {
            try await clock.sleep(leavePoll)
            do {
                let now = try await watchdog.guardingRead(of: device) { try await backend.appPrompt(for: answered.app, on: device).prompt }
                if now.token != answered.token || now.title != answered.title || now.buttons.map(\.label) != answered.buttons.map(\.label) { return now }
                gone = false
            } catch AppPromptRefusal.nothingBeneath(let alert) {
                gone = alert != AppPrompt.shown(title: answered.title)
            } catch is AppPromptRefusal {
                gone = true
            } catch let error where error is CancellationError {
                throw error
            } catch {
                // A read that fails while the prompt animates away says nothing yet; the answer was sent, so keep looking.
            }
            let waited = clock.now() - tapped
            if gone, waited >= followWait { return nil }
            guard waited < leaveWait else { break }
        }
        if gone { return nil }
        let show = "offsider alert show --app \(answered.app) --device \(device.rawValue)"
        throw CLIError(
            errorDescription: "Offsider tapped the button, but the prompt for \(answered.app) is still on \(device.rawValue) after \(WaitLoop.seconds(leaveWait)). Check it with `\(show)`.",
            reason: .notVerified, hint: show
        )
    }

    static func button(_ choice: AppPrompt.Choice, in prompt: AppPrompt, device: DeviceID) throws -> AppPrompt.Button {
        do {
            return try prompt.button(for: choice)
        } catch let failure as AppPrompt.ChoiceFailure {
            let candidates = prompt.buttons.map { FailureCandidate(id: nil, label: $0.label, role: "button", frame: $0.frame, onScreen: true) }
            let listed = prompt.buttons.map { TerminalText.quoted(SelectorText.truncated($0.label, limit: 80)) }.joined(separator: ", ")
            let choose = "offsider alert choose \"<label>\" --app \(prompt.app) --device \(device.rawValue)"
            switch failure {
            case .noButton(let wanted):
                let what = wanted == .accept ? "grants the narrowest lasting access" : "declines"
                throw CLIError(
                    errorDescription: "Offsider cannot tell which button of this prompt \(what), so it sent nothing. Its buttons are \(listed): pick one with `\(choose)`.",
                    reason: .selectorAmbiguous, hint: choose, candidates: candidates
                )
            case .unknownLabel(let text):
                throw CLIError(
                    errorDescription: "The prompt has no button with the text \(TerminalText.quoted(SelectorText.truncated(text, limit: 80))), so nothing was sent. Its buttons are \(listed).",
                    reason: .selectorNotFound, hint: choose, candidates: candidates
                )
            case .ambiguousLabel(let text):
                throw CLIError(
                    errorDescription: "The prompt has more than one button with the text \(TerminalText.quoted(SelectorText.truncated(text, limit: 80))), so nothing was sent.",
                    reason: .selectorAmbiguous, candidates: candidates
                )
            }
        }
    }

    /// Names what is in front in place of a prompt `alert` may read; nothing was sent.
    static func failure(_ refusal: AppPromptRefusal, app: String, device: DeviceID) -> CLIError {
        let on = "on \(device.rawValue)"
        switch refusal {
        case .notShown(let front):
            let what = front.map { $0 == app ? ": \(app) itself is in front" : ": \(TerminalText.bareOrQuoted($0)) is in front" } ?? ""
            return CLIError(errorDescription: "No permission prompt for \(app) is in front \(on)\(what). Nothing was sent.", reason: .alertNotShown)
        case .otherApp(let requester, let why):
            let hint = requester.flatMap { (try? ExpoDevClient.validate(appID: $0)).map { "offsider alert show --app \($0) --device \(device.rawValue)" } }
            return CLIError(
                errorDescription: "A permission prompt is in front \(on), but \(TerminalText.line(why, cap: 200)), so Offsider cannot say it is \(app)'s and left it. Nothing was sent.",
                reason: .systemPromptInFront, hint: hint
            )
        case .nothingBeneath(let alert):
            return failure(.otherApp(requester: nil, why: "no app is beneath the alert \(alert)"), app: app, device: device)
        case .notPermission(let what):
            return CLIError(
                errorDescription: "What is in front \(on) is \(TerminalText.line(what, cap: 200)), not a permission prompt \(app) raised, and alert answers only those. Nothing was sent.",
                reason: .systemPromptInFront
            )
        case .unreadable(let why):
            let read = "offsider describe-ui --summary --device \(device.rawValue)"
            return CLIError(
                errorDescription: "A permission prompt for \(app) is in front \(on), but Offsider does not know its layout (\(TerminalText.line(why, cap: 200))), so it names no button and sent nothing. Read it with `\(read)`.",
                reason: .notSupported, hint: read
            )
        }
    }

    static func personBlocks(_ outcome: AlertReport) -> [Block] {
        let buttons: (AppPrompt) -> [Field] = { prompt in
            prompt.buttons.map { Field($0.role == .other ? "Button" : InputPersonView.sentence($0.role.rawValue), Table.Cell($0.label, untrusted: true)) }
        }
        guard let chosen = outcome.chosen else {
            return [.fields([Field(outcome.savePrompt ? "Password prompt" : "Prompt", Table.Cell(outcome.prompt.title, untrusted: true, tag: outcome.prompt.app))] + buttons(outcome.prompt))]
        }
        var blocks: [Block] = [.outcome(.done("Answered the prompt", aside: outcome.prompt.app, details: [
            TerminalText.line(outcome.prompt.title, cap: 200), "Chose \(TerminalText.quoted(TerminalText.line(chosen.label, cap: 80)))",
        ]))]
        if let next = outcome.next {
            blocks.append(.fields([Field("Next prompt", Table.Cell(next.title, untrusted: true))] + buttons(next)))
        }
        return blocks
    }
}
