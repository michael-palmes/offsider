import Foundation
import OffsiderCore

extension AndroidBackend: ExpoDevClientPreparing {
    /// Stops the app first: a running app keeps its preferences in memory and would write the old values back.
    public func prepareExpoDevClient(_ appID: String, on id: DeviceID) async throws {
        let serial = id.rawValue
        let package = try ExpoDevClient.validate(appID: appID)
        try await prepare()
        let client = try requireClient()

        let path = try await client.shell(ExpoDevClient.androidPathCommand(package: package), on: serial, label: "pm path")
        guard ExpoDevClient.androidIsInstalled(pmPathOutput: path.stdoutText) else {
            throw ExpoDevClient.androidNotInstalled(package: package, serial: serial)
        }
        let probe = try await client.shell("run-as \(package) true", on: serial, label: "run-as \(package)")
        if let error = ExpoDevClient.androidRunAsError(package: package, output: probe.stdoutText + probe.stderrText) {
            throw error
        }
        let dump = try await client.shell(ExpoDevClient.androidPackageDumpCommand(package: package), on: serial, timeout: .seconds(20), label: "dumpsys package")
        guard ExpoDevClient.androidIsDevClient(packageDump: dump.stdoutText) else {
            throw ExpoDevClient.androidNotDevClient(package: package)
        }
        _ = try await client.shell(ExpoDevClient.androidForceStopCommand(package: package), on: serial, label: "am force-stop")

        let write = try await client.shell(ExpoDevClient.androidWriteCommand(package: package), on: serial, label: "run-as \(package)")
        let output = write.stdoutText + write.stderrText
        if let error = ExpoDevClient.androidRunAsError(package: package, output: output) {
            throw error
        }
        guard write.status == 0, ExpoDevClient.androidPrefsConfirmed(write.stdoutText) else {
            let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "exit status \(write.status)"
            throw ExpoDevClientError(.writeFailed, "Could not write the Expo dev menu preferences of \(package) on \(serial): \(line)")
        }
    }
}

extension AndroidBackend: ExpoDevClientOpening {
    public func devClientSchemes(_ appID: String, on id: DeviceID) async throws -> [String] {
        let package = try ExpoDevClient.validate(appID: appID)
        try await prepare()
        let client = try requireClient()
        let path = try await client.shell(ExpoDevClient.androidPathCommand(package: package), on: id.rawValue, label: "pm path")
        guard ExpoDevClient.androidIsInstalled(pmPathOutput: path.stdoutText) else {
            throw ExpoDevClient.androidNotInstalled(package: package, serial: id.rawValue)
        }
        let dump = try await client.shell(ExpoDevClient.androidPackageDumpCommand(package: package), on: id.rawValue, timeout: .seconds(20), label: "dumpsys package")
        let expo = ExpoDevClient.schemes(fromPackageDump: dump.stdoutText)
        guard expo.isEmpty else { return expo }
        var own: [String] = []
        for scheme in ExpoDevClient.ownSchemes(fromPackageDump: dump.stdoutText).prefix(Self.ownSchemesChecked) {
            let resolved = try await client.shell(ExpoDevClient.androidResolveCommand(scheme: scheme, package: package), on: id.rawValue, label: "cmd package resolve-activity")
            if ExpoDevClient.androidResolves(resolved.stdoutText, package: package) { own.append(scheme) }
        }
        return own
    }

    private static var ownSchemesChecked: Int { 8 }

    /// Reads `adb reverse` only; `addMetroReverse` is the one place Offsider sets one.
    public func metroHost(port: Int, on id: DeviceID) async throws -> String {
        try await prepare()
        let isEmulator: Bool
        if case .androidSerial = DeviceIDClassifier.classify(id.rawValue) { isEmulator = true } else { isEmulator = false }
        let listing: String
        do {
            listing = try await requireClient().deviceQuery("reverse:list-forward", on: id.rawValue)
        } catch {
            // An emulator has 10.0.2.2 either way; on a phone a failed read says nothing about whether a reverse is there.
            guard isEmulator else { throw error }
            listing = ""
        }
        guard let host = ExpoDevClient.androidMetroHost(reverseList: listing, port: port, isEmulator: isEmulator) else {
            if let other = MetroReverse.mappings(listing).first(where: { $0.phone == "tcp:\(port)" }) {
                throw ExpoDevClientError(
                    .reverseMismatch,
                    "\(id.rawValue) has an adb reverse from its port \(port) to \(other.mac) on this Mac, not to Metro on port \(port), so Offsider left it alone. Ask the user to remove it (adb -s \(id.rawValue) reverse --remove tcp:\(port)), then try again."
                )
            }
            throw ExpoDevClientError(.noRoute, "\(id.rawValue) is a phone with no adb reverse for port \(port), so it cannot reach Metro on this Mac.")
        }
        return host
    }

    public func stopApp(_ appID: String, on id: DeviceID) async throws {
        let package = try ExpoDevClient.validate(appID: appID)
        try await prepare()
        _ = try await requireClient().shell(ExpoDevClient.androidForceStopCommand(package: package), on: id.rawValue, label: "am force-stop")
    }

    /// Sends the link while the screen is read, and exits with `am start`'s own status.
    nonisolated static func devClientScript(url: String, package: String) -> String {
        "\(AndroidAwakeState.screenScript) \(ExpoDevClient.androidOpenCommand(url: url, package: package)); r=$?; wait; exit $r"
    }

    public func openURL(_ url: String, appID: String, on id: DeviceID) async throws -> Bool? {
        let package = try ExpoDevClient.validate(appID: appID)
        try await prepare()
        let result = try await requireClient().shell(Self.devClientScript(url: url, package: package), on: id.rawValue, timeout: .seconds(30), label: "am start")
        guard result.status == 0, !result.stdoutText.contains("Error:") else {
            let line = (result.stdoutText + result.stderrText).split(whereSeparator: \.isNewline).first { $0.contains("Error") }.map(String.init) ?? "exit status \(result.status)"
            throw ExpoDevClientError(.writeFailed, "Could not open the dev client link in \(package) on \(id.rawValue): \(line)")
        }
        return AndroidAwakeState.screenReady(in: result.stdoutText)
    }
}
