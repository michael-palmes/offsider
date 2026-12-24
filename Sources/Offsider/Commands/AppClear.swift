import ArgumentParser
import Foundation
import OffsiderCore

struct AppClearCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clear",
        abstract: "Clear an Android app's data, so its next launch is a first launch.",
        discussion: """
        Deletes the app's data and caches and stops it (`pm clear`), keeping the app installed, so a run reaches a \
        true first launch. Android emulators and test devices only, where it clears any app without asking, whatever \
        installed it and whether or not it has app guard rules; a phone in personal use is refused before anything is \
        sent. The device's sign-in record for the app goes too, so `credential status` shows nobody signed in. Not on iOS: on a simulator, `app uninstall` then `app install` starts it fresh.

        Example:
          offsider app clear --app com.example.app --device emulator-5554
        """
    )

    @OptionGroup
    var appOption: AppTargetOption

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    @MainActor
    func run() async throws {
        try AppDataClear.requireAndroid(deviceOption.id, app: appOption.bundleID)
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger())
        let app = try AppTarget.resolve(appOption, route: route, command: "clear")
        try AppReinstall.requireTestDevice(route, action: "app clear", otherwise: "")
        let result = try await Console.current.progress("Clearing \(app)'s data") {
            try await AppDataClear.clear(app, route: route)
        }
        DeviceActivityLedger.current.recordInput(on: route.device)
        let headline = "Cleared \(result.app)'s data"
        let text = json ? AppManagementReport.clear(result, on: route.device) : headline + (result.wasRunning ? ", and stopped it." : ".")
        DevicePersonView.emit(text, json: json, person: DevicePersonView.receipt(headline), console: .current)
    }
}

/// `app clear`: Android's `pm clear` on an emulator or a test device, for any app and without asking.
enum AppDataClear {
    /// Before routing, so iOS is refused without starting its stack.
    static func requireAndroid(_ id: String, app: String?) throws {
        switch DeviceIDClassifier.classify(id) {
        case .iosSimulator:
            let named = app.flatMap { try? ExpoDevClient.validate(appID: $0) }
            let uninstall = "offsider app uninstall --app \(named ?? "<bundle-id>") --device \(id)"
            throw CLIError(
                errorDescription: "app clear is Android only. Nothing was sent. On a simulator, `\(uninstall)`, then `offsider app install <App.app> --device \(id)`, starts the app fresh.",
                reason: .notSupported, hint: named == nil ? nil : uninstall
            )
        case .iosDevice:
            throw CLIError(errorDescription: "app clear is Android only, and never runs on an iPhone or iPad. Nothing was sent.", reason: .notSupported)
        default:
            break
        }
    }

    @MainActor
    static func clear(_ app: String, route: DeviceRouter.Route, tracker: SignInTracker = .live()) async throws -> AppClear {
        guard let clearer = route.backend as? any AppDataClearing else {
            throw CLIError(errorDescription: "app clear is Android only, and \(route.device.rawValue) is not an Android device. Nothing was sent.", reason: .notSupported)
        }
        (route.backend as? any AppTargetSelecting)?.selectApp(app, on: route.device)
        try await route.backend.prepare()
        let id = try await route.backend.requireBootedDevice(route.device).id
        let result = try await clearer.clearAppData(app, on: id)
        tracker.dataCleared(app: result.app, deviceID: id.rawValue)
        return result
    }
}
