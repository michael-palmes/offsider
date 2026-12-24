import ArgumentParser
import Foundation
import OffsiderCore

struct DeviceSettingsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-settings",
        abstract: "Read the device settings a test run checks, all at once.",
        discussion: """
        Read only: it takes no device lock and changes nothing. It reads a fixed list, never a setting you name: \
        appearance, text size, Android's font scale, its three animation scales, reduce motion, increase contrast, \
        high contrast text, colour inversion, colour correction and its mode, stay awake, whether the screen is on, \
        and Android's auto-rotate and the rotation it holds. \
        `--json` prints every key, null where the platform does not report it.

        Android reads them all in one round trip. An iOS simulator reports appearance, text size, reduce motion, \
        increase contrast and colour inversion; an iPhone or iPad, appearance and text size.

        Examples:
          offsider device-settings --device DEVICE_ID
          offsider device-settings --device DEVICE_ID --json
        """
    )

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: DeviceOption

    func run() async throws {
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: OffsiderLogger(), locking: false)
        let console = Console.current
        let (snapshot, id) = try await console.progress("Reading device settings") {
            try await route.backend.prepare()
            let id = try await route.backend.requireBootedDevice(route.device).id
            return (try await Self.read(on: id, backend: route.backend), id)
        }
        let output = Self.output(snapshot, json: json, on: id)
        DevicePersonView.emit(output.text, json: json, person: output.person, notices: output.notices, console: console)
    }

    @MainActor
    static func read(on id: DeviceID, backend: any DeviceBackend) async throws -> DeviceSettingsSnapshot {
        guard let reader = backend as? any DeviceSettingsReading else {
            throw CLIError(errorDescription: "device-settings is not available for \(id.rawValue).", reason: .notSupported)
        }
        return try await reader.deviceSettings(on: id)
    }

    static func output(_ snapshot: DeviceSettingsSnapshot, json: Bool, on id: DeviceID) -> (text: String, person: [Block], notices: [Notice]) {
        let text = json ? DeviceSettingsReport.snapshot(snapshot, on: id) : DeviceSettingsReport.snapshotLines(snapshot)
        let unread = DeviceSettingsReport.unreadableNote(snapshot, on: id).map { note in
            Notice.warning("Some settings read in an unknown form", agent: note)
        }
        return (text, person(snapshot), unread.map { [$0] } ?? [])
    }

    /// One row per setting the device reported; an unread one shows as unknown.
    static func person(_ snapshot: DeviceSettingsSnapshot) -> [Block] {
        let rows = DeviceSetting.allCases.compactMap { setting -> Field? in
            if let value = snapshot[setting] { return Field(setting.label, Table.Cell(value.display)) }
            return snapshot.unreadable.contains(setting) ? Field(setting.label, Table.Cell("unknown")) : nil
        }
        return rows.isEmpty ? DevicePersonView.reading("Device settings", "none reported") : [.fields(rows)]
    }
}
