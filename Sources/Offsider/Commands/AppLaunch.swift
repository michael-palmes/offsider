import ArgumentParser
import Foundation
import OffsiderCore

struct AppLaunchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an installed app, or bring it to the front.",
        discussion: """
        Starts the app as a tap on its icon does: a running app comes to the front (a warm start), a stopped one \
        starts afresh (cold). --restart, or its other name --cold, stops it first, so the start is always cold. Android \
        starts its launcher activity with `am start -W`, and --json gives its TotalTime (milliseconds), WaitTime \
        (waitMilliseconds) and LaunchState; an iPhone or iPad uses `devicectl device process \
        launch`, a simulator `simctl launch`. A locked iPhone refuses with device_locked. The start returns before \
        the first screen can be used: --wait-for <id> then waits, as `wait --id` does, until that element is on screen \
        and holds still, within --timeout (default 10 s), and exits 5 if it never does.

        Examples:
          offsider app launch --cold --json --app com.example.app --device DEVICE_ID
          offsider app launch --restart --wait-for home-title --app com.example.app --device DEVICE_ID
        """
    )

    @OptionGroup
    var appOption: AppTargetOption

    @Flag(name: [.customLong("restart"), .customLong("cold")], help: "Stop the app first, so it starts cold.")
    var restart = false

    @OptionGroup
    var readyOption: LaunchReadyOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    func run() async throws {
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger())
        let app = try AppTarget.resolve(appOption, route: route, command: "launch")
        let launch = try await Console.current.progress(restart ? "Restarting \(app)" : "Launching \(app)") {
            let backend = try await AppTarget.backend(route, app: app)
            try await route.backend.prepare()
            let id = try await route.backend.requireBootedDevice(route.device).id
            return try await backend.launchApp(app, restart: restart, on: id)
        }
        await DeviceActivityLedger.current.recordInput(on: route.device)
        let ready = try await readyOption.waitUntilReady(on: route, app: app)
        let verb = restart ? "Restarted" : "Launched"
        let text = json
            ? AppReport.launch(launch, action: "launch", ready: ready?.report, on: route.device)
            : AppTarget.launchLine(verb, launch, ready: ready?.line)
        DevicePersonView.emit(text, json: json, person: DevicePersonView.receipt("\(verb) \(app)", aside: AppTarget.launchAside(launch), [ready?.line]), console: .current)
        try await LaunchReadyOption.finish(ready, on: route)
    }
}
