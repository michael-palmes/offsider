import Foundation
import OffsiderCore

/// `app install --reinstall`: past the two refusals only removing the app gets past, on an emulator or a test device, and never over an app store's copy.
enum AppReinstall {
    /// Installers whose copy may hold its owner's own account, so `--reinstall` never removes it.
    static let stores: [String: String] = [
        "com.android.vending": "Google Play",
        "com.sec.android.app.samsungapps": "Galaxy Store",
        "com.amazon.venezia": "the Amazon Appstore",
        "com.huawei.appmarket": "AppGallery",
    ]

    /// Before routing, so an iOS device is refused without starting its stack.
    static func requireAndroid(_ id: String, app: String?) throws {
        switch DeviceIDClassifier.classify(id) {
        case .iosSimulator:
            throw CLIError(errorDescription: "--reinstall is Android only. Nothing was sent. A simulator installs an older build over a newer one without it: run the same command without --reinstall.", reason: .usage)
        case .iosDevice:
            throw CLIError(
                errorDescription: "--reinstall is Android only. Nothing was sent. Run the same command without it; if the iPhone or iPad refuses the build, \(app.map { "`offsider app uninstall --app \($0) --device \(id)`" } ?? "`offsider app uninstall`") removes the app and its data first.",
                reason: .usage
            )
        default:
            break
        }
    }

    /// An emulator or a test device; a phone in personal use is refused before anything is sent, as its data is its owner's.
    @MainActor
    static func requireTestDevice(
        _ route: DeviceRouter.Route, action: String = "--reinstall", why: String = "deletes an app's data", otherwise: String = " Run the same command without --reinstall.",
        hint: String = "offsider devices status", ask: String? = nil, gate: DevicePolicyGate = .current
    ) throws {
        guard let allowance = route.allowance else { return }
        let policy = gate.policy()
        guard !policy.drivesWhole(allowance) else { return }
        let device = route.device.rawValue
        if let off = policy.testDeviceOff(allowance) {
            throw CLIError(errorDescription: "\(device) is a test device, but \(off), so \(action) is refused and nothing was sent. Ask the administrator of this Mac.", reason: .notSupported)
        }
        throw CLIError(
            errorDescription: "\(device) is in personal use, not a test device, and \(action) \(why), so it runs only on an emulator or a test device. Nothing was sent.\(otherwise)",
            reason: .notSupported, hint: hint, ask: ask
        )
    }

    static func dataLost(_ app: String, code: String) -> String {
        "Android would not install this build over the one there (\(code)), so Offsider removed \(app) and its data first."
    }

    /// The install; on a refusal only removal gets past, the app removed and installed again when `reinstall` allows it, and otherwise the way past named.
    @MainActor
    static func install(_ file: ApkFile, path: String, as app: String, route: DeviceRouter.Route, reinstall: Bool, gate: DevicePolicyGate = .current) async throws -> AppInstall {
        let backend = try AppTarget.manager(route, app: app)
        try await route.backend.prepare()
        let id = try await route.backend.requireBootedDevice(route.device).id
        let started = ContinuousClock.now
        let refusal: AppLifecycleError
        let code: String
        do {
            return try await backend.installApp(file, as: app, on: id)
        } catch let error as AppLifecycleError {
            guard let found = error.deviceCode, AppInstall.replaceRefusals.contains(found) else { throw error }
            refusal = error
            code = found
        }
        let device = route.device.rawValue
        let testDevice = route.allowance.map { gate.policy().drivesWhole($0) } ?? true
        let found: String? = if reinstall { try await store(of: app, on: id, backend: route.backend) } else if testDevice { (try? await store(of: app, on: id, backend: route.backend)) ?? nil } else { nil }
        if let store = found {
            throw refusal.adding(
                "\(app) on \(device) came from \(store), so its data may be someone's own, and Offsider will not remove it\(reinstall ? " for --reinstall" : ""). Install a build Android accepts over it, or ask its owner before `offsider app uninstall --app \(app) --device \(device)`.",
                hint: nil
            )
        }
        guard reinstall else {
            guard testDevice else {
                throw refusal.adding("Removing it deletes its data, which on a phone in personal use is its owner's call: install a build Android accepts, or ask them.", hint: nil)
            }
            let command = "offsider app install \(DeviceLeaseRules.shellQuoted(path)) --app \(app) --device \(device) --reinstall"
            throw refusal.adding("`--reinstall` removes it and its data, then installs this build: `\(command)`.", hint: command)
        }
        _ = try await backend.uninstallApp(app, on: id)
        do {
            var installed = try await backend.installApp(file, as: app, on: id)
            installed.reinstalledFor = code
            let elapsed = ContinuousClock.now - started
            installed.milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            return installed
        } catch {
            let again = error as? AppLifecycleError
            let reason = again?.message ?? OffsiderCommand.message(for: error)
            throw AppLifecycleError(
                .installFailed,
                "Offsider removed \(app) and its data from \(device) to get past \(code), but this build did not install either, so \(app) is not installed now. \(reason)",
                deviceCode: again?.deviceCode
            )
        }
    }

    /// The store that installed the copy there, read before anything is removed; a device that cannot say leaves it in place.
    @MainActor
    static func store(of app: String, on id: DeviceID, backend: any DeviceBackend) async throws -> String? {
        guard let reader = backend as? any AppLifecycleControlling else {
            throw AppLifecycleError(.installFailed, "Offsider cannot read who installed \(app) on \(id.rawValue), so it left it in place. Nothing changed.")
        }
        guard let installer = try await reader.appInfo(app, on: id).installer else { return nil }
        return stores[installer]
    }
}
