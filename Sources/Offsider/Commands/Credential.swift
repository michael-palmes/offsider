import ArgumentParser
import Darwin
import Foundation
import OffsiderCore

struct CredentialCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "credential",
        abstract: "Add, describe, check or remove a test username and password for your apps, and track who is signed in.",
        discussion: """
        Passwords stay in your login Keychain, never in a file, an argument or the output. `add` (also `set`) on a terminal \
        asks which apps, the username and the password once, and saves the login for each app, so an iOS bundle id and an \
        Android package take one step. `--password-only` saves only the password, for test accounts that each sign \
        up with their own email; `login --identity` then names the account. Details: `offsider guide login`.
        Examples:
          offsider credential add
          offsider credential add --app com.example.app --app com.example.android
          offsider credential add qa --password-only --app com.example.app
          offsider credential status --app com.example.app
          offsider credential describe dev --tag role=admin --app com.example.app
          offsider credential remove dev --app com.example.app
          offsider credential join --device DEVICE_ID
          offsider credential signed-out --device DEVICE_ID
        """
    )

    enum Action: String, CaseIterable {
        /// `add` on the command line; reports say `set`.
        case set
        case status
        case describe
        case remove
        case join
        case signedOut = "signed-out"
    }

    @Argument(help: ArgumentHelp("add (or set), status, describe, remove, join or signed-out.", valueName: "action"))
    var action: String

    @Argument(help: ArgumentHelp("The saved login's name, such as dev, or default for the one saved without a name. Omit it to use the default login. join and signed-out do not take one.", valueName: "name"))
    var key: String?

    @Flag(name: .customLong("stdin"), help: "With add: read the username, then the password, from two lines of standard input; with --password-only, the password alone on one line.")
    var stdin = false

    @Flag(name: .customLong("password-only"), help: "With add: save only the password, for test accounts that each sign up with their own email and share it. login then takes --identity.")
    var passwordOnly = false

    @Flag(name: .customLong("update"), help: "With add: replace the default login, or the named one, instead of adding a login.")
    var update = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout, one per app for add with several. It never includes the password.")
    var json = false

    @Option(name: .customLong("app"), help: ArgumentHelp("The bundle id or package, when that app is not in front. With add, repeat it to save one login for each app, such as the iOS and Android builds. For join: which saved app to share with.", valueName: "id"))
    var apps: [String] = []

    /// The one app every action but `add` takes.
    var app: String? { apps.first }

    @Option(name: .customLong("about"), help: ArgumentHelp("With add or describe: what the login can do, and when to use it. \(CredentialCommand.noteLimit) \"\" clears it.", valueName: "text"))
    var about: String?

    @Option(name: .customLong("avoid"), help: ArgumentHelp("With add or describe: tests the login must not be used for. \(CredentialCommand.noteLimit) \"\" clears it.", valueName: "text"))
    var avoid: String?

    @Option(name: .customLong("state"), help: ArgumentHelp("With add or describe: what the account holds now, such as 3 items in the cart. \(CredentialCommand.noteLimit) \"\" clears it.", valueName: "text"))
    var state: String?

    /// The rule `LoginContext.noteProblem` enforces on each note, as the help says it.
    static let noteLimit = "One line, at most \(LoginContext.noteCharacters) characters, no email address."

    @Option(name: .customLong("tag"), help: ArgumentHelp("With add or describe: add a tag, a word or key=value such as role=admin. Repeatable.", valueName: "tag"))
    var tags: [String] = []

    @Option(name: .customLong("untag"), help: ArgumentHelp("With add or describe: remove a tag. Repeatable.", valueName: "tag"))
    var untags: [String] = []

    @Flag(name: .customLong("clear-tags"), help: "With add or describe: remove every tag before --tag adds any.")
    var clearTags = false

    @Option(name: .customLong("where"), help: ArgumentHelp("With status: show the one saved login with this tag, as login --where would choose it. Repeatable. Not with a name.", valueName: "tag"))
    var filters: [String] = []

    @Option(name: .customLong("devices"), help: ArgumentHelp("With add or describe: virtual (simulators and emulators, the default) or any (also allowed physical phones; needs a person).", valueName: "scope"))
    var devices: LoginDeviceScope?

    @Flag(name: .customLong("confirm"), inversion: .prefixedNo, help: "With add or describe: --confirm makes login ask for Touch ID or your password first on a phone or tablet that is not a test device; --no-confirm (needs a person) stops asking.")
    var confirm: Bool?

    @Flag(name: .customLong("confirm-always"), help: "With add or describe: login asks for Touch ID or your password before every sign-in, on simulators, emulators and test devices too. Turns on --confirm.")
    var confirmAlwaysOn = false

    @Flag(name: .customLong("no-confirm-always"), help: "With add or describe (needs a person): back to plain --confirm, so simulators, emulators and test devices sign in without asking.")
    var confirmAlwaysOff = false

    /// `--confirm-always` or `--no-confirm-always`; nil with neither. Two flags, so passing both is refused rather than the last one winning.
    var confirmAlways: Bool? {
        confirmAlwaysOn ? true : confirmAlwaysOff ? false : nil
    }

    @Flag(name: .customLong("web-login"), inversion: .prefixedNo, help: "With add or describe: --web-login (needs a person) lets login type into a web view, with webLogin in offsider.login.json; --no-web-login stops it.")
    var webLogin: Bool?

    @OptionGroup
    var device: CredentialDeviceOption

    func validate() throws {
        let parsed = try parsedAction()
        if stdin, parsed != .set { throw ValidationError("--stdin goes with add, not \(parsed.rawValue).") }
        if update, parsed != .set { throw ValidationError("--update goes with add, not \(parsed.rawValue).") }
        if passwordOnly, parsed != .set { throw ValidationError("--password-only goes with add, not \(parsed.rawValue).") }
        if let flag = (contextFlags + settingsFlags).first, parsed != .set, parsed != .describe {
            throw ValidationError("\(flag) goes with add or describe, not \(parsed.rawValue).")
        }
        if let clash = confirmClash {
            throw ValidationError("\(clash.0) and \(clash.1) contradict each other: pass one.")
        }
        if parsed == .describe, contextFlags.isEmpty, settingsFlags.isEmpty {
            throw ValidationError(
                "describe needs at least one of --about, --avoid, --state, --tag, --untag, --clear-tags, --devices, --confirm, --no-confirm, --confirm-always, --no-confirm-always, --web-login or --no-web-login."
            )
        }
        _ = try contextEdit()
        if !filters.isEmpty, parsed != .status { throw ValidationError("--where goes with status or login, not credential \(parsed.rawValue).") }
        _ = try LoginCommand.whereTags(filters, named: key != nil)
        if let key {
            guard parsed != .join, parsed != .signedOut else { throw ValidationError("\(parsed.rawValue) does not take a name.") }
            guard Self.storedKey(key) != nil else { throw ValidationError(Self.keyMessage) }
        }
        if apps.contains(where: { Self.appID($0) == nil }) {
            throw ValidationError("--app must be a bundle id or package, such as com.example.app.")
        }
        if apps.count > 1 {
            guard parsed == .set else { throw ValidationError("Only add takes --app more than once; \(parsed.rawValue) takes one app.") }
            guard Set(apps.compactMap(Self.appID)).count == apps.count else { throw ValidationError("--app names the same app twice.") }
        }
        if parsed == .join || parsed == .signedOut {
            if device.resolved == nil { throw ValidationError(DeviceDefault.missingMessage) }
        } else if app == nil, device.resolved == nil, !(parsed == .set && picksApps) {
            throw ValidationError(DeviceDefault.missingMessage)
        }
    }

    func run() async throws {
        let parsed = try parsedAction()
        if Self.savesLogin.contains(parsed) { try CLIError.requireManaged(.allowSavedLogins, outcome: "Nothing was saved.") }
        let key = key.map { Self.storedKey($0) ?? $0 }
        let store = KeychainLoginCredentialStore()
        let console = Console.current
        let styled = json || console.out.profile != .person ? nil : TerminalOutput(style: console.out.canvas.style, device: suggestedDevice)
        if parsed == .join {
            try PersonPresence.requireTerminal(instead: "Ask the user to run `offsider credential join \(suggestedDevice)` in their own terminal.")
            let foreground = try await finding { try await resolveForeground() }
            console.data(try await Self.join(
                foreground: foreground, platform: platform, requested: app.flatMap(Self.appID), json: json, styled: styled, store: store,
                chooseApp: Self.chooseApp, confirmLink: Self.confirmLink
            ) + "\n")
            return
        }
        let deviceID = device.resolved?.id
        let settings = settingsEdit
        if !settings.loosening.isEmpty {
            try PersonPresence.requireTerminal(instead: "Ask the user to run `offsider credential \(parsed == .set ? "add" : parsed.rawValue)` with these flags in their own terminal.")
        }
        if parsed == .set, apps.count > 1 || (app == nil && device.resolved == nil) {
            try await addMany(key: key, settings: settings, store: store, styled: styled)
            return
        }
        let app = try await finding { try await resolveApp() }
        let edit = try contextEdit()
        let filter = try LoginCommand.whereTags(filters, named: key != nil)
        if !settings.loosening.isEmpty {
            let name = key.map(LoginCredential.displayKey) ?? "default"
            try await PersonPresence.confirm(reason: "let the saved login \(name) for \(app) \(settings.loosening.joined(separator: " and "))")
        }
        let confirmed = !settings.loosening.isEmpty
        guard parsed == .set, !stdin, isatty(STDIN_FILENO) != 0 else {
            let read = stdin ? { try Self.readFromStandardInput(passwordOnly: passwordOnly) } : { throw Self.needsTerminal(passwordOnly: passwordOnly) }
            // A person's spinner asks for the prompt in place of the agent's line.
            let notice = DispatchWorkItem {
                if console.err.animates, console.err.profile == .person {
                    console.relabel(Self.keychainWriteLabel)
                } else {
                    console.data(Self.keychainWriteNotice, to: .err)
                }
            }
            let installed = parsed == .status ? await Self.firstInstalled(app: app, deviceID: deviceID, tracker: .live(), store: store) : nil
            let perform = {
                try Self.perform(
                    parsed, app: app, key: key, update: update, edit: edit, settings: settings, personConfirmed: confirmed, where: filter, json: json, styled: styled,
                    store: store, tracker: .live(), deviceID: deviceID, firstInstalled: installed,
                    keychainWillWrite: { DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: notice) },
                    keychainDidWrite: { notice.cancel() },
                    warn: { console.line(Self.warning, person: .warning(Self.personWarning)) },
                    readCredential: read
                )
            }
            // set reads the login from standard input, which a person may be typing, so no spinner draws over it.
            let text = try await parsed == .set ? perform() : console.progress(Self.progressLabel(parsed)) { try perform() }
            console.data(text + "\n")
            return
        }
        console.data(try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingSaved) { prompt in
            prompt.lines(CredentialScreen.header(app: app, key: key, width: prompt.width, style: prompt.style))
            let questions = TerminalCredentialQuestions(prompt: prompt, passwordOnly: passwordOnly)
            return try Self.perform(
                .set, app: app, key: key, update: update, edit: edit, settings: settings, personConfirmed: confirmed, json: json, styled: styled, store: store,
                questions: questions, readCredential: questions.credential
            )
        } + "\n")
    }

    /// What the spinner says while a Keychain read or write may wait on a macOS prompt.
    static func progressLabel(_ action: Action) -> String {
        switch action {
        case .describe: return "Saving the notes and tags"
        case .remove: return "Removing the login"
        case .signedOut: return "Clearing the sign-in"
        case .set, .status, .join: return "Reading the saved logins"
        }
    }

    static let keychainWriteLabel = "Answer the Keychain prompt to save the notes and tags"
    static let personWarning = "Test credentials only: anything that runs as you can type them into this app. The password is never shown."

    /// Context flags given on the command line, in the order help lists them.
    var contextFlags: [String] {
        [
            ("--about", about != nil), ("--avoid", avoid != nil), ("--state", state != nil),
            ("--tag", !tags.isEmpty), ("--untag", !untags.isEmpty), ("--clear-tags", clearTags),
        ].filter(\.1).map(\.0)
    }

    /// Settings flags given on the command line, in the order help lists them.
    var settingsFlags: [String] {
        var flags: [String] = []
        if let devices { flags.append("--devices \(devices.rawValue)") }
        if let confirm { flags.append(confirm ? "--confirm" : "--no-confirm") }
        if confirmAlwaysOn { flags.append("--confirm-always") }
        if confirmAlwaysOff { flags.append("--no-confirm-always") }
        if let webLogin { flags.append(webLogin ? "--web-login" : "--no-web-login") }
        return flags
    }

    /// Two confirm flags given together that ask for opposite things.
    var confirmClash: (String, String)? {
        if confirmAlwaysOn, confirmAlwaysOff { return ("--confirm-always", "--no-confirm-always") }
        if confirmAlwaysOn, confirm == false { return ("--confirm-always", "--no-confirm") }
        return nil
    }

    var settingsEdit: LoginSettingsEdit { LoginSettingsEdit(devices: devices, confirm: confirm, confirmAlways: confirmAlways, webLogin: webLogin) }

    /// The platform of the device in hand, for the deny-list; nil with `--app` alone.
    var platform: DevicePlatform? {
        device.resolved.flatMap { DeviceIDClassifier.classify($0.id).platform }
    }

    func contextEdit() throws -> LoginContextEdit {
        do {
            return try LoginContextEdit.parse(about: about, avoid: avoid, state: state, tag: tags, untag: untags, clearTags: clearTags)
        } catch let problem as LoginContextProblem {
            throw ValidationError(problem.message)
        }
    }

    /// A rebuilt offsider changing an item's attributes waits on a macOS prompt, so the wait is never timed out.
    static let keychainWriteNotice = "Waiting for macOS to let offsider change the saved login's notes and tags. Answer the Keychain prompt.\n"

    /// How a suggested command names this device, always filled in: the person's own terminal may not set `OFFSIDER_DEVICE`.
    var suggestedDevice: String {
        device.resolved.map { "--device \($0.id)" } ?? "--device <id>"
    }

    /// A person's spinner while the app in front is read; `--app` returns at once, so nothing draws.
    private func finding<T>(_ work: () async throws -> T) async throws -> T {
        try await Console.current.progress("Finding the app in front", work)
    }

    static let keyMessage = "A saved login's name is 1 to 32 characters from A-Z, a-z, 0-9, '.', '_' and '-', starting with a letter or digit, such as dev, or default for the login saved without a name. No new login can take the name default."

    /// The stored key a name passed on the command line means: `default`, in any case, is the login saved without a name.
    static func storedKey(_ name: String) -> String? {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.compare("default", options: .caseInsensitive) == .orderedSame { return LoginCredential.defaultAccountKey }
        return LoginKey(rawValue: text)?.rawValue
    }
    static let warning = "Save test development credentials only. Anything that can run commands as you can then type them into this app. The password is never printed."

    static func appID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...256).contains(trimmed.count), trimmed.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else { return nil }
        return trimmed
    }

    /// The actions managed `allowSavedLogins` refuses; `status`, `remove` and `signed-out` save nothing.
    static let savesLogin: Set<Action> = [.set, .describe, .join]

    /// Exactly as written, so a permission rule such as `offsider credential remove*` matches every spelling that runs.
    func parsedAction() throws -> Action {
        guard let parsed = action == "add" ? .set : Action(rawValue: action) else {
            throw ValidationError("Unknown action '\(action)'. Use add, status, describe, remove, join or signed-out.")
        }
        return parsed
    }

    /// `add` with no app and no device asks a person which apps; an agent, a pipe, `--stdin` or `--json` still needs one.
    var picksApps: Bool {
        !stdin && !json && DevicePicker.terminal()
    }

    /// The app in front. `join` uses this even when `--app` names the saved app to share with.
    func resolveForeground() async throws -> String {
        let deviceID = device.resolved?.id ?? ""
        try CLIError.refuseOnPhone(deviceID, command: "credential", alternative: "Use a simulator or an Android device.")
        return try await readForeground(deviceID)
    }

    /// The foreground app, unless `--app` named one. A physical iPhone needs `--app`.
    func resolveApp() async throws -> String {
        if let app, let id = Self.appID(app) { return id }
        let deviceID = device.resolved?.id ?? ""
        try CLIError.refuseOnPhone(deviceID, command: "credential", alternative: "Pass --app with the bundle id, such as com.example.app.")
        return try await readForeground(deviceID)
    }

    /// When the app last signed in on the device was first installed there; only Android keeps that, and a device that does not answer leaves the record unmarked.
    @MainActor
    static func firstInstalled(app: String, deviceID: String?, tracker: SignInTracker, store: any LoginCredentialStoring) async -> Date? {
        guard let deviceID, let canonical = try? store.canonical(of: app), let record = tracker.recordHere(app: canonical, deviceID: deviceID), record.platform == .android,
              let route = try? await DeviceRouter.routeForInput(deviceID, logger: OffsiderLogger(), locking: false),
              let reader = route.backend as? any AppLifecycleControlling else { return nil }
        return try? await reader.appInfo(record.foreground, on: route.device).firstInstalled
    }

    private func readForeground(_ deviceID: String) async throws -> String {
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        let route = try await DeviceRouter.routeForInput(deviceID, logger: logger, watchdog: watchdog, locking: false)
        try await watchdog.guardingTreeStart(on: route)
        return try await watchdog.guarding(setupThen: 0, of: route.device) { ready in
            try await route.backend.prepare()
            ready()
            let tree = try await route.backend.accessibilityTree(for: route.device)
            let app = try ForegroundAppLookup.identifier(in: tree, forLogin: false)
            // On a phone the app in front is someone's real app; a system or browser app there is never read for a login.
            if route.device.isPhysicalAndroidDevice, let refusal = SystemAppDenyList.refusal(app, platform: .android) {
                throw CLIError(errorDescription: "\(refusal). Nothing was read or changed. Bring the app under test to the front.", reason: .appNotAllowed)
            }
            return app
        }
    }

    /// `tracker` reads sign-ins for status and clears them for remove and signed-out; nil means nothing is recorded. `deviceID` is the device in hand.
    static func perform(
        _ action: Action,
        app: String,
        key: String?,
        update: Bool = false,
        edit: LoginContextEdit = LoginContextEdit(),
        settings: LoginSettingsEdit = LoginSettingsEdit(),
        personConfirmed: Bool = false,
        where filter: [LoginTag] = [],
        json: Bool,
        styled: TerminalOutput? = nil,
        profile: OutputProfile = .gated,
        store: any LoginCredentialStoring,
        questions: (any CredentialQuestions)? = nil,
        tracker: SignInTracker? = nil,
        deviceID: String? = nil,
        firstInstalled: Date? = nil,
        now: Date = Date(),
        keychainWillWrite: () -> Void = {},
        keychainDidWrite: () -> Void = {},
        warn: () -> Void = {},
        readCredential: () throws -> LoginCredential
    ) throws -> String {
        let key = key.map { storedKey($0) ?? $0 }
        func render(_ report: CredentialReport) -> String {
            if json { return UntrustedPaths.appending(untrustedPaths(report), to: report.jsonLine()) }
            guard let styled else { return report.textLine() }
            return report.styledText(style: styled.style, device: styled.device)
        }
        if !settings.loosening.isEmpty, !personConfirmed {
            throw CLIError.personRequired(
                "Letting a saved login \(settings.loosening.joined(separator: " and ")) needs a person at a terminal with Touch ID or the login password. Nothing was saved.",
                hint: "offsider credential \(action.rawValue)", ask: PersonPresence.terminalAsk()
            )
        }
        if action == .set { try refuseSaving(app, platform: nil) }
        let canonical = try store.canonical(of: app)
        let shared = try sharedIDs(app: app, canonical: canonical, store: store)
        switch action {
        case .set:
            let entries = try store.entries(app: canonical)
            let target = try writeTarget(entries: entries, name: key, update: update, questions: questions) { try store.list(app: canonical) }
            let existing = entries.first { $0.key == target.key }
            var context = edit.isEmpty ? nil : try edited(existing?.stored ?? .saved(.empty), with: edit, key: target.key, app: app, now: now)
            if questions == nil { warn() }
            let credential = try readCredential()
            if let questions, existing == nil, edit.isEmpty {
                let asked = try questions.context()
                if !asked.isEmpty { context = try edited(.saved(.empty), with: asked, key: target.key, app: app, now: now) }
            }
            if let stamp = LoginDirectory.shouldStampDefault(entries, writing: target.key) {
                try store.markDefault(app: canonical, key: stamp)
            }
            let next = settings.applied(to: try settingsBase(for: credential, key: target.key, existing: existing, entries: entries, app: canonical, store: store))
            if let mirrored = mirrored(context, existing: existing, stored: next) { context = mirrored }
            try store.saveStored(next, app: canonical, key: target.key, isDefault: target.makeDefault, context: context)
            let report = CredentialReport(
                action: "set", app: app, key: target.key, username: credential.username, saved: true, isDefault: target.makeDefault, also: shared,
                context: context ?? existing?.context ?? .empty
            )
            return render(report)
        case .status:
            let entries = try store.entries(app: canonical)
            let recorded = tracker?.signIns(app: canonical) ?? [:]
            let record = deviceID.flatMap { tracker?.recordHere(app: canonical, deviceID: $0) }
            let here = record?.key
            let stale = record?.isStale(firstInstalled: firstInstalled) == true
            let inHand = deviceID != nil
            if !filter.isEmpty {
                let entry = try LoginCommand.resolveLogin(nil, where: filter, app: app, entries: entries, device: nil)
                let report = CredentialReport(
                    action: "status", app: app, key: entry.key, saved: true, isDefault: entry.isDefault || entries.count == 1,
                    also: shared, context: entry.context, signIns: recorded, signedInHere: here, signedInHereStale: stale, deviceInHand: inHand, filter: filter
                )
                return render(report)
            }
            if let key {
                let missing = CredentialReport(action: "status", app: app, key: key, saved: false, also: shared, signedInHere: here, signedInHereStale: stale, deviceInHand: inHand)
                guard let entry = entries.first(where: { $0.key == key }) else { return render(missing) }
                // An agent learns the login is saved from its attributes; its username is never decrypted for one.
                var username: String?
                var context = entry.context
                if profile != .agent {
                    guard let saved = try store.load(app: canonical, key: key) else { return render(missing) }
                    username = saved.username
                    context.passwordOnly = saved.isPasswordOnly
                }
                let report = CredentialReport(
                    action: "status", app: app, key: key, username: username, usernameHidden: username == nil && !context.passwordOnly, saved: true,
                    isDefault: entry.isDefault || entries.count == 1, also: shared, context: context, signIns: recorded, signedInHere: here, signedInHereStale: stale, deviceInHand: inHand
                )
                return render(report)
            }
            var listed = entries
            if listed.count == 1 { listed[0].isDefault = true }
            let report = CredentialReport(
                action: "status", app: app, saved: !listed.isEmpty, listed: listed, also: shared, signIns: recorded, signedInHere: here, signedInHereStale: stale, deviceInHand: inHand
            )
            return render(report)
        case .describe:
            let entries = try store.entries(app: canonical)
            let target = try describeTarget(entries: entries, name: key, app: app)
            guard let entry = entries.first(where: { $0.key == target }) else { throw missingLogin(target, app: app, entries: entries) }
            var next = try edited(entry.stored, with: edit, key: target, app: app, now: now)
            var rewrite: StoredLogin?
            if !settings.isEmpty {
                guard let saved = try store.loadStored(app: canonical, key: target) else { throw missingLogin(target, app: app, entries: entries) }
                let applied = settings.applied(to: saved)
                if applied != saved {
                    rewrite = applied
                    next = next.mirroring(applied)
                    if next != entry.context { next.updated = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)) }
                }
            }
            let changed = entry.stored != .saved(next) || rewrite != nil
            if changed {
                keychainWillWrite()
                defer { keychainDidWrite() }
                if let rewrite {
                    try store.saveStored(rewrite, app: canonical, key: target, isDefault: entry.isDefault, context: next)
                } else {
                    guard try store.setContext(next, app: canonical, key: target) else { throw missingLogin(target, app: app, entries: entries) }
                }
            }
            let report = CredentialReport(
                action: "describe", app: app, key: target, saved: true, isDefault: entry.isDefault || entries.count == 1, also: shared,
                context: next, changed: changed
            )
            return render(report)
        case .remove where canonical != app:
            // A linked id has no logins of its own: removing it unlinks it and leaves the other app's logins alone.
            try store.unjoin(member: app, canonical: canonical)
            tracker?.ledger.clear(app: canonical, foreground: app)
            return render(CredentialReport(action: "remove", app: app, saved: false, unlinked: canonical))
        case .remove:
            let removing = try removeTarget(entries: try store.entries(app: canonical), name: key)
            let removed = try store.remove(app: canonical, key: removing)
            tracker?.ledger.clear(app: canonical, key: removing)
            let report = CredentialReport(action: "remove", app: app, key: removing, saved: false, removed: removed, also: shared)
            return render(report)
        case .signedOut:
            guard let tracker, let deviceID else { throw CLIError(errorDescription: DeviceDefault.missingMessage, reason: .usage) }
            let signedOut = try tracker.signOut(app: canonical, deviceID: deviceID)
            let report = CredentialReport(
                action: "signed-out", app: app, key: signedOut.cleared?.key, saved: false, also: shared,
                device: signedOut.device, platform: signedOut.platform, cleared: signedOut.cleared != nil
            )
            return render(report)
        case .join:
            throw CLIError(errorDescription: "join is not a saved login.", reason: .usage)
        }
    }

    /// Person-only: the caller has checked for a terminal. `confirmLink` shows both ids and returns true for Link,
    /// and `PersonPresence` then asks for Touch ID or the password before anything is written.
    static func join(
        foreground: String,
        platform: DevicePlatform?,
        requested: String?,
        json: Bool,
        styled: TerminalOutput? = nil,
        store: any LoginCredentialStoring,
        chooseApp: ([LoginAppGroup]) throws -> String,
        confirmLink: (_ member: String, _ canonical: String) throws -> Bool
    ) async throws -> String {
        try refuseDenied(foreground, platform: platform)
        let groups = try store.groups()
        let intent = LoginDirectory.joinIntent(foreground: foreground, groups: groups, requested: requested, interactive: true)
        let canonical: String
        let already: Bool
        switch intent {
        case .join(let target):
            canonical = target
            already = false
        case .already(let target):
            canonical = target
            already = try linkConfirmed(member: foreground, canonical: target, store: store)
        case .choose:
            canonical = try chooseApp(groups)
            already = false
        case .refused(let message):
            throw CLIError(errorDescription: message, reason: message.contains("Pass --app") ? .usage : .commandFailed)
        }
        try refuseDenied(canonical, platform: platform)
        if !already {
            guard try confirmLink(foreground, canonical) else { throw CLIError.personRequired("The link was cancelled. Nothing was linked.", ask: PersonPresence.terminalAsk()) }
            try await PersonPresence.confirm(reason: "let \(foreground) use the saved logins of \(canonical)")
            try store.join(member: foreground, canonical: canonical)
        }
        let report = CredentialReport(action: "join", app: foreground, saved: !already, linked: canonical)
        if json { return report.jsonLine() }
        return styled.map { report.styledText(style: $0.style, device: $0.device) } ?? report.textLine()
    }

    /// Saved notes, which agents write and later sessions read back: `about`, or `users[].about` in a list.
    static func untrustedPaths(_ report: CredentialReport) -> [String] {
        if report.action == "status", report.key == nil {
            var seen: [String] = []
            for path in report.listed.flatMap({ $0.context.notePaths(prefix: "users[].") }) where !seen.contains(path) { seen.append(path) }
            return LoginNote.allCases.map { "users[].\($0.rawValue)" }.filter(seen.contains)
        }
        guard report.saved, report.action != "remove" else { return [] }
        return report.context?.notePaths() ?? []
    }

    /// A link only the index holds (saved before 0.12, or planted) is not confirmed until every login of `canonical` carries it.
    static func linkConfirmed(member: String, canonical: String, store: any LoginCredentialStoring) throws -> Bool {
        guard member != canonical else { return true }
        for key in try store.keys(app: canonical) {
            guard let saved = try store.loadStored(app: canonical, key: key) else { continue }
            if !saved.links.contains(member) { return false }
        }
        return true
    }

    /// Browsers and system apps never share or take saved logins. Without a device in hand both platforms' lists apply.
    static func refuseDenied(_ app: String, platform: DevicePlatform?) throws {
        if let refusal = denial(app, platform: platform) { throw CLIError(errorDescription: "\(refusal). Nothing was linked.", reason: .appNotAllowed) }
    }

    /// `login` never types into a browser or system app, so no login is saved for one.
    static func refuseSaving(_ app: String, platform: DevicePlatform?) throws {
        if let refusal = denial(app, platform: platform) { throw CLIError(errorDescription: "\(refusal). Nothing was saved.", reason: .appNotAllowed) }
    }

    private static func denial(_ app: String, platform: DevicePlatform?) -> String? {
        (platform.map { [$0] } ?? DevicePlatform.allCases).lazy.compactMap { SystemAppDenyList.refusal(app, platform: $0) }.first
    }

    private static func chooseApp(_ groups: [LoginAppGroup]) throws -> String {
        try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingLinked, instead: "Pass --app with the one to share instead.") { prompt in
            groups[try prompt.choose(CredentialScreen.joinTitle, options: CredentialScreen.joinOptions(groups: groups))].canonical
        }
    }

    private static func confirmLink(_ member: String, _ canonical: String) throws -> Bool {
        try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingLinked, instead: "Run credential join in your own terminal.") { prompt in
            guard try prompt.choose(CredentialScreen.linkTitle(member: member, canonical: canonical), options: CredentialScreen.linkOptions) == 0 else {
                throw PromptCancelled()
            }
            return true
        }
    }

    /// The settings a set starts from: the replaced login's own, or for a new login the links a person confirmed on the default login.
    /// Only the replaced login is decrypted, and the default only when another app id is joined.
    static func settingsBase(
        for credential: LoginCredential, key: String, existing: LoginEntry?, entries: [LoginEntry], app: String, store: any LoginCredentialStoring
    ) throws -> StoredLogin {
        if existing != nil, let saved = try store.loadStored(app: app, key: key) {
            var kept = saved
            kept.credential = credential
            return kept
        }
        guard try store.groups().contains(where: { $0.canonical == app && !$0.members.isEmpty }) else { return StoredLogin(credential: credential) }
        let source = entries.first(where: \.isDefault) ?? (entries.count == 1 ? entries.first : nil)
        let links = try source.flatMap { try store.loadStored(app: app, key: $0.key) }?.links ?? []
        return StoredLogin(credential: credential, links: links)
    }

    /// The context to write so its mirror matches `stored`; nil keeps the stored context, as for one a newer Offsider wrote.
    static func mirrored(_ context: LoginContext?, existing: LoginEntry?, stored: StoredLogin) -> LoginContext? {
        if let context { return context.mirroring(stored) }
        switch existing?.stored {
        case .newer?: return nil
        case .saved(let saved)?: return saved.mirroring(stored)
        case .damaged?, nil: return LoginContext.empty.mirroring(stored)
        }
    }

    private struct WriteTarget {
        var key: String
        var makeDefault: Bool
    }

    /// `summaries` decrypts every login for its usernames, so only a person at a terminal reaches it.
    private static func writeTarget(
        entries: [LoginEntry],
        name: String?,
        update: Bool,
        questions: (any CredentialQuestions)?,
        summaries: () throws -> [LoginCredentialSummary]
    ) throws -> WriteTarget {
        switch LoginDirectory.setIntent(entries: entries, name: name, update: update, interactive: questions != nil) {
        case .write(let key, let makeDefault):
            return WriteTarget(key: key, makeDefault: makeDefault)
        case .refused(let message):
            throw CLIError(errorDescription: message, reason: .usage)
        case .confirm(let key, let makeDefault):
            guard let questions, let entry = try summaries().first(where: { $0.key == key }), try questions.replaces(entry) else { throw PromptCancelled() }
            return WriteTarget(key: key, makeDefault: makeDefault)
        case .choose:
            guard let questions else {
                throw CLIError(errorDescription: "credential add asks for a choice on a terminal. Without one, pass --update or a name.", reason: .usage)
            }
            let listed = try summaries()
            switch try questions.loginToChange(entries: listed) {
            case .update(let key):
                let marked = listed.first { $0.key == key }?.isDefault ?? (listed.count == 1)
                return WriteTarget(key: key, makeDefault: marked)
            case .create:
                let name = try questions.newName(taken: listed.map(\.key))
                guard let parsed = LoginKey(rawValue: name), !listed.contains(where: { $0.key == parsed.rawValue }) else {
                    throw CLIError(errorDescription: "\(keyMessage) Nothing was saved.", reason: .usage)
                }
                return WriteTarget(key: parsed.rawValue, makeDefault: false)
            }
        }
    }

    /// `edit` applied to a stored context. A damaged one starts empty, and a newer Offsider's is never overwritten.
    static func edited(_ stored: LoginContextRead, with edit: LoginContextEdit, key: String, app: String, now: Date) throws -> LoginContext {
        let base: LoginContext
        switch stored {
        case .saved(let context):
            base = context
        case .damaged:
            base = .empty
        case .newer(let version):
            throw CLIError(
                errorDescription: "The notes and tags of \(LoginCredential.displayKey(key)) for \(app) were saved by a newer Offsider (context version \(version)), so this one leaves them alone. Nothing was saved.",
                reason: .commandFailed
            )
        }
        do {
            return try edit.applied(to: base, now: now)
        } catch let problem as LoginContextProblem {
            throw CLIError(errorDescription: problem.message, reason: .usage)
        }
    }

    private static func describeTarget(entries: [LoginEntry], name: String?, app: String) throws -> String {
        if let name { return name }
        if let marked = entries.first(where: \.isDefault) { return marked.key }
        if entries.count == 1, let only = entries.first { return only.key }
        if entries.isEmpty {
            throw CLIError(errorDescription: "No login is saved for \(app), so there is nothing to describe. Nothing was changed.", reason: .commandFailed, hint: "offsider credential add --app \(app)")
        }
        let names = entries.map(\.name).joined(separator: ", ")
        throw CLIError(errorDescription: "Several logins are saved (\(names)) and none is the default. Pass the name to describe. Nothing was changed.", reason: .usage)
    }

    private static func missingLogin(_ key: String, app: String, entries: [LoginEntry]) -> CLIError {
        if key == LoginCredential.defaultAccountKey, !entries.isEmpty {
            return CLIError(
                errorDescription: "\(LoginDirectory.noUnnamedLogin(app: app, entries: entries)) Nothing was changed.",
                reason: .commandFailed,
                hint: "offsider credential status --app \(app)"
            )
        }
        let argument = key == LoginCredential.defaultAccountKey ? "" : " \(key)"
        return CLIError(
            errorDescription: "No login named \(LoginCredential.displayKey(key)) is saved for \(app). Nothing was changed.",
            reason: .commandFailed,
            hint: "offsider credential add\(argument) --app \(app)"
        )
    }

    private static func removeTarget(entries: [LoginEntry], name: String?) throws -> String {
        if let name { return name }
        if let marked = entries.first(where: \.isDefault) { return marked.key }
        if entries.count == 1, let only = entries.first { return only.key }
        if entries.isEmpty { return LoginCredential.defaultAccountKey }
        let names = entries.map { LoginCredential.displayKey($0.key) }.joined(separator: ", ")
        throw CLIError(errorDescription: "Several logins are saved (\(names)). Pass the name to remove. Nothing was removed.", reason: .usage)
    }

    static func sharedIDs(app: String, canonical: String, store: any LoginCredentialStoring) throws -> [String] {
        let group = try store.groups().first { $0.canonical == canonical }
        var others = group?.members ?? []
        if canonical != app { others.append(canonical) }
        return others.filter { $0 != app }.sorted()
    }

    /// A username and password `type` can send. The message names neither value.
    static func credential(username: String, password: String) throws -> LoginCredential {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LoginCredential.usernameLengths.contains(name.count), TextToHIDEvents.validateText(name) else {
            throw CLIError(errorDescription: "The username or email must be 1 to 254 characters the keyboard can type. Nothing was saved.", reason: .usage)
        }
        guard LoginCredential.passwordLengths.contains(password.count), TextToHIDEvents.validateText(password) else {
            throw CLIError(errorDescription: "The password must be 1 to 128 characters the keyboard can type. Nothing was saved.", reason: .usage)
        }
        guard let credential = LoginCredential(username: name, password: password) else {
            throw CLIError(errorDescription: "The username or password cannot be typed. Nothing was saved.", reason: .usage)
        }
        return credential
    }

    /// A password with no username, for `add --password-only`. The message never names it.
    static func credential(passwordOnly password: String) throws -> LoginCredential {
        guard let credential = LoginCredential(passwordOnly: password) else {
            throw CLIError(errorDescription: "The password must be 1 to 128 characters the keyboard can type. Nothing was saved.", reason: .usage)
        }
        return credential
    }

    /// The username, then the password, on two lines; with `passwordOnly`, one line read, the password.
    static func readFromStandardInput(passwordOnly: Bool = false, line: () -> String? = { readLine(strippingNewline: true) }) throws -> LoginCredential {
        if passwordOnly {
            guard let password = line() else {
                throw CLIError(errorDescription: "Standard input must be the password, on one line. Nothing was saved.", reason: .usage)
            }
            return try credential(passwordOnly: password)
        }
        guard let username = line(), let password = line() else {
            throw CLIError(errorDescription: "Standard input must be the username, then the password, on two lines. Nothing was saved.", reason: .usage)
        }
        return try credential(username: username, password: password)
    }

    /// `add` without a terminal or `--stdin` has nobody to type the secret.
    static func needsTerminal(passwordOnly: Bool) -> CLIError {
        CLIError(errorDescription: "credential add asks for the \(passwordOnly ? "password" : "username") on a terminal. Without one, pass --stdin.", reason: .usage)
    }
}

