import ArgumentParser
import Foundation
import OffsiderCore

struct AppLaunchCommand: AsyncParsableCommand, AuditsAction {
    static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an installed app, or bring it to the front.",
        discussion: """
        Starts the app as a tap on its icon does: a running app comes to the front (a warm start), a stopped one \
        starts afresh (cold). --restart, or its other name --cold, stops it first, so the start is always cold. Android \
        starts its launcher activity with `am start -W`, and --json gives its TotalTime (milliseconds), WaitTime \
        (waitMilliseconds) and LaunchState; an iPhone or iPad uses `devicectl device process \
        launch`, a simulator `simctl launch`. A locked iPhone refuses with device_locked. An Android app started behind a \
        lock screen, a screen saver or a dark screen is still started, but the command exits 7 with device_locked and \
        the step that clears the screen; on a phone not unlocked since it started up nothing opens, and it exits the same \
        way. The start returns before \
        the first screen can be used: --wait-for <id> then waits, as `wait --id` does, until that element is on screen \
        and holds still, within --timeout (default 10 s), and exits 5 if it never does.

        --arg (iOS process arguments) and --extra key=value (Android string extras) choose a debug or fixture build's \
        test mode, and always start it cold. Refused on a phone in personal use and on a copy an app store installed. \
        Their values are never printed or recorded: an evidence run shows <redacted>, and a test device's audit record \
        reads `app launch arg` or `app launch extra`.

        Examples:
          offsider app launch --cold --json --app com.example.app --device DEVICE_ID
          offsider app launch --restart --wait-for home-title --app com.example.app --device DEVICE_ID
          offsider app launch --arg -SeedFixture --arg YES --app com.example.app --device SIMULATOR_UDID
          offsider app launch --extra mode=fixture --app com.example.app --device emulator-5554
        """
    )

    @OptionGroup
    var appOption: AppTargetOption

    @Flag(name: [.customLong("restart"), .customLong("cold")], help: "Stop the app first, so it starts cold.")
    var restart = false

    @Option(name: .customLong("arg"), parsing: .unconditionalSingleValue, help: ArgumentHelp("A process argument for an iOS debug or fixture build (repeatable); starts it cold.", valueName: "value"))
    var arguments: [String] = []

    @Option(name: .customLong("extra"), parsing: .unconditionalSingleValue, help: ArgumentHelp("A string extra for an Android debug or fixture build (repeatable); starts it cold.", valueName: "key=value"))
    var extras: [String] = []

    @OptionGroup
    var readyOption: LaunchReadyOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    /// The test-mode options the launch carried, by name only: `--arg <redacted>` is recorded as `app launch arg`.
    var auditedAction: String? {
        let named = (arguments.isEmpty ? [] : ["arg"]) + (extras.isEmpty ? [] : ["extra"])
        return named.isEmpty ? nil : named.joined(separator: " ")
    }

    func validate() throws {
        do {
            _ = try AppLaunchInputs.parse(arguments: arguments, extras: extras)
        } catch let error as AppLaunchInputError {
            throw ValidationError(error.message)
        }
    }

    @MainActor
    func run() async throws {
        let inputs = try AppLaunchInputs.parse(arguments: arguments, extras: extras)
        try AppLaunchSteering.requirePlatform(inputs, deviceOption.id)
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger())
        let app = try AppTarget.resolve(appOption, route: route, command: "launch")
        if !inputs.isEmpty { try AppLaunchSteering.requireTestDevice(route) }
        let cold = restart || !inputs.isEmpty
        let launch = try await Console.current.progress(cold ? "Restarting \(app)" : "Launching \(app)") {
            let backend = try await AppTarget.backend(route, app: app)
            try await route.backend.prepare()
            let id = try await route.backend.requireBootedDevice(route.device).id
            return try await ScreenStateHint.starting("launch \(app)", on: route) {
                guard !inputs.isEmpty else { return try await backend.launchApp(app, restart: restart, on: id) }
                return try await AppLaunchSteering.launch(app, inputs: inputs, backend: backend, on: id)
            }
        }
        await DeviceActivityLedger.current.recordInput(on: route.device)
        let verb = cold ? "Restarted" : "Launched"
        try await ScreenStateHint.requireUsable(after: "\(verb) \(app)", launch: launch, on: route)
        let ready = try await readyOption.waitUntilReady(on: route, app: app)
        let text = json
            ? AppReport.launch(launch, action: "launch", ready: ready?.report, on: route.device)
            : AppTarget.launchLine(verb, launch, ready: ready?.line)
        DevicePersonView.emit(text, json: json, person: DevicePersonView.receipt("\(verb) \(app)", aside: AppTarget.launchAside(launch), [ready?.line]), console: .current)
        try await LaunchReadyOption.finish(ready)
    }
}

/// `app launch --arg` and `--extra`: test modes for a debug or fixture build, never for a store copy or a phone in personal use.
enum AppLaunchSteering {
    /// Before routing, so the wrong platform's flag is refused without starting its stack.
    static func requirePlatform(_ inputs: AppLaunchInputs, _ id: String) throws {
        let platform = DeviceIDClassifier.classify(id).platform
        if platform == .android, !inputs.arguments.isEmpty {
            throw CLIError(errorDescription: "--arg is iOS only. Nothing was sent. On Android pass each value as --extra key=value.", reason: .usage)
        }
        if platform == .ios, !inputs.extras.isEmpty {
            throw CLIError(errorDescription: "--extra is Android only. Nothing was sent. On iOS pass each value as --arg.", reason: .usage)
        }
    }

    @MainActor
    static func requireTestDevice(_ route: DeviceRouter.Route, gate: DevicePolicyGate = .current) throws {
        try AppReinstall.requireTestDevice(route, action: "--arg and --extra", why: "steer an app into a test mode", otherwise: " Run the same command without them.", gate: gate)
    }

    /// On Android reads who installed the copy first and refuses an app store's; an iPhone refuses a copy it did not build itself.
    @MainActor
    static func launch(_ app: String, inputs: AppLaunchInputs, backend: any AppLifecycleControlling, on id: DeviceID) async throws -> AppLaunch {
        guard let steering = backend as? any AppLaunchingWithInputs else {
            throw CLIError(errorDescription: "\(id.rawValue) cannot take --arg or --extra. Nothing was sent.", reason: .notSupported)
        }
        if id.platform == .android, let store = try await AppReinstall.store(of: app, on: id, backend: backend) {
            throw AppLifecycleError(
                .failed,
                "\(app) on \(id.rawValue) came from \(store), and Offsider starts only a debug or test build with --extra. Nothing was sent. Install a debug or test build of \(app), then retry."
            )
        }
        do {
            return try await steering.launchApp(app, inputs: inputs, on: id)
        } catch let error as AppLaunchInputError {
            throw CLIError(errorDescription: error.message, reason: .usage)
        } catch {
            let message = error.localizedDescription
            let redacted = inputs.redacting(message)
            guard redacted != message else { throw error }
            throw CLIError(errorDescription: redacted, reason: .commandFailed)
        }
    }
}
