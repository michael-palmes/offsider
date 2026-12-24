import Foundation

/// Optional capability: marking an Expo dev client's first-launch intro as seen before the app starts.
@MainActor
public protocol ExpoDevClientPreparing: DeviceBackend {
    func prepareExpoDevClient(_ appID: String, on id: DeviceID) async throws
}

/// Optional capability: sending an Expo dev client the link that loads a bundle from Metro.
@MainActor
public protocol ExpoDevClientOpening: DeviceBackend {
    /// The link schemes that open the installed app's dev client: its `exp+` schemes, else its own that resolve `<scheme>://expo-development-client/`.
    func devClientSchemes(_ appID: String, on id: DeviceID) async throws -> [String]
    /// The host the device reaches Metro on: loopback, or the emulator's alias for the Mac.
    func metroHost(port: Int, on id: DeviceID) async throws -> String
    /// Returns, on Android, whether the screen was on with no lock screen over the app as the link was sent; nil where it was not read, as on iOS, or could not be.
    @discardableResult
    func openURL(_ url: String, appID: String, on id: DeviceID) async throws -> Bool?
    /// Stops the app, as `rn prepare` does, so the next link opens it fresh; an app that is not running is no error.
    func stopApp(_ appID: String, on id: DeviceID) async throws
}

/// Optional capability: whether an app's preferences still leave Expo's dev menu intro to open; nil when they cannot be read.
@MainActor
public protocol ExpoDevMenuIntroReading: DeviceBackend {
    func devMenuIntroPending(_ appID: String, on id: DeviceID) async -> Bool?
}

/// Optional capability: the `adb reverse` a USB phone needs to reach Metro, set only after the caller checked the person allowed the port.
@MainActor
public protocol MetroReverseSetting: DeviceBackend {
    /// Maps the phone's `tcp:<port>` to the Mac's same port and records it for `session stop`; refuses anything but a USB phone.
    func addMetroReverse(port: Int, on id: DeviceID) async throws
    /// The ports Offsider recorded on this phone for its current connection, which `session stop` removes.
    func recordedMetroPorts(on id: DeviceID) async -> [Int]
}

public struct ExpoDevClientError: Error, CustomStringConvertible, LocalizedError, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case invalidAppID
        case notInstalled
        case releaseBuild
        case notDebuggable
        case notDevClient
        case writeFailed
        case noScheme
        case noRoute
        /// A reverse on the phone's port maps to another port on the Mac.
        case reverseMismatch
        /// A ceiling the organisation forced refuses the reverse.
        case managedPolicy
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

/// expo-dev-menu's preferences: `EXDevMenuIsOnboardingFinished` hides the intro, `EXDevMenuShowsAtLaunch` the menu it opens at launch.
public enum ExpoDevClient {
    public static let iosOnboardingKey = "EXDevMenuIsOnboardingFinished"
    public static let iosShowsAtLaunchKey = "EXDevMenuShowsAtLaunch"
    /// The resource bundle expo-dev-menu ships in a dev client, at the top of the app or inside a framework.
    public static let iosDevMenuBundle = "EXDevMenu.bundle"

    public static let androidPreferencesFile = "shared_prefs/expo.modules.devmenu.sharedpreferences.xml"
    public static let androidOnboardingKey = "isOnboardingFinished"
    public static let androidShowsAtLaunchKey = "showsAtLaunch"

    /// A bundle ID or Android package: dot-separated letters, digits, hyphens (iOS only) and underscores (Android only). Padding is refused, as the allowance and deny-list compare the exact id.
    public static func validate(appID: String) throws -> String {
        guard appID.range(of: #"\A[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+\z"#, options: .regularExpression) != nil else {
            throw ExpoDevClientError(.invalidAppID, "\(TerminalText.quoted(appID)) is not a bundle ID or package name such as com.example.app.")
        }
        return appID
    }

    // MARK: iOS

    public static func iosAppContainerArguments(udid: String, bundleID: String, container: String) -> [String] {
        ["simctl", "get_app_container", udid, bundleID, container]
    }