/// `--device` without `--wait-lock`. `credential` never holds the device lock itself.
struct CredentialDeviceOption: ParsableArguments {
    @Option(name: .customLong("device"), help: ArgumentHelp("The device ID from `offsider devices` (default OFFSIDER_DEVICE). Not needed with --app.", valueName: "id"))
    var explicitID: String?

    var resolved: (id: String, source: DeviceSource)? { DeviceDefault.resolve(explicit: explicitID) }
}

/// How a report looks to a person at a terminal, and how its next steps name the device.
struct TerminalOutput {
    var style: TerminalStyle
    var device: String
}

/// What `credential add` asks a person at a terminal. Tests script the answers.
protocol CredentialQuestions {
    func loginToChange(entries: [LoginCredentialSummary]) throws -> LoginSetChoice
    func replaces(_ entry: LoginCredentialSummary) throws -> Bool
    func newName(taken: [String]) throws -> String
    func credential() throws -> LoginCredential
    /// The optional about line for a new login, asked after the password; its tags only when the about line was given.
    func context() throws -> LoginContextEdit
}

struct TerminalCredentialQuestions: CredentialQuestions {
    let prompt: TerminalPrompt
    /// `add --password-only`: the password alone, twice.
    var passwordOnly = false

    func loginToChange(entries: [LoginCredentialSummary]) throws -> LoginSetChoice {
        let index = try prompt.choose(CredentialScreen.menuTitle(entries: entries), options: CredentialScreen.menuOptions(entries: entries))
        return LoginDirectory.setChoice(at: index, entries: entries)
    }

