import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore

struct LoginCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login",
        abstract: "Fill the sign-in form in front with a saved test credential and tap submit once.",
        discussion: """
        Types the saved login into the form in front and taps submit once; exit 0 means it tapped, not that the \
        server accepted it, and formStillInFront says when the form stayed up. The password stays in your login \
        Keychain and is never printed. Offsider never ticks Turnstile: --wait-turnstile waits for a person to. \
        Details: `offsider guide login`.
        Examples:
          offsider login --device DEVICE_ID
          offsider login dev --device DEVICE_ID
          offsider login --where role=admin --device DEVICE_ID
          offsider login --wait-turnstile 300 --device DEVICE_ID
          offsider login dev --fill password --app com.example.app --device DEVICE_ID
          offsider login qa --identity 'ada+7@example.com' --device DEVICE_ID
        --fill password types the saved password into the password and confirm fields of a sign-up screen in front, \
        and --fill identity the email or username into its one field; neither taps a button or presses Return. \
        A login saved with --password-only has no email: --identity names the account for each sign-in.
        """
    )

    @Argument(help: ArgumentHelp("The saved login's name, such as dev, or default for the one saved without a name. Omit it to use the default login.", valueName: "name"))
    var key: String?

    @Option(name: .customLong("where"), help: ArgumentHelp("Use the saved login with this tag, such as role=admin. Repeat to require more tags. Not with a name.", valueName: "tag"))
    var filters: [String] = []

    @Option(name: .customLong("timeout"), help: ArgumentHelp("Give up after this many seconds, from 1 to 60 (default 15), while the submit button stays disabled.", valueName: "seconds"))
    var timeoutOption: Double?

    @Option(name: .customLong("wait-turnstile"), help: ArgumentHelp("When a Turnstile box needs a person, ask for it and keep reading for up to this many seconds, from 1 to \(Wait.maximumSeconds), then carry on in this command. It never ticks the box.", valueName: "seconds"))
    var waitTurnstile: TimeInterval?

    @Option(name: .customLong("project"), help: ArgumentHelp("Directory to search for offsider.login.json. Without it, the search starts at the current directory.", valueName: "path"))
    var project: String?

    @Option(name: .customLong("fill"), help: ArgumentHelp("Type only the saved password into at most two empty password fields (password and confirm), or only the email or username into one text field, and submit nothing.", valueName: "password|identity"))
    var fill: LoginFillTarget?

    @Option(name: .customLong("into-id"), help: ArgumentHelp("With --fill, the one field to type into, by id.", valueName: "id"))
    var intoID: String?

    @Option(name: .customLong("identity"), help: ArgumentHelp("For a login saved with --password-only: the email or username of the account to sign in to, or with --fill identity to type.", valueName: "email"))
    var identity: String?

    @Flag(name: .customLong("replace"), help: "With --fill password, type over a password field that already holds bullets.")
    var replace = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout, also on a failure after typing began. identity and password are filled or not_filled, never the secret.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    static let defaultTimeout: Double = 15

    var timeout: Double { timeoutOption ?? Self.defaultTimeout }

    func validate() throws {
        if let key, CredentialCommand.storedKey(key) == nil { throw ValidationError(CredentialCommand.keyMessage) }
        _ = try Self.whereTags(filters, named: key != nil)
        guard timeout.isFinite, (1...60).contains(timeout) else {
            throw ValidationError("--timeout must be from 1 to 60 seconds.")
        }
        if let project, project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ValidationError("--project must not be empty.")
        }
        if fill == nil, intoID != nil || replace { throw ValidationError("--into-id and --replace need --fill.") }
        if fill != nil, timeoutOption != nil { throw ValidationError("--timeout is the wait for the submit button, and --fill taps none. Leave it out.") }
        if let intoID, intoID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw ValidationError("--into-id must not be empty.") }
        if identity != nil, fill == .password { throw ValidationError("--identity goes with a sign-in or --fill identity, not --fill password, which types no email.") }
        if let identity, LoginCredential.identity(identity) == nil { throw ValidationError(Self.identityRule) }
        if let waitTurnstile, !(waitTurnstile.isFinite && (1...Double(Wait.maximumSeconds)).contains(waitTurnstile)) {
            throw ValidationError("--wait-turnstile must be from 1 to \(Wait.maximumSeconds) seconds.")
        }
    }

    /// The longest a login may legitimately take once the saved login is read, before the watchdog's grace: its waits on Turnstile and the submit button, a person's time, typing, and the watch after submit.
    static func bound(timeout: TimeInterval, waitTurnstile: TimeInterval?) -> TimeInterval {
        timeout * 3 + 30 + LoginFlow.afterSubmitWatch + LoginFlow.promptLeaves + (waitTurnstile ?? 0)
    }

    func run() async throws {
        // A sign-in is one intent: a reader that leaves must not stop it between the user name and the password.
        signal(SIGPIPE, SIG_IGN)
        try CLIError.requireManaged(.allowSavedLogins, outcome: "Nothing was read or typed.")
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        let profile = try LoginProfiles.load(project: project)
        let route = try await Self.route(deviceOption.id, profile: profile, app: appOption, logger: logger, watchdog: watchdog)
        let filter = try Self.whereTags(filters, named: key != nil)
        let console = Console.current
        var notice: DispatchWorkItem?
        var giveUp: DispatchWorkItem?
        let step = LoginStep()
        // A run the watchdog ends says which step it was in, so a hang is never silent.
        watchdog.beforeFiring { console.data("Note: login was \(step.current) when the device stopped answering.\n", to: .err) }
        let label = fill == nil ? Self.signingInLabel : Self.fillingLabel
        let showStep: (String, Bool) -> Void = { what, shown in
            step.set(what)
            guard shown else { return }
            if console.err.animates, console.err.profile == .person {
                console.relabel(what)
            } else {
                console.notice(Notice(kind: .note, text: what, label: "Try"))
            }
        }
        let askPerson: (String) -> Void = { ask in
            console.data(ErrorReporter.askText(PersonAsk.filled(ask, name: ErrorReporter.deviceName, id: route.device.rawValue)), to: .err)
        }
        let willRead: (String) -> Void = { app in
            watchdog.disarm()
            let limit = DispatchWorkItem {
                ErrorReporter.exitFromTimer(reason: .commandFailed, message: Self.keychainTimeoutMessage, hint: "offsider credential status --app \(app)")
            }
            giveUp = limit
            // A person's spinner asks for the prompt in place of the agent's line.
            let waiting = DispatchWorkItem {
                if console.err.animates, console.err.profile == .person {
                    console.relabel(Self.keychainWaitLabel)
                } else {
                    console.data(Self.keychainWaitNotice, to: .err)
                }
            }
            notice = waiting
            DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: waiting)
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.keychainWaitLimit, execute: limit)
        }
        if let fill {
            try await runFill(
                LoginFillRequest(target: fill, intoID: intoID, replace: replace, app: appOption.bundleID, identity: identity), route: route, profile: profile, filter: filter,
                logger: logger, watchdog: watchdog, step: showStep, ask: askPerson, willRead: willRead,
                didRead: { ready in
                    notice?.cancel()
                    giveUp?.cancel()
                    console.relabel(label)
                    ready()
                }
            )
            return
        }
        let report: LoginReport
        do {
            report = try await console.progress(label) {
                try await watchdog.guarding(setupThen: Self.bound(timeout: timeout, waitTurnstile: waitTurnstile), of: route.device) { ready in
                    try await Self.perform(
                        on: route, profile: profile, key: key, where: filter, identity: identity, timeout: timeout, waitTurnstile: waitTurnstile, logger: logger, tracker: .live(),
                        step: showStep, ask: askPerson, onPrepared: ready, keychainWillRead: willRead,
                        keychainDidRead: {
                            notice?.cancel()
                            giveUp?.cancel()
                            console.relabel(label)
                            ready()
                        }
                    )
                }
            }
        } catch {
            throw await Self.failure(error, json: json)
        }
        if report.formStillInFront == true {
            console.notice(.warning("Form still in front: the app may have refused it", agent: LoginReport.stillInFrontNote, try: await CommandScope.current.describeHint(device: route.device.rawValue)))
        }
        if json {
            console.data(Self.jsonText(report) + "\n")
        } else {
            console.show(InputPersonView.login(report))
        }
    }

    /// `--fill`: one manifest line in an evidence run, naming the login and each field's outcome, never the secret.
    @MainActor
    private func runFill(
        _ request: LoginFillRequest, route: DeviceRouter.Route, profile: LoginProfile?, filter: [LoginTag], logger: OffsiderLogger, watchdog: DeviceWatchdog,
        step: @escaping (String, Bool) -> Void, ask: @escaping (String) -> Void, willRead: @escaping (String) -> Void,
        didRead: @escaping (@Sendable () -> Void) -> Void
    ) async throws {
        let console = Console.current
        let recorder = EvidenceRecorder.current
        let token = try recorder.begin(device: route.device, kind: "fill")
        let report: LoginFillReport
        do {
            report = try await console.progress(Self.fillingLabel) {
                try await watchdog.guarding(setupThen: Self.fillBound(waitTurnstile: waitTurnstile), of: route.device) { ready in
                    try await Self.performFill(
                        request, on: route, profile: profile, key: key, where: filter, waitTurnstile: waitTurnstile, logger: logger,
                        step: step, ask: ask, onPrepared: ready, keychainWillRead: willRead, keychainDidRead: { didRead(ready) }
                    )
                }
            }
        } catch {
            if let stopped = error as? LoginFillFailure { recorder.update(token) { $0.fields = Self.runFields(stopped.report) } }
            throw await Self.failure(error, json: json)
        }
        recorder.update(token) { $0.fields = Self.runFields(report) }
        if json {
            console.data(report.jsonLine() + "\n")
        } else {
            console.show(InputPersonView.loginFill(report))
        }
    }

    static func runFields(_ report: LoginFillReport) -> [RunFieldOutcome] {
        report.fields.map { RunFieldOutcome(field: $0.name, state: $0.progress.rawValue) }
    }

    static let fillingLabel = "Filling"

    /// A fill's longest legitimate run once the saved login is read: a person's Turnstile time, then typing two fields and declining a prompt.
    static func fillBound(waitTurnstile: TimeInterval?) -> TimeInterval {
        60 + LoginFlow.promptLeaves + (waitTurnstile ?? 0)
    }

    /// Routes and locks the device; a phone allowed for any app drives `--app`, else the package of the `offsider.login.json` login read.
    @MainActor
    static func route(
        _ rawID: String, profile: LoginProfile?, app: AppOption, logger: OffsiderLogger, watchdog: DeviceWatchdog,
        host: AndroidHost = .cli(), claims: DeviceClaims = .current
    ) async throws -> DeviceRouter.Route {
        let package = profile?.package
        let route = try await DeviceRouter.$profilePackage.withValue({ package }) {
            try await DeviceRouter.routeForInput(rawID, logger: logger, watchdog: watchdog, host: host, claims: claims)
        }
        // Simulators and emulators ignore --app, as every command does.
        if route.device.isPhysicalAndroidDevice, let chosen = app.bundleID, let profile, profile.package != chosen {
            throw CLIError(
                errorDescription: "--app \(chosen) is not the package offsider.login.json names (\(profile.package ?? "it names none")). Pass the same app, or point --project at that app's offsider.login.json. Nothing was typed.",
                reason: .usage
            )
        }
        app.apply(to: route)
        if let package, let phone = route.backend as? AndroidBackend { phone.holdToApp(package, on: route.device.rawValue) }
        return route
    }

    static let signingInLabel = "Signing in"
    static let keychainWaitLabel = "Answer the macOS prompt to read the saved login"

    /// The report with its `untrusted` list: an error built from the screen can quote it.
    static func jsonText(_ report: LoginReport) -> String {
        UntrustedPaths.appending(report.error?.untrustedPaths() ?? [], to: report.jsonLine())
    }

    /// Under --json, a login that began typing prints its own report of how far it got; an earlier failure keeps the error envelope.
    @MainActor
    static func failure(_ error: any Error, json: Bool, scope: CommandScope = .current, write: (String) -> Void = { Console.current.data($0 + "\n") }) async -> any Error {
        if json, let stopped = error as? LoginFillFailure {
            let annotated = await scope.screenHint(for: stopped)
            var report = stopped.report
            report.error = ErrorReporter.payload(for: annotated)
            write(UntrustedPaths.appending(report.error?.untrustedPaths() ?? [], to: report.jsonLine()))
            return ReportedFailure(underlying: annotated, exitCode: report.exitCode)
        }
        guard json, let stopped = error as? LoginFailure else { return error }
        let annotated = await scope.screenHint(for: stopped)
        var report = stopped.report
        report.error = ErrorReporter.payload(for: annotated)
        write(Self.jsonText(report))
        return ReportedFailure(underlying: annotated, exitCode: report.exitCode)
    }

    static let keychainWaitNotice = "Waiting for macOS to let offsider read the saved login. Answer the Keychain prompt.\n"
    static let keychainWaitLimit: TimeInterval = 300
    static let keychainTimeoutMessage = "The macOS Keychain prompt had no answer within 5 minutes, so the saved login was not read. Nothing was typed, and the device is free again."

    /// The login a command chose and every gate it passed before typing: the screen it read, the app in front, the saved login and the services that type there.
    struct Gated {
        let app: String
        let canonical: String
        let entry: LoginEntry
        let saved: StoredLogin
        /// The saved login with `--identity` as its email for a password-only login: what is typed.
        let credential: LoginCredential
        let services: LoginFlow.Services
        let turnstileWait: LoginFlow.TurnstileWait?
        var sheetDeclined = false
    }

    /// One lock, already held by the caller. A macOS prompt can hold the Keychain reads, so they run between the keychain callbacks, which are called twice: around choosing the login, then around Touch ID and the password.
    @MainActor
    static func perform(
        on route: DeviceRouter.Route,
        profile: LoginProfile?,
        key requestedKey: String?,
        where filter: [LoginTag] = [],
        identity: String? = nil,
        timeout: TimeInterval,
        waitTurnstile: TimeInterval? = nil,
        logger: OffsiderLogger,
        store: any LoginCredentialStoring = KeychainLoginCredentialStore(),
        tracker: SignInTracker? = nil,
        step: @escaping (_ what: String, _ shown: Bool) -> Void = { _, _ in },
        ask: @escaping (String) -> Void = { _ in },
        onPrepared: @Sendable () -> Void = {},
        keychainWillRead: (_ app: String) -> Void = { _ in },
        keychainDidRead: () -> Void = {},
        recordingLive: @escaping (DeviceLockKey) -> Bool = { RecordingMarker.isLive($0) }
    ) async throws -> LoginReport {
        let gated = try await gate(
            on: route, profile: profile, key: requestedKey, where: filter, identity: identity, needsIdentity: true, waitTurnstile: waitTurnstile, logger: logger, store: store,
            step: step, ask: ask, onPrepared: onPrepared, keychainWillRead: keychainWillRead, keychainDidRead: keychainDidRead, recordingLive: recordingLive
        )
        let deviceID = route.device.rawValue
        let canonical = gated.canonical
        var report: LoginReport
        do {
            report = try await InputSecrecy.$keysOnly.withValue(route.device.isPhysicalIOSDevice) {
                try await LoginFlow.run(
                    app: gated.app, key: gated.entry.key, credential: gated.credential, profile: profile, webLogin: gated.saved.webLogin, timeout: timeout,
                    turnstileWait: gated.turnstileWait, sheetDeclined: gated.sheetDeclined, services: gated.services,
                    lastSignIn: {
                        tracker?.last(app: canonical, deviceID: deviceID).map {
                            LoginFlow.LastSignIn(key: $0.record.key, since: $0.record.since, restarted: $0.restarted, deviceID: deviceID)
                        }
                    }
                )
            }
        } catch var failure as LoginFailure {
            failure.report.tags = gated.entry.context.tags
            failure.report.filter = filter
            throw failure
        }
        tracker?.record(app: canonical, foreground: gated.app, key: gated.entry.key, deviceID: deviceID)
        report.tags = gated.entry.context.tags
        report.filter = filter
        return report
    }

    /// `login --fill`: the same gates as a sign-in, then the saved secret typed into the fields `LoginFill` allows, with nothing submitted.
    @MainActor
    static func performFill(
        _ fill: LoginFillRequest,
        on route: DeviceRouter.Route,
        profile: LoginProfile?,
        key requestedKey: String?,
        where filter: [LoginTag] = [],
        waitTurnstile: TimeInterval? = nil,
        logger: OffsiderLogger,
        store: any LoginCredentialStoring = KeychainLoginCredentialStore(),
        step: @escaping (_ what: String, _ shown: Bool) -> Void = { _, _ in },
        ask: @escaping (String) -> Void = { _ in },
        onPrepared: @Sendable () -> Void = {},
        keychainWillRead: (_ app: String) -> Void = { _ in },
        keychainDidRead: () -> Void = {},
        recordingLive: @escaping (DeviceLockKey) -> Bool = { RecordingMarker.isLive($0) }
    ) async throws -> LoginFillReport {
        let gated = try await gate(
            on: route, profile: profile, key: requestedKey, where: filter, identity: fill.identity, needsIdentity: fill.target == .identity, filling: true, waitTurnstile: waitTurnstile,
            logger: logger, store: store, requiredApp: fill.app, step: step, ask: ask, onPrepared: onPrepared, keychainWillRead: keychainWillRead, keychainDidRead: keychainDidRead, recordingLive: recordingLive,
            preflight: { tree, services in _ = try await LoginFlow.fillTargets(fill.target, intoID: fill.intoID, replace: fill.replace, in: tree, services: services) }
        )
        do {
            var report = try await InputSecrecy.$keysOnly.withValue(route.device.isPhysicalIOSDevice) {
                try await LoginFlow.fill(
                    fill.target, app: gated.app, key: gated.entry.key, credential: gated.credential, profile: profile, webLogin: gated.saved.webLogin,
                    intoID: fill.intoID, replace: fill.replace, services: gated.services
                )
            }
            report.tags = gated.entry.context.tags
            report.filter = filter
            return report
        } catch var failure as LoginFillFailure {
            failure.report.tags = gated.entry.context.tags
            failure.report.filter = filter
            throw failure
        }
    }

    /// Every check `login` makes before it types, in order: no recording, a saved-password sheet a test device's read stops at, the app in front and the deny list, `preflight`, the saved login, Turnstile, Touch ID, the join, the device scope and `--identity`.
    @MainActor
    static func gate(
        on route: DeviceRouter.Route,
        profile: LoginProfile?,
        key requestedKey: String?,
        where filter: [LoginTag],
        identity: String? = nil,
        needsIdentity: Bool = true,
        filling: Bool = false,
        waitTurnstile: TimeInterval?,
        logger: OffsiderLogger,
        store: any LoginCredentialStoring,
        requiredApp: String? = nil,
        step: @escaping (_ what: String, _ shown: Bool) -> Void,
        ask: @escaping (String) -> Void,
        onPrepared: @Sendable () -> Void,
        keychainWillRead: (_ app: String) -> Void,
        keychainDidRead: () -> Void,
        recordingLive: @escaping (DeviceLockKey) -> Bool,
        preflight: (UITree, LoginFlow.Services) async throws -> Void = { _, _ in }
    ) async throws -> Gated {
        try RecordingMarker.refuseTyping("a password", command: "login", on: route.device, recordingLive: recordingLive)
        try await route.backend.prepare()
        onPrepared()
        let nothingPersonal = holdsNothingPersonal(route)
        var tree: UITree
        var sheetDeclined = false
        do {
            tree = try await route.backend.accessibilityTree(for: route.device)
        } catch {
            // On a test device held to the app, a saved-password sheet already up stops this read; it is declined as the flow would.
            guard nothingPersonal, error.isOtherAppInFront, route.device.isPhysicalAndroidDevice,
                  let held = (route.backend as? any AppTargetSelecting)?.selectedApp(on: route.device),
                  let screen = await screenBehind(on: route), let sheet = await fillSheet(in: screen, over: held, on: route) else { throw error }
            try refuseDeniedApp(held, platform: route.device.platform)
            if let requiredApp, requiredApp != held { throw error }
            let early = services(on: route, app: nil, logger: logger, nothingPersonal: nothingPersonal, step: step, ask: ask, recordingLive: recordingLive)
            guard let past = try await LoginFlow.pastFillSheet((sheet, screen), services: early) else { throw error }
            tree = past
            sheetDeclined = true
        }
        // The sheet holds the focus, so the read walked it alone and the app in front reads as android.
        if !sheetDeclined, nothingPersonal, SavePrompts.holdsFillDialog(tree), SavePrompts.fillDialog(in: tree) == nil,
           let beneath = await appBeneathSheet(on: route), let sheet = SavePrompts.fillDialog(in: tree, beneath: beneath) {
            try refuseDeniedApp(beneath, platform: route.device.platform)
            if let requiredApp, requiredApp != beneath {
                throw CLIError(
                    errorDescription: "\(beneath) is in front, not \(requiredApp) (--app), so nothing was typed. Bring \(requiredApp) to the front, then run login again.",
                    reason: .foregroundChanged
                )
            }
            let early = services(on: route, app: beneath, logger: logger, nothingPersonal: nothingPersonal, step: step, ask: ask, recordingLive: recordingLive)
            if let past = try await LoginFlow.pastFillSheet((sheet, tree), services: early) {
                tree = past
                sheetDeclined = true
            }
        }
        let app = try ForegroundAppLookup.identifier(in: tree, forLogin: true)
        try refuseDeniedApp(app, platform: route.device.platform)
        if let requiredApp, requiredApp != app {
            throw CLIError(
                errorDescription: "\(app) is in front, not \(requiredApp) (--app), so nothing was typed. Bring \(requiredApp) to the front, then run login again.",
                reason: .foregroundChanged
            )
        }
        let services = services(on: route, app: app, logger: logger, nothingPersonal: nothingPersonal, step: step, ask: ask, recordingLive: recordingLive)
        try await preflight(tree, services)
        let canonical: String
        let entry: LoginEntry
        do {
            // The login is chosen first, from its attributes alone, so nobody is asked to tick a box for a login that is not saved.
            keychainWillRead(app)
            defer { keychainDidRead() }
            canonical = try store.canonical(of: app)
            entry = try resolveLogin(requestedKey, where: filter, app: app, entries: try store.entries(app: canonical), device: route.device)
        }
        // The attributes say a login is password-only, so a missing --identity costs no Touch ID; the encrypted data still decides below.
        if needsIdentity, identity == nil, entry.context.passwordOnly {
            throw identityNeeded(key: entry.key, app: app, device: route.device, fill: filling, appArgument: route.appArgument)
        }
        if identity != nil, case .saved(let context) = entry.stored, !context.passwordOnly { throw identityReplaces(key: entry.key, app: app) }
        let turnstileWait = waitTurnstile.map(LoginFlow.TurnstileWait.init(seconds:))
        step("reading Turnstile", false)
        try await LoginFlow.preflight(tree, wait: turnstileWait, services: services)
        let saved: StoredLogin
        do {
            keychainWillRead(app)
            defer { keychainDidRead() }
            let reason = presenceReason(app: app, key: entry.key, device: route.device)
            var confirmed = false
            if entry.context.asksFirst(nothingPersonal: nothingPersonal) {
                try await PersonPresence.confirm(reason: reason)
                confirmed = true
            }
            saved = try stored(app: canonical, key: entry.key, foreground: app, store: store)
            if saved.asksFirst(nothingPersonal: nothingPersonal), !confirmed { try await PersonPresence.confirm(reason: reason) }
        }
        try requireConfirmedLink(saved, app: app, canonical: canonical, device: route.device)
        try requireDeviceScope(saved, key: entry.key, app: canonical, device: route.device, wholeDevice: nothingPersonal)
        let credential = try typedCredential(
            saved.credential, identity: identity, needsIdentity: needsIdentity, key: entry.key, app: app, device: route.device, fill: filling, appArgument: route.appArgument
        )
        return Gated(app: app, canonical: canonical, entry: entry, saved: saved, credential: credential, services: services, turnstileWait: turnstileWait, sheetDeclined: sheetDeclined)
    }

    /// What the flow reads and sends through. With no `app` yet, nothing that names the app is read.
    @MainActor
    static func services(
        on route: DeviceRouter.Route, app: String?, logger: OffsiderLogger, nothingPersonal: Bool,
        step: @escaping (_ what: String, _ shown: Bool) -> Void, ask: @escaping (String) -> Void, recordingLive: @escaping (DeviceLockKey) -> Bool
    ) -> LoginFlow.Services {
        let device = route.device
        return LoginFlow.Services(
            readTree: { try await route.backend.accessibilityTree(for: route.device) },
            typeText: { text, field in
                var typing = try Self.typingCommand(text: text, field: field, deviceID: route.device.rawValue)
                defer { typing.text = nil }
                try await typing.execute(on: route, progress: nil, logger: logger)
            },
            tap: { point, tree in
                let physical = try await route.backend.deviceCoordinates(for: [(x: point.x, y: point.y)], tree: tree, on: route.device)[0]
                try await route.backend.performTracked(.tapAt(x: physical.x, y: physical.y), on: route.device)
            },
            readTurnstile: { tree in await Turnstile.phase(in: tree, on: route) },
            hideKeyboard: { tree in try await Self.hideKeyboard(in: tree, on: route) },
            clock: .live,
            foregroundApp: { tree in try ForegroundAppLookup.identifier(in: tree, forLogin: true) },
            bundleForPID: ForegroundAppLookup.bundleIdentifier(pid:),
            hitTest: { point in
                guard route.device.platform == .ios, let tester = route.backend as? any PointHitTesting else { return nil }
                return try? await tester.hitTest(at: point, on: route.device, appPIDs: [])
            },
            noteDevice: { await route.noteNameForAsk() },
            turnstileWatch: Turnstile.waitCommand(app: route.allowance == nil ? nil : app),
            device: route.device.rawValue,
            savePrompt: { tree in
                guard let app else { return nil }
                return await Self.savePrompt(in: tree, app: app, on: route)
            },
            promptBehind: { error in
                guard let app else { return nil }
                return await Self.promptBehind(error, app: app, on: route)
            },
            declinesPrompts: nothingPersonal,
            readBehindSheet: { await Self.screenBehind(on: route) },
            fillSheet: { tree in await Self.fillSheet(in: tree, over: app ?? (route.backend as? any AppTargetSelecting)?.selectedApp(on: route.device), on: route) },
            declineTap: { point, tree in
                try await PhoneInput.$declinesSystemSheet.withValue(true) {
                    let physical = try await route.backend.deviceCoordinates(for: [(x: point.x, y: point.y)], tree: tree, on: route.device)[0]
                    try await route.backend.performTracked(.tapAt(x: physical.x, y: physical.y), on: route.device)
                }
            },
            step: step,
            ask: ask,
            refuseRecording: { try RecordingMarker.refuseTyping("a password", command: "login", on: device, recordingLive: recordingLive) },
            revealedSecrets: { await TreeCache.revealedSecrets(for: device, backend: route.backend) }
        )
    }

    /// The screen now. On a phone held to one app a system window stops the read, so it is made again as one that only looks, as `describe-ui` would; nil when neither reads.
    @MainActor
    static func screenBehind(on route: DeviceRouter.Route) async -> UITree? {
        do {
            return try await route.backend.accessibilityTree(for: route.device)
        } catch {
            guard error.isOtherAppInFront, route.device.isPhysicalAndroidDevice else { return nil }
            return try? await PhoneRead.$overSystemWindow.withValue(true, operation: { try await route.backend.accessibilityTree(for: route.device) })
        }
    }

    /// Android's saved-password sheet over the form: as the tree lists it with an app's window beneath; else, when the sheet holds the focus and the read walked it alone, over the app the window manager names beneath it, which must be `app` when one is known.
    @MainActor
    static func fillSheet(in tree: UITree, over app: String?, on route: DeviceRouter.Route) async -> SavePrompt? {
        if let listed = SavePrompts.fillDialog(in: tree) { return listed }
        guard SavePrompts.holdsFillDialog(tree), let beneath = await appBeneathSheet(on: route), app.map({ $0 == beneath }) ?? true else { return nil }
        return SavePrompts.fillDialog(in: tree, beneath: beneath)
    }

    /// The one app the system says a focused system window sits over; nil where the backend cannot say.
    @MainActor
    static func appBeneathSheet(on route: DeviceRouter.Route) async -> String? {
        guard route.device.platform == .android, let reader = route.backend as? any SystemWindowOwnerReading else { return nil }
        return try? await reader.appBeneathSystemWindow(on: route.device)
    }

    /// Simulators, emulators and test devices hold nothing personal, so a saved login types there without asking unless it is marked always; any other phone or tablet asks.
    @MainActor
    static func holdsNothingPersonal(_ route: DeviceRouter.Route, gate: DevicePolicyGate = .current) -> Bool {
        guard let allowance = route.allowance else { return !(route.device.isPhysicalAndroidDevice || route.device.isPhysicalIOSDevice) }
        return gate.policy().drivesWhole(allowance)
    }

    static let identityRule = "--identity must be the account's email or username: 1 to 254 characters the keyboard can type."

    /// What is typed: the saved login, or a password-only login's password with `--identity`, which never replaces a saved email or username.
    static func typedCredential(
        _ saved: LoginCredential, identity: String?, needsIdentity: Bool, key: String, app: String, device: DeviceID, fill: Bool, appArgument: String = ""
    ) throws -> LoginCredential {
        guard saved.isPasswordOnly else {
            guard identity == nil else { throw identityReplaces(key: key, app: app) }
            return saved
        }
        guard needsIdentity else { return saved }
        guard let identity else { throw identityNeeded(key: key, app: app, device: device, fill: fill, appArgument: appArgument) }
        guard let credential = saved.signingIn(as: identity) else { throw CLIError(errorDescription: "\(identityRule) Nothing was typed.", reason: .usage) }
        return credential
    }

    /// A password-only login saved no email or username, so the agent names the account; the hint never holds a real one.
    static func identityNeeded(key: String, app: String, device: DeviceID, fill: Bool, appArgument: String = "") -> CLIError {
        let name = key == LoginCredential.defaultAccountKey ? "" : " \(key)"
        let step = fill ? " --fill identity" : ""
        return CLIError(
            errorDescription: "The saved login \(LoginCredential.displayKey(key)) for \(app) is password-only, so it has no email or username to type. Pass --identity with the account's email. Nothing was typed.",
            reason: .usage,
            hint: "offsider login\(name)\(step) --identity '<email>'\(appArgument) --device \(device.rawValue)"
        )
    }

    /// `--identity` on a login with its own email or username, refused before the password is read when the attributes say so.
    static func identityReplaces(key: String, app: String) -> CLIError {
        CLIError(
            errorDescription: "The saved login \(LoginCredential.displayKey(key)) for \(app) has its own email or username, so --identity cannot replace it. Leave --identity out. Nothing was typed.",
            reason: .usage
        )
    }

    /// The keyboard's own way out. iOS: its hide key, or Done in the bar on top of the keys. Android: Back, only over docked keys, as over a toolbar Back goes to the app.
    @MainActor
    static func hideKeyboard(in tree: UITree, on route: DeviceRouter.Route) async throws {
        if route.device.platform == .android {
            // Read again just before the press: once the keys have gone, Back would go to the app.
            guard KeyboardDismiss.docksKeys(in: tree), KeyboardDismiss.docksKeys(in: try await route.backend.accessibilityTree(for: route.device)) else { return }
            try await route.backend.performTracked(.shortButtonPress(.back), on: route.device)
        } else if let point = KeyboardDismiss.closingControl(in: tree) {
            let physical = try await route.backend.deviceCoordinates(for: [(x: point.x, y: point.y)], tree: tree, on: route.device)[0]
            try await route.backend.performTracked(.tapAt(x: physical.x, y: physical.y), on: route.device)
        }
    }

    /// A save-password prompt over `app`. Android lists it in the tree, as an iPhone's runner may; a simulator's is another process's, found by a point read at the screen's middle, where its title sits, then rows below it for its decline control. Reading stops two rows of buttons down.
    @MainActor
    static func savePrompt(in tree: UITree, app: String, on route: DeviceRouter.Route) async -> SavePrompt? {
        // A simulator's tree never lists a system prompt, so a dialog it does list with that title is the app's own.
        if let listed = SavePrompts.android(in: tree, app: app) ?? (route.device.isPhysicalIOSDevice ? SavePrompts.ios(in: tree) : nil) { return listed }
        guard let viewport = tree.viewport, let tester = route.backend as? any PointHitTesting, !SystemPrompt.hosts(in: tree).isEmpty,
              let middle = try? await tester.hitTest(at: SystemPrompt.probePoint(in: viewport), on: route.device, appPIDs: SystemPrompt.pids(in: tree.roots)),
              SystemPrompt.isForeign(middle, in: tree.roots), let title = SystemPrompt.title(of: middle), SavePrompts.isIOSTitle(title), let frame = middle.frame else { return nil }
        var buttonRows = 0
        for row in SavePrompts.probeRows(below: frame, in: viewport) where buttonRows < 2 {
            var sawButton = false
            for point in row {
                guard let hit = try? await tester.quickHitTest(at: point, on: route.device), SystemPrompt.isForeign(hit, in: tree.roots) else { continue }
                if SavePrompts.isDecline(hit) {
                    return SavePrompt(title: title, declineLabel: hit.normalizedLabel, decline: hit.frame.map { $0.contains(point) ? $0.center : point } ?? point)
                }
                sawButton = sawButton || hit.role == .button
            }
            if sawButton { buttonRows += 1 }
        }
        return SavePrompt(title: title)
    }

    /// On a phone held to one app a read fails under a system window; a read that only looks names it, as `describe-ui` would.
    @MainActor
    static func promptBehind(_ error: any Error, app: String, on route: DeviceRouter.Route) async -> SavePrompt? {
        if (error as? any OffsiderFailure)?.reason == .systemPromptInFront { return SavePrompt(savesPassword: false, title: nil) }
        guard error.isOtherAppInFront, route.device.isPhysicalAndroidDevice,
              let tree = try? await PhoneRead.$overSystemWindow.withValue(true, operation: { try await route.backend.accessibilityTree(for: route.device) }),
              let window = tree.systemWindow else { return nil }
        return SavePrompts.android(in: tree, app: app) ?? SavePrompt(savesPassword: false, title: window.title)
    }

    /// The parsed `--where` tags. The usage error states the tag rule, or the clash with a name.
    static func whereTags(_ raw: [String], named: Bool) throws -> [LoginTag] {
        if named, !raw.isEmpty { throw ValidationError("Pass a name or --where, not both.") }
        return try raw.map { text in
            guard let tag = LoginTag(rawValue: text) else { throw ValidationError("--where \(LoginTag.problem(text) ?? LoginTag.rule)") }
            return tag
        }
    }

    /// The login a name, `--where` or the default picks; errors never show a username. `device` is nil for `credential status`.
    static func resolveLogin(_ name: String?, where filter: [LoginTag], app: String, entries: [LoginEntry], device: DeviceID?) throws -> LoginEntry {
        let requested = name.map { CredentialCommand.storedKey($0) ?? $0 }
        let deviceArgument = device.map { "--device \($0.rawValue)" } ?? "--device <id>"
        let wanted = filter.map(\.rawValue).joined(separator: " ")
        switch LoginSelection.resolve(entries: entries, name: requested, where: filter) {
        case .chosen(let entry):
            return entry
        case .missing(let key) where key == LoginCredential.defaultAccountKey && entries.isEmpty:
            throw noneSaved(app: app, device: device)
        case .missing(let key):
            throw CLIError(
                errorDescription: key == LoginCredential.defaultAccountKey
                    ? LoginDirectory.noUnnamedLogin(app: app, entries: entries)
                    : "No login named \(key) is saved for \(app).",
                reason: .commandFailed,
                hint: "offsider credential status --app \(app)"
            )
        case .noneSaved:
            throw noneSaved(app: app, device: device)
        case .noMatch(let all):
            throw CLIError(
                errorDescription: "No saved login for \(app) has every tag in --where \(wanted). Saved: \(listed(all)).",
                reason: .userNotFound,
                hint: "offsider credential status --app \(app) --json",
                users: all.map(FailureUser.init)
            )
        case .ambiguous(let matches):
            var hint = "offsider credential status --app \(app) --json"
            if let device, let refinement = LoginSelection.platformRefinement(matches, where: filter, platform: device.platform) {
                hint = "offsider login " + (filter + [refinement]).map { "--where \($0.rawValue)" }.joined(separator: " ") + " --device \(device.rawValue)"
            }
            throw CLIError(
                errorDescription: "\(matches.count) saved logins for \(app) have every tag in --where \(wanted): \(listed(matches)). Add a --where tag only one of them has, or pass its name.",
                reason: .userAmbiguous,
                hint: hint,
                users: matches.map(FailureUser.init)
            )
        case .noDefault(let all):
            let example = all.first { $0.key != LoginCredential.defaultAccountKey }?.name ?? "dev"
            throw CLIError(
                errorDescription: "Several logins are saved for \(app) (\(listed(all))) and none is the default. Pass the name or --where, for example offsider login \(example) \(deviceArgument).",
                reason: .userAmbiguous,
                hint: "offsider credential status --app \(app) --json",
                users: all.map(FailureUser.init)
            )
        }
    }

    /// The password is the person's to type, so the fix is theirs to run.
    private static func noneSaved(app: String, device: DeviceID?) -> CLIError {
        let command = "offsider credential add --app \(app)"
        return CLIError(
            errorDescription: "No login credential is saved for \(app)." + ErrorAudience.current.personStep(command),
            reason: .commandFailed,
            hint: command
        )
    }

    /// Up to five logins as `name (tags · about)`, then how many more.
    private static func listed(_ entries: [LoginEntry]) -> String {
        let shown = entries.prefix(5).map(LoginSelection.line).joined(separator: "; ")
        return entries.count > 5 ? "\(shown); and \(entries.count - 5) more" : shown
    }

    /// A parsed `type` command. The placeholder `x` is replaced before anything is typed, so the secret never enters the argument list.
    static func typingCommand(text: String, field: UINode, deviceID: String) throws -> Type {
        var arguments = ["--replace"]
        if let id = field.id, !id.isEmpty {
            arguments += ["--into-id", id]
        } else if let label = field.label, !label.isEmpty {
            arguments += ["--into-label", label]
        }
        arguments += ["x", "--device", deviceID]
        var typing = try Type.parse(arguments)
        typing.text = text
        return typing
    }

    private static func stored(app: String, key: String, foreground: String, store: any LoginCredentialStoring) throws -> StoredLogin {
        guard let stored = try store.loadStored(app: app, key: key) else {
            throw CLIError(errorDescription: "No login credential \(LoginCredential.displayKey(key)) is saved for \(foreground).", reason: .commandFailed)
        }
        return stored
    }

    /// Completes macOS's "offsider is trying to ..." and names the app, the login and the device, never the username.
    static func presenceReason(app: String, key: String, device: DeviceID) -> String {
        "type the saved login \(LoginCredential.displayKey(key)) into \(app) on \(device.rawValue)"
    }

    /// Browsers and system apps are never signed in to.
    static func refuseDeniedApp(_ app: String, platform: DevicePlatform) throws {
        guard let refusal = SystemAppDenyList.refusal(app, platform: platform) else { return }
        let next = SystemAppDenyList.category(of: app, platform: platform) == .managedUnreadable ? "Ask the administrator of this Mac." : "Bring the app under test to the front."
        throw CLIError(errorDescription: "\(refusal). Nothing was typed. \(next)", reason: .appNotAllowed)
    }

    /// A joined app id types a login only once a person confirmed the link, which `join` writes into the encrypted data.
    static func requireConfirmedLink(_ saved: StoredLogin, app: String, canonical: String, device: DeviceID) throws {
        guard canonical != app, !saved.links.contains(app) else { return }
        let command = "offsider credential join --app \(canonical) --device \(device.rawValue)"
        throw CLIError.personRequired(
            "\(app) shares the saved logins of \(canonical), but no person has confirmed that link, so nothing was typed."
                + ErrorAudience.current.personStep(command),
            hint: command, ask: PersonAsk.runInTerminal(command)
        )
    }

    /// A physical device takes only a login a person saved for any device, unless it is a test device, which holds nothing personal.
    static func requireDeviceScope(_ saved: StoredLogin, key: String, app: String, device: DeviceID, wholeDevice: Bool = false) throws {
        guard device.isPhysicalAndroidDevice || device.isPhysicalIOSDevice, saved.devices != .any, !wholeDevice else { return }
        let command = "offsider credential describe \(LoginCredential.displayKey(key)) --devices any --app \(app)"
        throw CLIError(
            errorDescription: "The saved login \(LoginCredential.displayKey(key)) for \(app) is for simulators and emulators only, and \(device.rawValue) is a physical device. "
                + "Nothing was typed." + ErrorAudience.current.personStep(command, agentTail: " if this login may be used there"),
            reason: .deviceNotAllowed,
            hint: command
        )
    }
}

/// What `--fill` asks for: which secret, the one field when named, whether to type over text, the app that must be in front, and a password-only login's email.
struct LoginFillRequest {
    var target: LoginFillTarget
    var intoID: String?
    var replace = false
    var app: String?
    var identity: String?
}

extension LoginFillTarget: ExpressibleByArgument {}

/// What `login` is doing now, read by the watchdog's own queue when it ends a hung run.
final class LoginStep: @unchecked Sendable {
    private let lock = NSLock()
    private var what = "reading the screen"

    var current: String { lock.withLock { what } }

    func set(_ step: String) {
        lock.withLock { what = step.prefix(1).lowercased() + step.dropFirst() }
    }
}
