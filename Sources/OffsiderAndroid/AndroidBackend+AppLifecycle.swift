import Foundation
import OffsiderCore

extension AndroidBackend: FirstUnlockReading {
    public func firstUnlockState(on id: DeviceID) async throws -> AwakeReading {
        let output = try await settingsShell(AndroidAwakeState.readScript + AndroidAwakeState.userStateScript, on: id.rawValue)
        guard let reading = AndroidAwakeState.parse(output) else { throw AndroidError.awakeStateUnreadable(id.rawValue, output: output) }
        return reading
    }
}

extension AndroidBackend: AppLaunchingWithInputs {
    public func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo {
        let package = try ExpoDevClient.validate(appID: app)
        try await prepare()
        let result = try await requireClient().shell(AndroidAppPackage.infoScript(package: package, process: process), on: id.rawValue, timeout: .seconds(20), label: "dumpsys package")
        guard let info = AndroidAppPackage.info(result.stdoutText, package: package) else {
            throw AndroidError.appNotInstalled(package, serial: id.rawValue)
        }
        return info
    }

    public func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch {
        try await launch(app, restart: restart, extras: [], on: id)
    }

    public func launchApp(_ app: String, inputs: AppLaunchInputs, on id: DeviceID) async throws -> AppLaunch {
        guard inputs.arguments.isEmpty else { throw AppLaunchInputError("--arg is iOS only; on Android pass --extra key=value.") }
        return try await launch(app, restart: true, extras: inputs.extras, on: id)
    }

    private func launch(_ app: String, restart: Bool, extras: [AppLaunchInputs.Extra], on id: DeviceID) async throws -> AppLaunch {
        let package = try ExpoDevClient.validate(appID: app)
        let (output, cut) = try await startShell(AndroidAppPackage.launchScript(package: package, restart: restart, extras: extras), on: id)
        let running = try requireInstalled(output, package: package, on: id)
        if AndroidAppPackage.hasNoLauncher(output) {
            throw AppLifecycleError(.noLauncher, "\(package) on \(id.rawValue) has no launcher activity, so it cannot be launched by itself. Open it with `offsider app open <link> --app \(package)`.")
        }
        let ready = AndroidAwakeState.screenReady(in: output)
        let (reply, unfinished) = try requireStarted(
            AndroidAppPackage.startReply(output), cut: cut, screenReady: ready, stopped: restart && running, package: package, on: id, what: "launch"
        )
        let started = AndroidAppPackage.start(in: output, launchState: reply.launchState, wasRunning: running, restarted: restart)
        return AppLaunch(
            app: package, start: started.start, restarted: restart, milliseconds: reply.totalTime, waitMilliseconds: reply.waitTime,
            launchState: reply.launchState, pid: started.pid, screenReady: ready, unfinished: unfinished
        )
    }

    /// `am force-stop` also cancels the app's notifications and alarms, as a person's Force stop does.
    public func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop {
        let package = try ExpoDevClient.validate(appID: app)
        let output = try await lifecycleShell(AndroidAppPackage.stopScript(package: package), package: package, on: id, label: "am force-stop")
        let wasRunning = try requireInstalled(output, package: package, on: id)
        var left = AndroidAppPackage.leftRunning(output)
        if left != false {
            left = try await AppStopConfirmation.wait(every: .milliseconds(100)) { (try? await self.isRunning(package, on: id)) ?? nil }
        }
        return AppStop(app: package, wasRunning: wasRunning, stopped: left.map(!))
    }

    /// One `pidof`; nil when it failed or its reply is not a list of ids.
    func isRunning(_ package: String, on id: DeviceID) async throws -> Bool? {
        let result = try await requireClient().shell("pidof \(ExpoDevClient.shellQuote(package))", on: id.rawValue, timeout: .seconds(5), label: "pidof")
        return AndroidAppPackage.processIDs(status: result.status, Substring(result.stdoutText)).map { !$0.isEmpty }
    }

