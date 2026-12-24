import Foundation
import OffsiderCore

/// One app's shell scripts and the parsers for what they print; each script names the package and nothing else.
enum AndroidAppPackage {
    static let marker = "offsider:"
    static let zoneMarker = "offsider: zone"

    static let processesMarker = "offsider: processes"
    static let topMarker = "offsider: top"

    /// The package's dump, then its processes, then the resumed activity only while one runs, so an app that is not running pays no `dumpsys activity`.
    static func infoScript(package: String, process: Bool) -> String {
        let quoted = ExpoDevClient.shellQuote(package)
        let installed = "dumpsys package \(quoted); echo '\(zoneMarker)'; getprop persist.sys.timezone; getprop ro.build.version.sdk"
        guard process else { return installed }
        return installed + "; o=$(pidof \(quoted) 2>/dev/null); echo \"\(processesMarker) $? $o\"; "
            + "if [ -n \"$o\" ]; then echo \"\(topMarker) $(\(topRead))\"; fi"
    }

    static let topRead = "dumpsys activity activities | grep -m1 -E '^ *(topResumedActivity|mResumedActivity|ResumedActivity)'"

    /// After `am force-stop`, whether a process of the app is left, read in the same round trip.
    static let afterStopMarker = "offsider: after"

    /// `pidof`'s ids by its exit status: status 0 with ids, or 1 with none; nil for a failed `pidof` or anything that is not a list of positive ids.
    static func processIDs(status: Int32, _ text: Substring) -> [Int]? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let ids = words.compactMap { Int($0) }.filter { $0 > 0 }
        guard ids.count == words.count else { return nil }
        switch status {
        case 0: return ids.isEmpty ? nil : ids
        case 1: return ids.isEmpty ? ids : nil
        default: return nil
        }
    }

    /// A script line's `<status> <ids>`, as `echo "<marker> $? $o"` prints it after `o=$(pidof ...)`.
    static func processIDs(line text: Substring) -> [Int]? {
        let words = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = words.first, let status = Int32(first) else { return nil }
        return processIDs(status: status, words.count > 1 ? words[1] : "")
    }

    /// Running, its one pid (nil for several), front and the resumed activity, from the info script's last lines; nil members where it printed none.
    static func process(_ output: String, package: String) -> (running: Bool?, pid: Int?, front: Bool?, activity: String?) {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let index = lines.lastIndex(where: { $0 == processesMarker || $0.hasPrefix(processesMarker + " ") }),
              let ids = processIDs(line: lines[index].dropFirst(processesMarker.count)) else { return (nil, nil, nil, nil) }
        guard !ids.isEmpty else { return (false, nil, false, nil) }
        let pid = ids.count == 1 ? ids[0] : nil
        let top = lines[(index + 1)...].last { $0.hasPrefix(topMarker) }.map { String($0.dropFirst(topMarker.count)) }
        guard let top else { return (true, pid, nil, nil) }
        guard let component = AndroidForeground.component(top) else {
            return (true, pid, top.trimmingCharacters(in: .whitespaces).isEmpty ? false : nil, nil)
        }
        let parts = component.split(separator: "/", maxSplits: 1).map(String.init)
        let front = parts[0] == package
        return (true, pid, front, front ? parts[1] : nil)
    }

    /// Whether the app is installed and running, then the optional stop, so one round trip answers both.
    static func preamble(_ quoted: String, stop: Bool) -> String {
        """
        p=\(quoted)
        [ -n "$(pm path "$p" 2>/dev/null)" ] || { echo '\(marker) not-installed'; exit 0; }
        if pidof "$p" >/dev/null 2>&1; then echo '\(marker) running'; else echo '\(marker) stopped'; fi
        \(stop ? "am force-stop \"$p\"" : ":")
        """
    }

    /// The launcher's own intent and flags, so a running app's task comes to the front as a tap on its icon brings it; no launcher stops nothing.
    static func launchScript(package: String, restart: Bool, extras: [AppLaunchInputs.Extra] = []) -> String {
        let extraWords = extras.map { " --es \(ExpoDevClient.shellQuote($0.key)) \(ExpoDevClient.shellQuote($0.value))" }.joined()
        return AndroidAwakeState.screenScript + "\n" + preamble(ExpoDevClient.shellQuote(package), stop: false) + """

        c=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$p" 2>/dev/null | tail -n 1)
        case "$c" in "$p"/*) ;; *) echo '\(marker) no-launcher'; exit 0 ;; esac
        \(restart ? "am force-stop \"$p\"" : ":")
        wait
        \(pidLine(before: true))
        am start -W -f 0x10200000 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER\(extraWords) -n "$c"
        \(pidLine(before: false))
        """
    }

    static let pidsBeforeMarker = "offsider: pids-before"
    static let pidsAfterMarker = "offsider: pids-after"

    /// The app's process ids just before and just after `am start`, so a new process reads as cold whatever Android's `LaunchState` says.
    static func pidLine(before: Bool) -> String {
        "echo \"\(before ? pidsBeforeMarker : pidsAfterMarker) $(pidof \"$p\" 2>/dev/null)\""
    }

    /// The ids a pid line printed; nil when the line is missing, as when the script stopped early.
    static func pids(in output: String, before: Bool) -> Set<Int>? {
        let marker = before ? pidsBeforeMarker : pidsAfterMarker
        for line in output.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where line == marker || line.hasPrefix(marker + " ") {
            return Set(line.dropFirst(marker.count).split(separator: " ").compactMap { Int($0) })
        }
        return nil
    }

    static func stopScript(package: String) -> String {
        preamble(ExpoDevClient.shellQuote(package), stop: true) + "\n" + afterStopLine
    }

    static let afterStopLine = "o=$(pidof \"$p\" 2>/dev/null); echo \"\(afterStopMarker) $? $o\""

    /// Whether a process was left after the stop script's force-stop; nil when the line is missing or unreadable.
    static func leftRunning(_ output: String) -> Bool? {
        let line = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0 == afterStopMarker || $0.hasPrefix(afterStopMarker + " ") }
        return line.flatMap { processIDs(line: $0.dropFirst(afterStopMarker.count)) }.map { !$0.isEmpty }
    }

    /// The trailing package limits the intent to that app; the link is single-quoted, so `&`, `?` and `;` reach it whole. A restart asks Android first, so a link it would refuse or send to a chooser stops nothing.
    static func openScript(url: String, package: String, restart: Bool) -> String {
        let link = ExpoDevClient.shellQuote(url)
        let stop = restart ? """

        c=$(cmd package resolve-activity --brief -a android.intent.action.VIEW -d \(link) "$p" 2>/dev/null | tail -n 1)
        case "$c" in "$p"/*) ;; "No activity found"*) echo '\(marker) no-activity'; exit 0 ;; *\(resolverActivity)*) echo '\(marker) chooser'; exit 0 ;; esac
        am force-stop "$p"
        """ : ""
        return AndroidAwakeState.screenScript + "\n" + preamble(ExpoDevClient.shellQuote(package), stop: false) + stop + """

        wait
        \(pidLine(before: true))
        am start -W -a android.intent.action.VIEW -d \(link) "$p"
        \(pidLine(before: false))
        """
    }

    private static let resolverActivity = "ResolverActivity"

    enum State: Equatable {
        case notInstalled
        case installed(running: Bool)
    }

    /// The preamble's line; nil when the script printed none, as when the shell failed.
    static func state(in output: String) -> State? {
        for line in output.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch line {
            case "\(marker) not-installed": return .notInstalled
            case "\(marker) running": return .installed(running: true)
            case "\(marker) stopped": return .installed(running: false)
            default: continue
            }
        }
        return nil
    }

    static func hasNoLauncher(_ output: String) -> Bool {
        hasMarker("no-launcher", in: output)
    }

    /// A `--restart` link Android knows no screen for; nothing was stopped.
    static func hasNoActivity(_ output: String) -> Bool {
        hasMarker("no-activity", in: output)
    }

    /// A `--restart` link that would land on Android's chooser; nothing was stopped.
    static func hasChooser(_ output: String) -> Bool {
        hasMarker("chooser", in: output)
    }

    private static func hasMarker(_ name: String, in output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == "\(marker) \(name)" }
    }

    /// What `am start -W` printed: its `Status`, `Activity`, `LaunchState` (Android 10 and later), `TotalTime`, `WaitTime`, and its first `Error:` or exception line.
    struct StartReply: Equatable {
        var status: String?
        var activity: String?
        var launchState: String?
        var totalTime: Int?
        var waitTime: Int?
        var error: String?

        var unresolved: Bool { error?.contains("unable to resolve Intent") == true }

        /// `Activity:` names another package than `package`; absent says nothing, as Android can leave it out.
        func landedOutside(_ package: String) -> Bool {
            activity.map { !$0.hasPrefix("\(package)/") } ?? false
        }

        /// Android's own chooser, not one of the app's screens that happens to share its name.
        func landedOnChooser(_ package: String) -> Bool {
            landedOutside(package) && activity?.contains(resolverActivity) == true
        }
    }

    static func startReply(_ output: String) -> StartReply {
        var reply = StartReply()
        var afterException = false
        for line in output.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("Status:") {
                reply.status = value(after: "Status:", in: line)
            } else if line.hasPrefix("Activity:") {
                reply.activity = value(after: "Activity:", in: line)
            } else if line.hasPrefix("LaunchState:") {
                reply.launchState = value(after: "LaunchState:", in: line)?.split(separator: " ").first.map(String.init).flatMap { $0.allSatisfy(\.isLetter) ? $0 : nil }
            } else if line.hasPrefix("TotalTime:") {
                // 0 when the app was already in front and nothing started.
                reply.totalTime = value(after: "TotalTime:", in: line).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            } else if line.hasPrefix("WaitTime:") {
                reply.waitTime = value(after: "WaitTime:", in: line).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            } else if line.hasPrefix("Error:"), reply.error == nil {
                reply.error = line
            } else if line.hasPrefix("Exception occurred") {
                afterException = true
            } else if reply.error == nil, afterException || line.hasPrefix("java.lang.") && line.contains("Exception") {
                reply.error = line
            }
        }
        return reply
    }

    /// A process id after the start that was not there before is a cold start; without both lists, `LaunchState` when Android named one (`UNKNOWN` when the app was already in front), else whether the process was running before.
    static func start(launchState: String?, wasRunning: Bool, restarted: Bool, pidsBefore: Set<Int>? = nil, pidsAfter: Set<Int>? = nil) -> AppStart {
        if restarted { return .cold }
        if let pidsBefore, let pidsAfter, !pidsAfter.isEmpty {
            return pidsAfter.isSubset(of: pidsBefore) ? .warm : .cold
        }
        switch launchState?.uppercased() {
        case "COLD": return .cold
        case "WARM", "HOT", "RELAUNCH": return .warm
        default: return wasRunning ? .warm : .cold
        }
    }

    /// The start and, when one process is listed after it, that process's id, from a launch or open script's output.
    static func start(in output: String, launchState: String?, wasRunning: Bool, restarted: Bool) -> (start: AppStart, pid: Int?) {
        let after = pids(in: output, before: false)
        let start = start(launchState: launchState, wasRunning: wasRunning, restarted: restarted, pidsBefore: pids(in: output, before: true), pidsAfter: after)
        return (start, after.flatMap { $0.count == 1 ? $0.first : nil })
    }

    private static func value(after prefix: String, in line: String) -> String? {
        let rest = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    // MARK: dumpsys package

    /// The package's own section of `dumpsys package <pkg>`, nil when it has none; local times without the device's zone are left out.
    static func info(_ output: String, package: String) -> AppInfo? {
        let parts = output.components(separatedBy: "\n\(zoneMarker)\n")
        let dump = parts[0]
        let tail = parts.count > 1 ? parts[1].split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) } : []
        let zone = tail.first.flatMap { $0.isEmpty ? nil : TimeZone(identifier: $0) }
        let sdk = tail.count > 1 ? Int(tail[1]) : nil
        guard let section = section(of: package, in: dump) else { return nil }
        var info = AppInfo(app: package)
        var notificationsSeen = false
        for raw in section {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("versionName=") {
                info.version = info.version ?? rest(of: line, after: "versionName=")
            } else if line.hasPrefix("versionCode=") {
                info.build = info.build ?? line.split(separator: " ").first.map { String($0.dropFirst("versionCode=".count)) }
            } else if line.hasPrefix("installerPackageName=") {
                info.installer = info.installer ?? rest(of: line, after: "installerPackageName=")
            } else if line.hasPrefix("firstInstallTime=") {
                info.firstInstalled = info.firstInstalled ?? date(rest(of: line, after: "firstInstallTime="), zone: zone)
            } else if line.hasPrefix("lastUpdateTime=") {
                info.lastUpdated = info.lastUpdated ?? date(rest(of: line, after: "lastUpdateTime="), zone: zone)
            } else if line.hasPrefix("flags=["), info.debuggable == nil {
                info.debuggable = line.split(separator: " ").contains("DEBUGGABLE")
            } else if line.hasPrefix("android.permission.POST_NOTIFICATIONS: granted="), !notificationsSeen {
                notificationsSeen = true
                info.notifications = line.contains("granted=true")
            }
        }
        if let sdk, sdk < 33 { info.notifications = nil }
        (info.running, info.pid, info.front, info.activity) = process(output, package: package)
        return info
    }

    /// The lines under `Package [<pkg>]`, the first such header after `Packages:`, up to the next line indented no deeper.
    static func section(of package: String, in dump: String) -> [Substring]? {
        let lines = dump.split(separator: "\n", omittingEmptySubsequences: false)
        let header = "Package [\(package)]"
        let packages = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "Packages:" } ?? lines.startIndex
        guard let start = lines[packages...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(header) }) else { return nil }
        let indent = lines[start].prefix { $0 == " " }.count
        var body: [Substring] = []
        for line in lines[(start + 1)...] {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if line.prefix(while: { $0 == " " }).count <= indent { break }
            body.append(line)
        }
        return body
    }

    private static func rest(of line: String, after prefix: String) -> String? {
        let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty || value == "null" ? nil : value
    }

    private static func date(_ text: String?, zone: TimeZone?) -> Date? {
        guard let text, let zone else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)
    }
}