    /// Stops a running app, which would otherwise write its old preferences back; simctl fails harmlessly when it is not running.
    public static func iosTerminateArguments(udid: String, bundleID: String) -> [String] {
        ["simctl", "terminate", udid, bundleID]
    }

    /// `defaults` addresses the app's own plist by path, as a simctl spawn of the bundle ID would write the device-wide domain instead.
    public static func iosDefaultsWriteArguments(udid: String, dataContainer: String, bundleID: String) -> [[String]] {
        let domain = iosPreferencesDomain(dataContainer: dataContainer, bundleID: bundleID)
        return [
            ["simctl", "spawn", udid, "defaults", "write", domain, iosOnboardingKey, "-bool", "YES"],
            ["simctl", "spawn", udid, "defaults", "write", domain, iosShowsAtLaunchKey, "-bool", "NO"],
        ]
    }

    public static func iosDefaultsReadArguments(udid: String, dataContainer: String, bundleID: String) -> [String] {
        ["simctl", "spawn", udid, "defaults", "read", iosPreferencesDomain(dataContainer: dataContainer, bundleID: bundleID)]
    }

    public static func iosPreferencesDomain(dataContainer: String, bundleID: String) -> String {
        URL(fileURLWithPath: dataContainer).appendingPathComponent("Library/Preferences/\(bundleID)").path
    }

    /// The intro opens until `EXDevMenuIsOnboardingFinished` is 1, as `rn prepare` writes it.
    public static func iosIntroPending(_ defaultsOutput: String) -> Bool {
        !defaultsOutput.contains("\(iosOnboardingKey) = 1;")
    }

    /// `defaults read` prints `EXDevMenuIsOnboardingFinished = 1;` and `EXDevMenuShowsAtLaunch = 0;` once both are written.
    public static func iosDefaultsConfirmed(_ output: String) -> Bool {
        output.contains("\(iosOnboardingKey) = 1;") && output.contains("\(iosShowsAtLaunchKey) = 0;")
    }

    /// Classifies an installed app from what its bundle holds.
    public static func iosBundleError(bundleID: String, hasDevMenu: Bool, hasEmbeddedBundle: Bool) -> ExpoDevClientError? {
        if hasDevMenu { return nil }
        if hasEmbeddedBundle {
            return ExpoDevClientError(
                .releaseBuild,
                "\(bundleID) is a Release build (it embeds main.jsbundle and has no Expo dev menu). Install a Debug build of an app that uses expo-dev-client."
            )
        }
        return ExpoDevClientError(
            .notDevClient,
            "\(bundleID) is not an Expo dev client (no \(iosDevMenuBundle)), so it has no dev menu intro to skip. Plain React Native debug builds need no preparing."
        )
    }

    public static func iosNotInstalled(bundleID: String, udid: String) -> ExpoDevClientError {
        ExpoDevClientError(
            .notInstalled,
            "\(bundleID) is not installed on simulator \(udid). Install the Debug build first (`offsider app install <path/to/App.app> --app \(bundleID) --device \(udid)`), then run rn prepare before launching it."
        )
    }

    // MARK: Android

    public static func androidPathCommand(package: String) -> String {
        "pm path \(package)"
    }

    public static func androidPackageDumpCommand(package: String) -> String {
        "dumpsys package \(package)"
    }

    /// The SharedPreferences file belongs to the app, so a debuggable build's `run-as` is the only non-root way to it.
    public static func androidForceStopCommand(package: String) -> String {
        "am force-stop \(package)"
    }

    /// Replaces both keys in place, or creates the file, then prints it so the write can be checked.
    public static func androidWriteCommand(package: String) -> String {
        let onboarding = #"<boolean name=\"\#(androidOnboardingKey)\" value=\"true\" />"#
        let atLaunch = #"<boolean name=\"\#(androidShowsAtLaunchKey)\" value=\"false\" />"#
        let file = androidPreferencesFile
        let script = [
            "f=\(file)",
            "mkdir -p shared_prefs",
            #"if [ -f $f ]; then sed -i -e "s#<boolean name=\"\#(androidOnboardingKey)\"[^>]*/>##" -e "s#<boolean name=\"\#(androidShowsAtLaunchKey)\"[^>]*/>##" -e "s#<map */>#<map></map>#" -e "s#</map>#\#(onboarding)\#(atLaunch)</map>#" $f; "#
                + #"else echo "<?xml version='1.0' encoding='utf-8' standalone='yes' ?><map>\#(onboarding)\#(atLaunch)</map>" > $f; fi"#,
            "cat $f",
        ].joined(separator: " && ")
        return "run-as \(package) sh -c \(shellQuote(script))"
    }

