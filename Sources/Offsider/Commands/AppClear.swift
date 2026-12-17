import ArgumentParser
import Foundation
import OffsiderCore

struct AppClearCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clear",
        abstract: "Clear an Android app's data, so its next launch is a first launch.",
        discussion: """
        Deletes the app's data and caches and stops it (`pm clear`), keeping the app installed, so a run reaches a \
        true first launch. Android emulators and test devices only: a phone in personal use is refused before anything \
        is sent, and so is a copy an app store installed (Google Play, Galaxy Store, the Amazon Appstore or AppGallery), \
        on any device. An app with app guard rules (`offsider guard status`) asks a person at the Mac first, and under \
        OFFSIDER_UNATTENDED exits with person_required. Not on iOS: on a simulator, `app uninstall` then `app install` \
        starts it fresh.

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

/// `app clear`: Android's `pm clear` on an emulator or a test device, never over an app store's copy.
enum AppDataClear {
    /// Before routing, so iOS is refused without starting its stack.
    static func requireAndroid(_ id: String, app: String?) throws {
        let named = app ?? "<bundle-id>"
        switch DeviceIDClassifier.classify(id) {
        case .iosSimulator:
            let uninstall = "offsider app uninstall --app \(named) --device \(id)"
            throw CLIError(
                errorDescription: "app clear is Android only. Nothing was sent. On a simulator, `\(uninstall)`, then `offsider app install <App.app> --device \(id)`, starts the app fresh.",
                reason: .notSupported, hint: uninstall
            )
        case .iosDevice:
            throw CLIError(errorDescription: "app clear is Android only, and never runs on an iPhone or iPad. Nothing was sent.", reason: .notSupported)
        default:
            break
        }
    }

    /// Reads who installed the copy first and clears only when no app store did; a device that cannot say is left as it was.
    @MainActor
    static func clear(_ app: String, route: DeviceRouter.Route) async throws -> AppClear {
        guard let clearer = route.backend as? any AppDataClearing else {
            throw CLIError(errorDescription: "app clear is Android only, and \(route.device.rawValue) is not an Android device. Nothing was sent.", reason: .notSupported)
        }
        (route.backend as? any AppTargetSelecting)?.selectApp(app, on: route.device)
        try await route.backend.prepare()
        let id = try await route.backend.requireBootedDevice(route.device).id
        if let store = try await AppReinstall.store(of: app, on: id, backend: route.backend) {
            throw AppLifecycleError(
                .failed,
                "\(app) on \(id.rawValue) came from \(store), so its data may be someone's own, and Offsider will not clear it. Nothing was cleared. Install a debug or test build of \(app), then clear that."
            )
        }
        try await AppGuard.checkClear(app, device: id)
        return try await clearer.clearAppData(app, on: id)
    }
}