    func replaces(_ entry: LoginCredentialSummary) throws -> Bool {
        try prompt.choose(CredentialScreen.replaceTitle(entry), options: CredentialScreen.replaceOptions) == 0
    }

    func newName(taken: [String]) throws -> String {
        try prompt.ask(CredentialScreen.padded(CredentialScreen.nameLabel), placeholder: CredentialScreen.namePlaceholder) { CredentialScreen.nameProblem($0, taken: taken) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func credential() throws -> LoginCredential {
        let username = passwordOnly ? nil : try prompt.ask(CredentialScreen.padded(CredentialScreen.usernameLabel), check: CredentialScreen.usernameProblem)
        let password = try prompt.askSecret(
            CredentialScreen.padded(CredentialScreen.passwordLabel), again: CredentialScreen.padded(CredentialScreen.againLabel), check: CredentialScreen.passwordProblem
        )
        guard let username else { return try CredentialCommand.credential(passwordOnly: password) }
        return try CredentialCommand.credential(username: username, password: password)
    }

    func context() throws -> LoginContextEdit {
        let about = try prompt.ask(CredentialScreen.padded(CredentialScreen.aboutLabel), placeholder: "optional, Return to skip", check: CredentialScreen.aboutProblem)
        guard !about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return LoginContextEdit() }
        let tags = try prompt.ask(CredentialScreen.padded(CredentialScreen.tagsLabel), placeholder: CredentialScreen.tagsPlaceholder, check: CredentialScreen.tagsProblem)
        do {
            return try CredentialScreen.contextEdit(about: about, tags: tags)
        } catch let problem as LoginContextProblem {
            throw CLIError(errorDescription: "\(problem.message) Nothing was saved.", reason: .usage)
        }
    }
}

extension LoginDeviceScope: ExpressibleByArgument {}