    public static func androidPrefsConfirmed(_ xml: String) -> Bool {
        xml.contains(#"name="\#(androidOnboardingKey)" value="true""#)
            && xml.contains(#"name="\#(androidShowsAtLaunchKey)" value="false""#)
    }

    /// `pm path` prints `package:/data/app/.../base.apk` for an installed package and nothing otherwise.
    public static func androidIsInstalled(pmPathOutput: String) -> Bool {
        pmPathOutput.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("package:") }
    }

    /// expo-dev-launcher's debug manifest adds an activity with an `expo-dev-launcher` link, which dumpsys lists.
    public static func androidIsDevClient(packageDump: String) -> Bool {
        packageDump.contains("expo.modules.devlauncher") || packageDump.contains("expo-dev-launcher")
    }

    public static func androidNotInstalled(package: String, serial: String) -> ExpoDevClientError {
        ExpoDevClientError(
            .notInstalled,
            "\(package) is not installed on \(serial). Install the debug APK first (`offsider app install <app-debug.apk> --app \(package) --device \(serial)`), then run rn prepare before launching it."
        )
    }

    public static func androidNotDevClient(package: String) -> ExpoDevClientError {
        ExpoDevClientError(
            .notDevClient,
            "\(package) is not an Expo dev client (no expo-dev-launcher activity), so it has no dev menu intro to skip."
        )
    }

    /// Maps `run-as` refusals to what the user must change; nil when the output names no known refusal.
    public static func androidRunAsError(package: String, output: String) -> ExpoDevClientError? {
        let text = output.lowercased()
        if text.contains("not debuggable") {
            return ExpoDevClientError(
                .notDebuggable,
                "\(package) is not debuggable, so its preferences cannot be written. Install the debug APK (a release build has no Expo dev menu)."
            )
        }
        if text.contains("unknown package") {
            return ExpoDevClientError(.notInstalled, "\(package) is not installed. Install the debug APK first.")
        }
        return nil
    }

    /// One single-quoted shell word.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: Opening

    /// The emulator's alias for the Mac's loopback, used when no `adb reverse` maps the port.
    public static let emulatorHostAlias = "10.0.2.2"
    public static let loopback = "127.0.0.1"

    /// `<scheme>://expo-development-client/?url=<http://host:port, percent-encoded>`, as `expo start --dev-client` prints it.
    public static func devClientURL(scheme: String, host: String, port: Int) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let metro = "http://\(host):\(port)".addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "\(scheme)://expo-development-client/?url=\(metro)"
    }

    /// The `exp+` schemes among `dumpsys package` lines such as `Scheme: "exp+offsiderplaygroundrn"`, in order, once each.
    public static func schemes(fromPackageDump dump: String) -> [String] {
        dumpSchemes(dump).filter { $0.hasPrefix("exp+") }
    }

    /// The `exp+` schemes in an app's `Info.plist` `CFBundleURLTypes`.
    public static func schemes(fromInfoPlist data: Data) -> [String] {
        plistSchemes(data).filter { $0.hasPrefix("exp+") }
    }

    /// The app's own link schemes among `dumpsys package` lines, in order, once each.
    public static func ownSchemes(fromPackageDump dump: String) -> [String] {
        dumpSchemes(dump).filter(isOwnLinkScheme)
    }

    /// The app's own link schemes in its `Info.plist`.
    public static func ownSchemes(fromInfoPlist data: Data) -> [String] {
        plistSchemes(data).filter(isOwnLinkScheme)
    }