    public func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch {
        let package = try ExpoDevClient.validate(appID: app)
        let link = try AppLink.validate(url)
        let (output, cut) = try await startShell(AndroidAppPackage.openScript(url: link, package: package, restart: restart), on: id)
        let running = try requireInstalled(output, package: package, on: id)
        let noScreen = AppLifecycleError(.linkNotHandled, "\(package) on \(id.rawValue) has no screen for this link, so Android opened nothing. Check the link's scheme and host against the app's intent filters.")
        let chooser = AppLifecycleError(.linkNotHandled, "Android showed a chooser, not \(package), on \(id.rawValue): more than one of the app's screens takes this link. Give one filter a higher priority, or send a link only one takes.")
        if AndroidAppPackage.hasNoActivity(output) { throw noScreen }
        if AndroidAppPackage.hasChooser(output) { throw chooser }
        let reply = AndroidAppPackage.startReply(output)
        let stopped = restart && running
        if reply.unresolved { throw noScreen.noting(stopped: stopped, app: package) }
        if reply.landedOnChooser(package) { throw chooser.noting(stopped: stopped, app: package) }
        if reply.landedOutside(package), let activity = reply.activity {
            throw AppLifecycleError(.linkNotHandled, "Android opened the link in \(TerminalText.quoted(TerminalText.line(activity, cap: 200))), not \(package), on \(id.rawValue). Send a link only \(package) takes, such as its own scheme.")
                .noting(stopped: stopped, app: package)
        }
        let ready = AndroidAwakeState.screenReady(in: output)
        let (started, unfinished) = try requireStarted(reply, cut: cut, screenReady: ready, stopped: stopped, package: package, on: id, what: "open the link in")
        let launch = AndroidAppPackage.start(in: output, launchState: started.launchState, wasRunning: running, restarted: restart)
        return AppLaunch(
            app: package, start: launch.start, restarted: restart, milliseconds: started.totalTime,
            launchState: started.launchState, pid: launch.pid, linkHandled: true, screenReady: ready, unfinished: unfinished
        )
    }

    private func startShell(_ script: String, on id: DeviceID) async throws -> (output: String, cut: AndroidError?) {
        try await prepare()
        let (result, cut) = try await requireClient().shellKeepingOutput(script, on: id.rawValue, timeout: .seconds(30), label: "am start")
        let output = result.stdoutText + result.stderrText
        if let cut, AndroidAppPackage.pids(in: output, before: true) == nil { throw cut }
        return (output, cut)
    }

    func lifecycleShell(_ script: String, package: String, on id: DeviceID, label: String) async throws -> String {
        try await prepare()
        let result = try await requireClient().shell(script, on: id.rawValue, timeout: .seconds(30), label: label)
        return result.stdoutText + result.stderrText
    }

    /// Whether the app was running before the script stopped or started it.
    func requireInstalled(_ output: String, package: String, on id: DeviceID) throws -> Bool {
        switch AndroidAppPackage.state(in: output) {
        case .notInstalled: throw AndroidError.appNotInstalled(package, serial: id.rawValue)
        case .installed(let running): return running
        case nil: throw AndroidError.adbCommandFailed(serial: id.rawValue, command: "pm path \(package)", detail: Self.firstLine(output))
        }
    }

    /// Behind a lock screen or a dark screen the app may never draw, so a wait that ran out there, Android's or Offsider's own (`cut`), is handed back as `unfinished` for the command, which reads the screen again, to blame one or the other.
    private func requireStarted(
        _ reply: AndroidAppPackage.StartReply, cut: AndroidError?, screenReady: Bool?, stopped: Bool, package: String, on id: DeviceID, what: String
    ) throws -> (reply: AndroidAppPackage.StartReply, unfinished: AppLifecycleError?) {
        let check = "Check with `offsider describe-ui --device \(id.rawValue)` before retrying."
        if let cut, reply.error == nil, reply.status == nil {
            let failed = cut.adding("\(package) may still be starting. \(check)" + (stopped ? " \(package) was stopped first." : ""))
            guard screenReady == false else { throw failed }
            return (reply, AppLifecycleError(.failed, failed.message, hint: failed.explicitHint))
        }
        if reply.error == nil, reply.status == "timeout" {
            let unfinished = AppLifecycleError(.failed, "`am start` stopped waiting for \(package) on \(id.rawValue), so it may still be starting. \(check)").noting(stopped: stopped, app: package)
            guard screenReady == false else { throw unfinished }
            return (reply, unfinished)
        }
        guard reply.error == nil, reply.status == "ok" else {
            let detail = reply.error ?? "status \(reply.status ?? "unknown")"
            let fix = detail.contains("not exported") ? " Android refused because that screen is not exported: export it, or check its intent filters." : ""
            throw AppLifecycleError(.failed, "Android did not \(what) \(package) on \(id.rawValue): \(TerminalText.line(detail, cap: 300)).\(fix)").noting(stopped: stopped, app: package)
        }
        return (reply, nil)
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "no output"
    }
}
