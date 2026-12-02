import ArgumentParser
import Foundation
import OffsiderCore

struct AppStopCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop a running app.",
        discussion: """
        Ends the app's process: `am force-stop` on Android (which also clears its notifications and alarms, as \
        Settings' Force stop does), `simctl terminate` on a simulator, `devicectl device process terminate` on an \
        iPhone or iPad. Then it waits up to 5 s for the process to go: `stopped` is true once none is left, and a \
        process still there is exit 1 `state_not_reached`. An app that is not running is no error; the output says so.

        Example:
          offsider app stop --app com.example.app --device DEVICE_ID
        """
    )

    @OptionGroup
    var appOption: AppTargetOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    func run() async throws {
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger())
        let app = try AppTarget.resolve(appOption, route: route, command: "stop")
        let stop = try await Console.current.progress("Stopping \(app)") { try await Self.stop(app, route: route) }
        await DeviceActivityLedger.current.recordInput(on: route.device)
        let text = try Self.report(stop, json: json, on: route.device)
        let headline = stop.wasRunning == false ? "\(app) was not running" : (stop.stopped == true ? "Stopped \(app), no process left" : "Stopped \(app), end not read")
        DevicePersonView.emit(text, json: json, person: DevicePersonView.receipt(headline), console: .current)
    }

    @MainActor
    static func stop(_ app: String, route: DeviceRouter.Route) async throws -> AppStop {
        let backend = try AppTarget.backend(route, app: app)
        try await route.backend.prepare()
        let id = try await route.backend.requireBootedDevice(route.device).id
        return try await backend.terminateApp(app, on: id)
    }

    /// The result to print, or a failure when a process of the app outlived the wait.
    static func report(_ stop: AppStop, json: Bool, on device: DeviceID) throws -> String {
        if stop.stopped == false {
            let seconds = Int(AppStopConfirmation.within.components.seconds)
            let check = "offsider app info --app \(stop.app) --device \(device.rawValue)"
            throw AppLifecycleError(
                .stillRunning,
                "\(stop.app) still had a process on \(device.rawValue) \(seconds) s after the stop. Check it with `\(check)`, then stop it again.",
                hint: check
            )
        }
        return json ? AppReport.stop(stop, on: device) : line(stop)
    }

    static func line(_ stop: AppStop) -> String {
        let ended = stop.stopped == true ? "; no process is left." : "; Offsider could not read whether its process ended."
        switch stop.wasRunning {
        case true?: return "Stopped \(stop.app)\(ended)"
        case false?: return "\(stop.app) was not running; nothing to stop."
        case nil: return "Stopped \(stop.app), if it was running\(ended)"
        }
    }
}