    /// The schemes a dev client link can use beyond `exp+`: the app's own, not the web's or the launcher's internal one.
    private static func isOwnLinkScheme(_ scheme: String) -> Bool {
        !scheme.hasPrefix("exp+") && !["http", "https", "file", "content", "expo-dev-launcher", "expo-dev-menu"].contains(scheme.lowercased())
    }

    private static func dumpSchemes(_ dump: String) -> [String] {
        var found: [String] = []
        for line in dump.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Scheme: \"") else { continue }
            let scheme = String(trimmed.dropFirst("Scheme: \"".count).prefix { $0 != "\"" })
            if !found.contains(scheme) { found.append(scheme) }
        }
        return found
    }

    private static func plistSchemes(_ data: Data) -> [String] {
        guard let plist = unsafe try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let types = plist["CFBundleURLTypes"] as? [[String: Any]] else { return [] }
        var found: [String] = []
        for scheme in types.flatMap({ $0["CFBundleURLSchemes"] as? [String] ?? [] }) where !found.contains(scheme) {
            found.append(scheme)
        }
        return found
    }

    /// Whether `cmd package resolve-activity --brief` names an activity of `package`; it prints `No activity found` otherwise.
    public static func androidResolves(_ output: String, package: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(package + "/") }
    }

    public static func androidResolveCommand(scheme: String, package: String) -> String {
        "cmd package resolve-activity --brief -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d \(shellQuote("\(scheme)://expo-development-client/")) \(package)"
    }

    /// The one `exp+` scheme, else the app's one own scheme, which Expo also registers under the app's id; or an error that lists them and names `--scheme`.
    public static func singleScheme(_ schemes: [String], appID: String) throws -> String {
        let expo = schemes.filter { $0.hasPrefix("exp+") }
        let own = schemes.filter { $0 != appID }
        let choices = !expo.isEmpty ? expo : own.isEmpty ? schemes : own
        guard choices.count == 1 else {
            guard let first = choices.first else {
                throw ExpoDevClientError(.noScheme, "\(appID) registers no link scheme that opens its dev client, so Offsider cannot send it Metro's address. Add a scheme to the app's config, build it again, then pass --scheme <scheme>.")
            }
            throw ExpoDevClientError(.noScheme, "\(appID) registers \(choices.count) link schemes (\(choices.joined(separator: ", "))), so Offsider cannot tell which opens its dev client. Pass the right one, such as --scheme \(first).")
        }
        return choices[0]
    }

    /// Loopback when `adb reverse` maps the port to the same port (`emulator-5554 tcp:8081 tcp:8081`), else the emulator's alias for the Mac; nil for a phone without one.
    public static func androidMetroHost(reverseList: String, port: Int, isEmulator: Bool) -> String? {
        if MetroReverse.mapsSamePort(reverseList, port: port) { return loopback }
        return isEmulator ? emulatorHostAlias : nil
    }

    public static func androidOpenCommand(url: String, package: String) -> String {
        "am start -W -a android.intent.action.VIEW -d \(shellQuote(url)) \(package)"
    }

    public static func iosOpenURLArguments(udid: String, url: String) -> [String] {
        ["simctl", "openurl", udid, url]
    }

    /// `rn open --json`'s one line.
    public static func openReportJSONLine(
        bundleID: String, url: String, host: String, port: Int, sends: Int, launcherSeen: Bool, waitID: String?, elapsedMs: Int, bundleMs: Int, reverseRecorded: Bool, reverseSet: Bool
    ) -> String {
        OrderedJSON.object([
            ("version", .integer(1)),
            ("bundleId", .string(bundleID)),
            ("url", .string(url)),
            ("host", .string(host)),
            ("port", .integer(port)),
            ("metro", .string("running")),
            ("sends", .integer(sends)),
            ("launcherSeen", .bool(launcherSeen)),
            ("waitId", .optional(waitID, OrderedJSON.string)),
            ("elapsedMs", .integer(elapsedMs)),
            ("bundleMs", .integer(bundleMs)),
            ("reverseRecorded", .bool(reverseRecorded)),
            ("reverseSet", .bool(reverseSet)),
        ]).rendered(compact: true)
    }
}

