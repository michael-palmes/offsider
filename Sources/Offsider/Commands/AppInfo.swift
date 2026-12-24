import ArgumentParser
import Foundation
import OffsiderCore

struct AppInfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Show an installed app's version, build and install details.",
        discussion: """
        Reads one app only: `simctl appinfo` on a simulator, `devicectl device info apps --bundle-id` on an iPhone or \
        iPad, `dumpsys package <package>` on Android. Android adds the installer (com.android.vending is Google Play; \
        none for adb), first install and last update times, whether it is debuggable and, from Android 13, whether it \
        may post notifications. An iPhone app built and installed by a developer reads installer `developer`. \
        `running` and `pid` say whether its main process runs now (`pid` is null for none, or several on Android), \
        and `front` whether it is the app in front: Android adds the resumed `activity`, a simulator reads the front \
        app once, and an iPhone or iPad leaves `front` null while the app runs. Fields a platform does not report are \
        null in JSON.

        --memory adds what the running app uses, read only: on Android total PSS, Java heap, native heap and \
        resident size from `dumpsys meminfo <package>`; on a simulator the resident size of the app's process. It is \
        null when the app is not running, and on an iPhone or iPad.

        Examples:
          offsider app info --app com.example.app --device DEVICE_ID --json
          offsider app info --memory --app com.example.app --device emulator-5554 --json
        """
    )

    @OptionGroup
    var appOption: AppTargetOption

    @Flag(name: .customLong("memory"), help: "Also read the running app's memory (Android and simulators).")
    var memory = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: ReadDeviceOption

    func run() async throws {
        let route = try await DeviceRouter.route(deviceOption.id, logger: OffsiderLogger())
        let app = try AppTarget.resolve(appOption, route: route, command: "info")
        let read = try await Console.current.progress("Reading \(app)") { try await Self.read(app, memory: memory, route: route) }
        let info = read.info
        let text = json ? AppReport.info(info, memory: read.memory, on: route.device) : Self.lines(info, memory: read.memory)
        DevicePersonView.emit(text, json: json, person: Self.person(info, memory: read.memory), console: .current)
    }

    @MainActor
    static func read(_ app: String, memory: Bool = false, route: DeviceRouter.Route) async throws -> (info: AppInfo, memory: AppMemory??) {
        let backend = try AppTarget.backend(route, app: app)
        try await route.backend.prepare()
        let id = try await route.backend.requireBootedDevice(route.device).id
        let info = try await backend.appInfo(app, process: true, on: id)
        guard memory else { return (info, nil) }
        guard info.running != false, let reader = route.backend as? any AppMemoryReading else { return (info, .some(nil)) }
        return (info, .some(try await reader.appMemory(app, on: id)))
    }

    static func lines(_ info: AppInfo, memory: AppMemory?? = nil) -> String {
        var lines = ["\(info.app)" + (info.name.map { " (\(TerminalText.field($0)))" } ?? "")]
        for row in rows(info, memory: memory) { lines.append("  \(row.label): \(row.value)") }
        return lines.joined(separator: "\n")
    }

    static func person(_ info: AppInfo, memory: AppMemory?? = nil) -> [Block] {
        let title = info.name.map { TerminalText.field($0) } ?? info.app
        let fields = rows(info, memory: memory).map { Field($0.label, Table.Cell($0.value, untrusted: $0.untrusted)) }
        return [.header(Header(.app, title, info.name == nil ? [] : [info.app])), .fields(fields)]
    }

    /// Only what the platform reported, in a fixed order.
    static func rows(_ info: AppInfo, memory: AppMemory?? = nil) -> [(label: String, value: String, untrusted: Bool)] {
        let version = [info.version.map { TerminalText.field($0) }, info.build.map { "build \(TerminalText.field($0))" }].compactMap { $0 }
        var rows: [(label: String, value: String, untrusted: Bool)] = []
        if !version.isEmpty { rows.append(("Version", version.joined(separator: ", "), true)) }
        if let installer = info.installer { rows.append(("Installer", installerName(installer), true)) }
        if let date = info.firstInstalled { rows.append(("Installed", ProcessStamp.timestamp(date), false)) }
        if let date = info.lastUpdated { rows.append(("Updated", ProcessStamp.timestamp(date), false)) }
        if let notifications = info.notifications { rows.append(("Notifications", notifications ? "granted" : "denied", false)) }
        if let debuggable = info.debuggable { rows.append(("Build", debuggable ? "debuggable" : "release", false)) }
        if let running = info.running { rows.append(("Running", running ? (info.pid.map { "yes, pid \($0)" } ?? "yes") : "no", false)) }
        if let front = info.front {
            rows.append(("In front", front ? (info.activity.map { "yes, \(TerminalText.field($0))" } ?? "yes") : "no", front && info.activity != nil))
        }
        if let memory { rows.append(("Memory", memoryLine(memory), false)) }
        return rows
    }

    static func installerName(_ installer: String) -> String {
        switch installer {
        case "com.android.vending": return "Google Play (com.android.vending)"
        case "developer": return "a developer (Xcode or devicectl)"
        default: return TerminalText.field(installer)
        }
    }

    static func memoryLine(_ memory: AppMemory?) -> String {
        guard let memory else { return "not read (not running, or not on this device)" }
        let parts = [
            memory.totalPss.map { "PSS \($0) KB" }, memory.javaHeap.map { "Java heap \($0) KB" },
            memory.nativeHeap.map { "native heap \($0) KB" }, memory.resident.map { "resident \($0) KB" },
        ].compactMap { $0 }
        return parts.isEmpty ? "not read" : parts.joined(separator: ", ")
    }
}
