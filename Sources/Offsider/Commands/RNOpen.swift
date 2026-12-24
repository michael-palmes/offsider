import ArgumentParser
import Foundation
import OffsiderCore

struct RNOpen: AsyncParsableCommand, UnlocksBeforeStart {
    static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: "Load an Expo dev client's bundle from Metro on this Mac and wait until the app is up.",
        discussion: """
        Checks that Metro answers on 127.0.0.1:<port>, sends the dev client its own link to that Metro \
        (exp+<slug>://expo-development-client/?url=..., or the app's own scheme when it registers no exp+ one), and waits until the launcher and the Bundling banner \
        are gone and --wait-id is on screen (without it, until the screen shows something and is still for a \
        second; an empty app window, as while the bundle loads, never counts). It resends \
        the link at most every 10 s, three times, while the launcher shows. Every 2 s it also checks the app's \
        process: one seen running and then gone or replaced on two checks a second apart is a crash. An Android \
        emulator reaches Metro at 10.0.2.2 unless an adb reverse maps the port. A USB phone needs that reverse: rn open \
        sets tcp:<port> tcp:<port> only when the person allowed --port in devices add and the Metro that answers runs \
        as this user (else exit 7, metro_port_not_allowed, or 9), and session stop removes it. \
        Exits 9 (metro_not_running) when Metro does not answer on 127.0.0.1, also when it answers only on ::1, 1 (rn_load_failed) \
        when the app shows a load error, 1 (app_crashed) when its process stops, naming the iOS crash report or \
        the Android exception class or signal, and 5 at --timeout. On Android it exits 7 (device_locked) once the link is \
        sent when a lock screen, a screen saver or a dark screen is in front, naming the step that clears it; on a phone \
        not unlocked since it started up nothing opens, and it exits the same way. --unlock clears the screen first, as \
        `offsider wake --unlock` does and with its refusals: it types the PIN or password saved with `offsider unlock-code \
        set` once, on an emulator or a test device only, and sends no link when the lock screen stays up. \
        It stops early with exit 5 when a screen \
        without --wait-id has been still for 15 s (naming the screen; one that keeps changing by itself, such as an \
        intro carousel, is watched until --timeout) or Expo's dev menu intro shows, 1 (person_required) \
        when a system prompt covers the app on an iOS simulator (it never answers one), and with the read's own \
        error when tree reads fail for 10 s (on Android, app_not_responding when the app in front has no window). \
        A tree read on a simulator or emulator that never returns ends it after 30 s (exit 1, device_unresponsive). \
        On a phone allowed for any app it reads only --bundle-id (--app is the same). --restart stops the app first (simctl \
        terminate or am force-stop), so the link opens it fresh; use it when a timeout reports a blank screen.

        Example:
          offsider rn open --port 8081 --bundle-id com.example.app --wait-id home-screen --device DEVICE_ID
        """
    )

    @Option(help: ArgumentHelp("Metro's port on this Mac.", valueName: "port"))
    var port: Int

    @Option(name: .customLong("bundle-id"), help: ArgumentHelp("The app's bundle ID on iOS or package on Android.", valueName: "bundle-id|package"), transform: AppID.parse)
    var bundleIDOption: String?

    @Option(name: .customLong("app"), help: ArgumentHelp("The same as --bundle-id.", valueName: "bundle-id|package"), transform: AppID.parse)
    var app: String?

    /// `--bundle-id`, or `--app` naming the same app; `validate` makes sure one is given.
    var bundleID: String { bundleIDOption ?? app ?? "" }

    @Option(help: ArgumentHelp("The dev client's link scheme, such as exp+my-app or the app's own; read from the app when it has exactly one.", valueName: "scheme"))
    var scheme: String?

    @Option(name: .customLong("wait-id"), help: ArgumentHelp("Wait until the element with this id is on screen.", valueName: "id"))
    var waitID: String?

    @Option(help: ArgumentHelp("Give up after this many seconds, from 10 to 900 (default 180); a first bundle can take minutes.", valueName: "seconds"))
    var timeout: Double = 180

    @Flag(help: "Stop the app before sending the link, so it opens fresh.")
    var restart = false

    @OptionGroup
    var unlockOption: LaunchUnlockOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    static let resendEvery: TimeInterval = 10
    static let maxResends = 3
    static let quietFor: TimeInterval = 1
    static let poll: Duration = .milliseconds(500)
    static let failingFor: TimeInterval = 10
    static let otherScreenFor: TimeInterval = 15
    static let coveredFor: TimeInterval = 1
    /// On iOS the dev menu's intro opens a moment after the bundle settles, so an app whose preferences still leave it to open is watched this much longer.
    static let introGrace: TimeInterval = 3

    struct Report: Equatable {
        var bundleID: String
        var url: String
        var host: String
        var port: Int
        var sends: Int
        var launcherSeen: Bool
        var waitID: String?
        var elapsedMs: Int
        var bundleMs: Int
        /// Offsider recorded a reverse for this port, set by this run or an earlier one, which `session stop` removes.
        var reverseRecorded = false
        /// Whether this run set the phone's adb reverse for the port.
        var reverseSet = false

        func jsonLine() -> String {
            ExpoDevClient.openReportJSONLine(
                bundleID: bundleID, url: url, host: host, port: port, sends: sends, launcherSeen: launcherSeen, waitID: waitID, elapsedMs: elapsedMs, bundleMs: bundleMs, reverseRecorded: reverseRecorded, reverseSet: reverseSet
            )
        }
    }

    func validate() throws {
        try AppID.requireOne(bundleID: bundleIDOption, app: app)
        guard (1...65_535).contains(port) else {
            throw ValidationError("--port must be from 1 to 65535; got \(port).")
        }
        if let scheme, scheme.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*$"#, options: .regularExpression) == nil {
            throw ValidationError("--scheme must be a URL scheme such as exp+my-app; got '\(scheme)'.")
        }
        guard timeout.isFinite, (10...900).contains(timeout) else {
            throw ValidationError("--timeout must be from 10 to 900 seconds; got \(timeout).")
        }
        try unlockOption.validate(for: deviceOption.id)
    }

    @MainActor
    func run() async throws {
        let logger = OffsiderLogger()
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: logger)
        let console = Console.current
        // Ctrl-C leaves a reverse this run set, so it is named on the way out, as a failure names it.
        let interrupt = route.device.isPhysicalAndroidDevice ? InterruptedExit { await noteReverseLeft(on: route) } : nil
        defer { interrupt?.invalidate() }
        let report = try await console.progress("Loading \(bundleID) from Metro") { try await open(on: route, metro: MetroStatus(), clock: .live) }
        let took = WaitLoop.seconds(Double(report.elapsedMs) / 1000)
        let sends = "\(report.sends) send\(report.sends == 1 ? "" : "s")"
        let remover = "`offsider session stop --device \(route.device.rawValue)`"
        let reverse = report.reverseSet ? "; set adb reverse tcp:\(port), which \(remover) removes" : report.reverseRecorded ? "; adb reverse tcp:\(port) stays set, which \(remover) removes" : ""
        let line = "✓ \(bundleID) loaded from Metro on port \(port) in \(took) (\(sends)\(report.launcherSeen ? ", launcher seen" : ""))\(reverse)"
        if json {
            console.data(report.jsonLine() + "\n")
            console.data(line + "\n", to: .err)
        } else {
            let details = "Port \(port), \(took), \(sends)" + (report.launcherSeen ? ", launcher seen" : "")
            let undo = report.reverseSet || report.reverseRecorded ? ["\(report.reverseSet ? "set" : "kept") adb reverse tcp:\(port); offsider session stop --device \(route.device.rawValue) removes it"] : []
            console.show(InputPersonView.receipt("\(bundleID) loaded from Metro", details: [details] + undo, agent: line + "\n"))
        }
    }

    /// A failed run leaves its reverse set, as a successful one does, so it says so. `watchdog` bounds each tree read.
    @MainActor
    func open(on route: DeviceRouter.Route, metro: MetroStatus, clock: PollClock, gate: DevicePolicyGate = .current, watchdog: DeviceWatchdog = DeviceWatchdog()) async throws -> Report {
        let device = route.device
        guard let opener = route.backend as? any ExpoDevClientOpening, !device.isPhysicalIOSDevice else {
            throw CLIError(errorDescription: "rn open works on iOS simulators and Android devices; \(device.rawValue) is a physical iPhone or iPad. Open the app's dev client link there yourself.", reason: .notSupported)
        }
        if let allowance = route.allowance { try gate.requireApp(bundleID, on: allowance) }
        try unlockOption.authorise(on: route, gate: gate)
        do {
            return try await load(opener, on: route, metro: metro, clock: clock, watchdog: watchdog)
        } catch {
            await noteReverseLeft(on: route)
            throw error
        }
    }

    /// Names a reverse recorded for this port, whichever run set it.
    @MainActor
    func noteReverseLeft(on route: DeviceRouter.Route) async {
        guard let setter = route.backend as? any MetroReverseSetting, route.device.isPhysicalAndroidDevice,
              await setter.recordedMetroPorts(on: route.device).contains(port) else { return }
        Console.current.notice(Self.reverseNotice(port: port, device: route.device))
    }

    static func reverseNotice(port: Int, device: DeviceID) -> Notice {
        let undo = "offsider session stop --device \(device.rawValue)"
        return .note("adb reverse tcp:\(port) stays set", agent: "adb reverse tcp:\(port) stays set on \(device.rawValue); `\(undo)` removes it.", see: undo, label: "Remove")
    }

    /// Checks Metro, sends the link, then polls the tree until the app is up; `metro` and `clock` let tests run without a network or real waits.
    @MainActor
    private func load(_ opener: any ExpoDevClientOpening, on route: DeviceRouter.Route, metro: MetroStatus, clock: PollClock, watchdog: DeviceWatchdog) async throws -> Report {
        let device = route.device
        // A phone allowed for any app reads only the app a command names.
        (route.backend as? any AppTargetSelecting)?.selectApp(bundleID, on: device)
        if let unreachable = await metro.unreachable(port: port) { throw unreachable }
        try await opener.prepare()
        if unlockOption.unlock {
            try await unlockOption.unlockFirst("rn open", try await route.backend.requireBootedDevice(device), on: route, then: "Loading \(bundleID) from Metro")
        }
        let url: String
        let host: String
        let reverseSet: Bool
        let reverseRecorded: Bool
        do {
            let chosen: String
            if let scheme {
                chosen = scheme
            } else {
                chosen = try await ScreenStateHint.starting("open \(bundleID)", on: route) { try ExpoDevClient.singleScheme(try await opener.devClientSchemes(bundleID, on: device), appID: bundleID) }
            }
            (host, reverseSet, reverseRecorded) = try await reachMetro(opener, route: route, metro: metro)
            url = ExpoDevClient.devClientURL(scheme: chosen, host: host, port: port)
        } catch let error as ExpoDevClientError {
            throw CLIError(errorDescription: error.message, reason: .expoDevClientFailed)
        }

        let sent = "Sent \(bundleID) its dev client link"
        let start = clock.now()
        let deadline = start + timeout
        var sends = 0
        var lastSend = start
        var firstSend: Date?
        var launcherSeen = false
        var quietSince: TimeInterval?
        var previous: AccessibilitySnapshot?
        var blank = false
        var bare = false
        var loading = false
        var appName: String??
        let liveness = route.backend as? any AppLivenessReading
        var watch = AppLivenessWatch()
        func send() async throws {
            let ready: Bool?
            do {
                ready = try await ScreenStateHint.starting("open \(bundleID)", on: route) { try await opener.openURL(url, appID: bundleID, on: device) }
            } catch let error as ExpoDevClientError {
                throw CLIError(errorDescription: error.message, reason: .expoDevClientFailed)
            }
            try await ScreenStateHint.requireUsable(after: sent, app: bundleID, ready: ready, on: route, sleep: clock.sleep)
            sends += 1
            lastSend = clock.now()
            firstSend = firstSend ?? Date()
            quietSince = nil
            previous = nil
        }
        func watchApp(_ tree: UITree?, force: Bool = false) async throws {
            guard let liveness else { return }
            let now = clock.now()
            guard force || watch.isDue(at: now) else { return }
            let reading = await liveness.appLiveness(bundleID, seen: watch.seen, tree: tree, mayList: watch.takeListing(at: now), on: device)
            guard case .crashed(let process) = watch.record(reading, at: now) else { return }
            let report = await liveness.crashReport(bundleID, process: process, since: firstSend ?? Date(), on: device)
            throw Self.crashed(bundleID, process: process, report: report, metro: "\(host):\(port)", device: device, appArgument: route.appArgument)
        }
        if restart {
            if case .running(let process) = await liveness?.appLiveness(bundleID, seen: nil, tree: nil, mayList: true, on: device) {
                watch.stopped = process
            }
            do {
                try await opener.stopApp(bundleID, on: device)
            } catch let error as ExpoDevClientError {
                throw CLIError(errorDescription: error.message, reason: .expoDevClientFailed)
            }
        }
        try await send()
        // An emulator's helper starts under its own bound, so each read below gets the read bound alone.
        try? await watchdog.guardingTreeStart(on: route)

        var failing: (since: TimeInterval, error: any Error)?
        var anyRead = false
        var shown: (name: String, since: TimeInterval)?
        var coveredSince: TimeInterval?
        var introPending: (pending: Bool, since: TimeInterval)?
        while clock.now() < deadline {
            try await clock.sleep(Self.poll)
            let readStart = clock.now()
            let tree: UITree
            do {
                tree = try await watchdog.guardingRead(of: device) { try await route.backend.accessibilityTree(for: device) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await watchApp(nil)
                let since = failing?.since ?? readStart
                failing = (since, error)
                if clock.now() - since >= Self.failingFor { throw await readFailure(error, failingFor: clock.now() - since, on: route) }
                continue
            }
            failing = nil
            anyRead = true
            try await watchApp(tree)
            blank = ExpoDevLauncher.isBlank(tree)
            bare = ExpoDevLauncher.isBare(tree)
            loading = ExpoDevLauncher.isLoading(tree)
            if let failure = ExpoDevLauncher.loadError(in: tree) {
                throw CLIError(
                    errorDescription: "\(bundleID) could not load its bundle from Metro on \(host):\(port): \(failure)",
                    reason: .rnLoadFailed,
                    hint: "offsider logs --rn\(route.appArgument) --device \(device.rawValue)"
                )
            }
            // Only the prompt for the link just sent, naming this app, is answered; any other is reported below.
            if ExpoDevLauncher.openLinkPrompt(in: tree) != nil, clock.now() - lastSend <= Self.resendEvery {
                if appName == nil { appName = .some(try? await (route.backend as? any AppLifecycleControlling)?.appInfo(bundleID, on: device).name) }
                if let name = appName ?? nil, let frame = ExpoDevLauncher.openLinkPrompt(in: tree, appName: name)?.frame {
                    let point = try await route.backend.deviceCoordinates(for: [(x: frame.center.x, y: frame.center.y)], tree: tree, on: device)[0]
                    try await route.backend.performTracked(.tapAt(x: point.x, y: point.y), on: device)
                    continue
                }
            }
            if ExpoDevLauncher.isLauncher(tree) {
                launcherSeen = true
                shown = nil
                if clock.now() - lastSend >= Self.resendEvery, sends <= Self.maxResends {
                    try await send()
                }
                continue
            }
            if loading {
                quietSince = nil
                shown = nil
                continue
            }
            let now = clock.now()
            let app = watch.hasPendingMiss ? nil : watch.seen
            let found = waitID.map { Verifier.isOnScreen($0, in: tree) } ?? false
            if !found, let cover = await watchdog.guardingRead(of: device, { await Self.cover(over: tree, app: app, on: route) }) {
                quietSince = nil
                previous = nil
                shown = nil
                let since = coveredSince ?? now
                coveredSince = since
                if now - since >= Self.coveredFor {
                    // A crash leaves the home screen in front, which is no prompt to ask about.
                    try await watchApp(tree, force: true)
                    if watch.hasPendingMiss { continue }
                    throw covered(by: cover, route: route)
                }
                continue
            }
            coveredSince = nil
            if let waitID {
                guard found else {
                    let name = blank || bare || Self.isForeign(tree, app: app) ? nil : Self.topElement(of: tree)
                    // A screen that moves on by itself, such as an intro carousel, may yet reach the id, so only a still one ends the wait.
                    let snapshot = AccessibilitySnapshot(tree: tree)
                    let still = previous.map { ChangeDetector().compare($0, snapshot) == .unchanged } ?? false
                    previous = snapshot
                    shown = name.map { (name: $0, since: shown?.name == $0 && still ? shown?.since ?? now : now) }
                    if let shown, now - shown.since >= Self.otherScreenFor {
                        throw otherScreen(shown.name, waitID: waitID, after: "the screen has been still for \(WaitLoop.seconds(Self.otherScreenFor)), so rn open stopped waiting", route: route)
                    }
                    continue
                }
            } else {
                guard !bare else {
                    quietSince = nil
                    previous = nil
                    continue
                }
                let snapshot = AccessibilitySnapshot(tree: tree)
                if let previous, ChangeDetector().compare(previous, snapshot) == .unchanged {
                    quietSince = quietSince ?? now
                } else {
                    quietSince = nil
                }
                previous = snapshot
                guard let since = quietSince, now - since >= Self.quietFor else { continue }
                // A screen gone still after a crash is the home screen, not the app.
                if !watch.readRecently(at: now, within: Self.quietFor) { try await watchApp(tree, force: true) }
                if watch.hasPendingMiss { continue }
            }
            if ExpoDevLauncher.isDevMenuIntro(tree) { throw covered(by: .devMenuIntro, route: route) }
            if introPending == nil {
                introPending = (await (route.backend as? any ExpoDevMenuIntroReading)?.devMenuIntroPending(bundleID, on: device) ?? false, now)
            }
            if let introPending, introPending.pending, now - introPending.since < Self.introGrace, now + Self.poll.timeInterval < deadline { continue }
            if waitID == nil { try await ScreenStateHint.requireUsable(after: sent, app: bundleID, ready: nil, on: route, sleep: clock.sleep) }
            return Report(
                bundleID: bundleID, url: url, host: host, port: port, sends: sends, launcherSeen: launcherSeen, waitID: waitID,
                elapsedMs: Int(((now - start) * 1000).rounded()), bundleMs: Int(((now - lastSend) * 1000).rounded()), reverseRecorded: reverseRecorded, reverseSet: reverseSet
            )
        }
        if let failing, !anyRead || clock.now() - failing.since >= Self.failingFor / 2 {
            throw await readFailure(failing.error, failingFor: clock.now() - failing.since, on: route)
        }
        if let waitID, let shown {
            throw otherScreen(shown.name, waitID: waitID, after: "it did not appear within \(WaitLoop.seconds(timeout))", route: route)
        }
        if loading || bare {
            let seen = loading
                ? "the Bundling banner was still showing, so the bundle is still loading. Try a longer --timeout."
                : "the app's window stayed empty, as it does while its bundle loads. Try a longer --timeout\(waitID == nil ? ", or pass --wait-id with an element of its first screen" : ""); if it never loads, run rn open again with --restart."
            throw CLIError(
                errorDescription: "\(bundleID) did not finish loading from Metro on \(host):\(port) within \(WaitLoop.seconds(timeout)): \(seen)",
                reason: .conditionNotMet,
                hint: "offsider describe-ui --summary\(route.appArgument) --device \(device.rawValue)"
            )
        }
        if blank {
            throw CLIError(
                errorDescription: "\(bundleID) did not finish loading from Metro on \(host):\(port) within \(WaitLoop.seconds(timeout)): the app showed a blank screen. Run rn open again with --restart to stop the app and open it fresh.",
                reason: .conditionNotMet,
                hint: restartCommand(device: device)
            )
        }
        throw CLIError(
            errorDescription: "\(bundleID) did not finish loading from Metro on \(host):\(port) within \(WaitLoop.seconds(timeout))\(launcherSeen ? "; the dev launcher was still showing" : "").",
            reason: .conditionNotMet,
            hint: "offsider describe-ui --summary\(route.appArgument) --device \(device.rawValue)"
        )
    }

    /// The host the device reaches Metro on; a phone without a reverse gets one only for an allowed port, and a dev client goes only to a Metro that runs as this user. A person's own reverse keeps working on a port not allowed; one Offsider set does not.
    @MainActor
    func reachMetro(_ opener: any ExpoDevClientOpening, route: DeviceRouter.Route, metro: MetroStatus) async throws -> (host: String, reverseSet: Bool, recorded: Bool) {
        let device = route.device
        do {
            let host = try await opener.metroHost(port: port, on: device)
            guard let setter = route.backend as? any MetroReverseSetting, let allowance = route.allowance, allowance.platform == .android else { return (host, false, false) }
            let recorded = await setter.recordedMetroPorts(on: device).contains(port)
            if recorded, let why = ManagedGate.refusal(.allowMetroReverse) {
                throw CLIError.managedPolicy(why, outcome: "Offsider did not use the adb reverse it set on \(device.rawValue); `offsider session stop --device \(device.rawValue)` removes it.")
            }
            if recorded, !allowance.metroPorts.contains(port) {
                let undo = "offsider session stop --device \(device.rawValue)"
                throw CLIError(
                    errorDescription: "\(device.rawValue) has the adb reverse Offsider set for port \(port), and port \(port) is no longer a Metro port allowed on \(allowance.name), so Offsider did not use it. `\(undo)` removes it.",
                    reason: .metroPortNotAllowed,
                    hint: undo
                )
            }
            guard await metro.ownedByThisUser(port) else { throw Self.notOwned(port: port, outcome: "so it did not send the app there") }
            return (host, false, recorded)
        } catch let error as ExpoDevClientError where error.kind == .noRoute {
            guard let setter = route.backend as? any MetroReverseSetting, let allowance = route.allowance, allowance.platform == .android else { throw error }
            try CLIError.requireManaged(.allowMetroReverse, outcome: "Offsider set no adb reverse on \(device.rawValue).")
            guard allowance.metroPorts.contains(port) else {
                let step = ErrorAudience.current.personStep("offsider devices add", agentTail: ", choose \(allowance.name) and Metro port \(port); an agent cannot allow a port")
                throw CLIError(
                    errorDescription: "\(device.rawValue) has no adb reverse for port \(port), and port \(port) is not a Metro port allowed on \(allowance.name), so Offsider set none.\(step)",
                    reason: .metroPortNotAllowed,
                    hint: "offsider devices add"
                )
            }
            guard await metro.ownedByThisUser(port) else { throw Self.notOwned(port: port, outcome: "so it set no adb reverse to it") }
            try await setter.addMetroReverse(port: port, on: device)
            return (try await opener.metroHost(port: port, on: device), true, true)
        }
    }

    static func notOwned(port: Int, outcome: String) -> CLIError {
        CLIError(
            errorDescription: "Offsider could not confirm that the Metro answering on 127.0.0.1:\(port) runs as this user (another user's, or it did not accept a connection within a second), \(outcome). Try again; if it repeats, start your own Metro (\(MetroStatus.startCommand(port: port))).",
            reason: .metroNotRunning,
            hint: MetroStatus.startCommand(port: port)
        )
    }

    static func shellWord(_ text: String) -> String {
        text.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil ? text : ExpoDevClient.shellQuote(text)
    }

    func restartCommand(device: DeviceID) -> String {
        "offsider rn open --port \(port) --bundle-id \(bundleID)\(scheme.map { " --scheme \($0)" } ?? "")\(waitID.map { " --wait-id \(Self.shellWord($0))" } ?? "") --restart --device \(device.rawValue)"
    }

    /// The read's own error; Android's `no_window` with an app in front on a usable screen is `app_not_responding`.
    @MainActor
    func readFailure(_ error: any Error, failingFor seconds: TimeInterval, on route: DeviceRouter.Route) async -> any Error {
        guard (error as? any OffsiderFailure)?.reason == .noWindow, let package = await AppNotResponding.frontApp(on: route) else { return error }
        guard package == bundleID else { return AppNotResponding.failure(package: package, route: route) }
        return CLIError(
            errorDescription: "\(bundleID) is in front on \(route.device.rawValue), but Android has listed no window for it for \(WaitLoop.seconds(seconds)), so the app is not responding. Run rn open again with --restart to stop it and open it fresh.",
            reason: .appNotResponding,
            hint: restartCommand(device: route.device)
        )
    }

    enum Cover {
        case devMenuIntro
        case prompt(SystemPrompt, buttons: [String])
        /// Another app's own screen: unlike SpringBoard's blank root, its application element carries the app's name.
        case otherApp(String, title: String?, buttons: [String])
    }

    /// What hides the app: the dev menu's intro, or on an iOS simulator a system prompt, which another process draws.
    @MainActor
    static func cover(over tree: UITree, app: AppProcess?, on route: DeviceRouter.Route) async -> Cover? {
        if ExpoDevLauncher.isDevMenuIntro(tree) { return .devMenuIntro }
        if isForeign(tree, app: app), let pid = SimulatorAppLiveness.applicationPID(in: tree), let alert = SystemPrompt.alert(in: tree) {
            if let name = tree.roots.first(where: { $0.role == .application })?.normalizedLabel { return .otherApp(name, title: alert.title, buttons: alert.buttons) }
            let process = await (route.backend as? any PointHitTesting)?.processName(of: pid, on: route.device)
            return .prompt(SystemPrompt(title: alert.title, process: process, pid: pid), buttons: alert.buttons)
        }
        return await SystemPromptProbe.find(in: tree, backend: route.backend, device: route.device).map { .prompt($0, buttons: []) }
    }

    /// True when an iOS tree comes from another process than the app's, as SpringBoard's does while it shows an alert.
    static func isForeign(_ tree: UITree, app: AppProcess?) -> Bool {
        guard let app, let pid = SimulatorAppLiveness.applicationPID(in: tree) else { return false }
        return pid != app.pid
    }

    /// The first element on screen with an id, else with a label, as tree output shows it.
    static func topElement(of tree: UITree) -> String? {
        let nodes = tree.roots.flatMap { $0.flattened() }.filter { node in
            node.role != .application && node.role != .window && (tree.viewport.map { node.frame?.isVisible(in: $0) == true } ?? true)
        }
        if let id = nodes.lazy.compactMap(\.normalizedID).first {
            return "id=\(TerminalText.field(id))"
        }
        let label = nodes.lazy.filter { $0.normalizedLabel != nil }.compactMap { OutputMasks.current.mask.shownLabel(of: $0) }.first
        return label.map { TerminalText.quoted(SelectorText.truncated($0)) }
    }

    @MainActor
    func covered(by cover: Cover, route: DeviceRouter.Route) -> CLIError {
        let device = route.device
        switch cover {
        case .devMenuIntro:
            return CLIError(
                errorDescription: "Expo's dev menu intro is over \(bundleID), so rn open stopped waiting. Run rn prepare once to mark it seen, then rn open again with --restart.",
                reason: .conditionNotMet,
                hint: "offsider rn prepare --bundle-id \(bundleID) --device \(device.rawValue)"
            )
        case .prompt(let prompt, let buttons):
            let choices = buttons.isEmpty ? "" : " (\(buttons.map { TerminalText.quoted(SelectorText.truncated($0)) }.joined(separator: ", ")))"
            // Only SpringBoard's own alert lists its buttons, and only that can be a permission prompt `alert` reads.
            let alert = "offsider alert show --app \(bundleID) --device \(device.rawValue)"
            let next = buttons.isEmpty
                ? "ask the user which to choose, answer it, then run rn open again."
                : "read it with `\(alert)`, answer it with alert's accept, deny or choose when it is \(bundleID)'s, then run rn open again."
            return CLIError(
                errorDescription: "\(bundleID) is behind \(prompt.summary)\(choices), so rn open stopped waiting. It never answers a system prompt: \(next)",
                reason: .personRequired,
                hint: buttons.isEmpty ? "offsider screenshot\(route.appArgument) --device \(device.rawValue)" : alert,
                ask: "Can you answer the system prompt on \(PersonAsk.devicePlaceholder)?"
            )
        case .otherApp(let name, let title, let buttons):
            let shown = ([title].compactMap { $0 } + buttons).map(Self.other).joined(separator: ", ")
            return CLIError(
                errorDescription: "Another app, \(Self.other(name)), is in front of \(bundleID)\(shown.isEmpty ? "" : ", showing \(shown)"), so rn open stopped waiting. Run rn open again with --restart to bring \(bundleID) to the front.",
                reason: .conditionNotMet,
                hint: restartCommand(device: device)
            )
        }
    }

    private static func other(_ name: String) -> String { TerminalText.quoted(SelectorText.truncated(name)) }

    @MainActor
    func otherScreen(_ name: String, waitID: String, after: String, route: DeviceRouter.Route) -> CLIError {
        CLIError(
            errorDescription: "\(bundleID) shows the screen with \(name), and --wait-id \(Self.shellWord(waitID)) is not on it: \(after). Pass --wait-id with an element of the screen the app opens on, or bring the app to that screen first.",
            reason: .conditionNotMet,
            hint: "offsider describe-ui --summary\(route.appArgument) --device \(route.device.rawValue)"
        )
    }

    static func crashed(_ bundleID: String, process: AppProcess, report: AppCrashReport?, metro: String, device: DeviceID, appArgument: String = "") -> CLIError {
        let detail = switch report {
        case .file(let path): " Crash report: \(path)"
        case .cause(let cause): " It stopped with \(cause)."
        case .pending(let directory): " Its crash report is not written yet; look in \(directory) for the newest one from pid \(process.pid)."
        case nil: ""
        }
        return CLIError(
            errorDescription: "\(bundleID) crashed while loading from Metro on \(metro): its process \(process.pid) stopped.\(detail)",
            reason: .appCrashed,
            hint: "offsider logs --rn\(appArgument) --device \(device.rawValue)"
        )
    }
}