/// The Expo dev launcher and React Native's loading states, read from the tree.
public enum ExpoDevLauncher {
    /// The launcher: `Development Build` with its server search or its recent list.
    public static func isLauncher(_ tree: UITree) -> Bool {
        let labels = texts(in: tree)
        return labels.contains { $0 == "Development Build" }
            && labels.contains { $0.hasPrefix("Searching for development servers") || $0 == "RECENTLY OPENED" || $0 == "Recently opened" }
    }

    /// A load failure: the dev client's error screen or React Native's red box.
    public static func loadError(in tree: UITree) -> String? {
        texts(in: tree).first { text in
            text.contains("There was a problem loading the project") || text.contains("Unable to load script") || text.contains("Could not connect to development server")
        }
    }

    /// The Open button of the `Open in “App”?` alert an iOS 27 simulator shows before it follows a custom-scheme link.
    /// With `appName`, only the prompt that names that app.
    public static func openLinkPrompt(in tree: UITree, appName: String? = nil) -> UINode? {
        let nodes = tree.roots.flatMap { $0.flattened() }
        guard let alert = nodes.first(where: { node in
            let text = node.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let appName else { return text.hasPrefix("Open in “") && text.hasSuffix("”?") }
            return text == "Open in “\(appName)”?"
        }), let box = alert.frame else { return nil }
        return nodes.first { node in
            guard node.role == .button, node.label == "Open", let frame = node.frame else { return false }
            return box.contains(frame.center)
        }
    }

    /// An application holding only unlabelled containers, as a dev client shows when its JavaScript never drew; a bare application element is still launching.
    public static func isBlank(_ tree: UITree) -> Bool {
        guard let app = tree.roots.flatMap({ $0.flattened() }).first(where: { $0.role == .application }) else { return false }
        let containers: Set<UIRole> = [.window, .group, .other, .scrollView, .list]
        let inside = app.flattened().dropFirst()
        return !inside.isEmpty && inside.allSatisfy { node in
            containers.contains(node.role) && [node.label, node.value].allSatisfy { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    /// No roots, an application holding nothing, or one holding only Expo's dev menu button (`Tools`, in its Compose host) and the unlabelled views around it, as while its bundle loads.
    public static func isBare(_ tree: UITree) -> Bool {
        guard !tree.roots.isEmpty else { return true }
        guard let app = tree.roots.flatMap({ $0.flattened() }).first(where: { $0.role == .application }) else { return false }
        let inside = app.flattened().dropFirst()
        guard !inside.isEmpty else { return true }
        let containers: Set<UIRole> = [.window, .group, .other]
        let hosts = inside.filter { $0.androidClassName == composeHostClass }
        let devMenuButton = hosts.flatMap { $0.flattened() }.filter { $0.id == nil && shownText($0) == ["Tools"] }
        return (1...3).contains(devMenuButton.count) && inside.allSatisfy { node in
            node.id == nil && (devMenuButton.contains { $0 == node } || (shownText(node).isEmpty && containers.contains(node.role)))
        }
    }

    /// The class of the full-window view Expo's dev menu draws its `Tools` button in on Android.
    public static let composeHostClass = "androidx.compose.ui.platform.ComposeView"

    private static func shownText(_ node: UINode) -> [String] {
        [node.label, node.value].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The `Bundling` or `Downloading` banner while Metro sends the bundle.
    public static func isLoading(_ tree: UITree) -> Bool {
        texts(in: tree).contains { $0.hasPrefix("Bundling") || $0.hasPrefix("Downloading") }
    }

    /// The dev menu's first-launch intro, which `rn prepare` marks as seen.
    public static func isDevMenuIntro(_ tree: UITree) -> Bool {
        let nodes = tree.roots.flatMap { $0.flattened() }
        return nodes.contains { shownText($0).contains { $0.hasPrefix("This is the developer menu") } }
            && nodes.contains { $0.role == .button && shownText($0) == ["Continue"] }
    }

    private static func texts(in tree: UITree) -> [String] {
        tree.roots.flatMap { $0.flattened() }.flatMap { [$0.label, $0.value] }.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
