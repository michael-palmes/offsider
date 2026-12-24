import Foundation

/// Optional capability: reading, launching, stopping and sending a link to one installed app, and nothing else on the device.
@MainActor
public protocol AppLifecycleControlling: DeviceBackend {
    /// `process` adds whether the app runs and is in front, which costs a read more on each platform.
    func appInfo(_ app: String, process: Bool, on id: DeviceID) async throws -> AppInfo
    func launchApp(_ app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch
    func terminateApp(_ app: String, on id: DeviceID) async throws -> AppStop
    /// Delivers `url` to `app` alone, never to the device's default handler, except on an iOS simulator.
    func openLink(_ url: String, in app: String, restart: Bool, on id: DeviceID) async throws -> AppLaunch
}

extension AppLifecycleControlling {
    /// What is installed, without the process reads.
    public func appInfo(_ app: String, on id: DeviceID) async throws -> AppInfo {
        try await appInfo(app, process: false, on: id)
    }
}

/// Optional capability: the screen and lock state with whether the device was unlocked since it started up, which `awakeState` leaves out to stay quick.
@MainActor
public protocol FirstUnlockReading: DeviceBackend {
    func firstUnlockState(on id: DeviceID) async throws -> AwakeReading
}

/// What one installed app reports about itself; nil wherever the platform does not say.
public struct AppInfo: Equatable, Sendable {
    public var app: String
    public var name: String?
    public var version: String?
    public var build: String?
    /// Android's installer package, or `developer` for an iPhone app built and installed by a developer.
    public var installer: String?
    public var firstInstalled: Date?
    public var lastUpdated: Date?
    /// Android 13 and later: whether the app may post notifications.
    public var notifications: Bool?
    public var debuggable: Bool?
    /// Whether the app's main process runs now.
    public var running: Bool?
    /// The main process's id; nil when it is not running, or the platform names none or several.
    public var pid: Int?
    /// Whether this app is the one in front; false whenever it is not running.
    public var front: Bool?
    /// Android: the resumed activity's class while the app is in front.
    public var activity: String?

    public init(
        app: String, name: String? = nil, version: String? = nil, build: String? = nil, installer: String? = nil,
        firstInstalled: Date? = nil, lastUpdated: Date? = nil, notifications: Bool? = nil, debuggable: Bool? = nil,
        running: Bool? = nil, pid: Int? = nil, front: Bool? = nil, activity: String? = nil
    ) {
        self.app = app
        self.name = name
        self.version = version
        self.build = build
        self.installer = installer
        self.firstInstalled = firstInstalled
        self.lastUpdated = lastUpdated
        self.notifications = notifications
        self.debuggable = debuggable
        self.running = running
        self.pid = pid
        self.front = front
        self.activity = activity
    }
}

/// Cold: a new process. Warm: the app was already running and came to the front.
public enum AppStart: String, Equatable, Sendable {
    case cold
    case warm
}

public struct AppLaunch: Equatable, Sendable {
    public var app: String
    public var start: AppStart?
    public var restarted: Bool
    /// Android's `TotalTime` from `am start -W`.
    public var milliseconds: Int?
    /// Android's `WaitTime` from `am start -W`.
    public var waitMilliseconds: Int?
    /// Android's `LaunchState`: `COLD`, `WARM`, `HOT` or `UNKNOWN`.
    public var launchState: String?
    public var pid: Int?
    /// For a link: true once the platform showed the named app took it; nil when it only says the link was delivered, as on an iPhone or iPad.
    public var linkHandled: Bool?
    /// Android: whether the screen was on with no lock screen over the app as the start was sent; nil when it was not read, as on iOS, or could not be.
    public var screenReady: Bool?
    /// Android: `am start` stopped waiting for the app behind a screen that was not usable; the failure to report if that screen has cleared since.
    public var unfinished: AppLifecycleError?

    public init(
        app: String, start: AppStart?, restarted: Bool, milliseconds: Int? = nil, waitMilliseconds: Int? = nil, launchState: String? = nil, pid: Int? = nil,
        linkHandled: Bool? = nil, screenReady: Bool? = nil, unfinished: AppLifecycleError? = nil
    ) {
        self.app = app
        self.start = start
        self.restarted = restarted
        self.milliseconds = milliseconds
        self.waitMilliseconds = waitMilliseconds
        self.launchState = launchState
        self.pid = pid
        self.linkHandled = linkHandled
        self.screenReady = screenReady
        self.unfinished = unfinished
    }
}

public struct AppStop: Equatable, Sendable {
    public var app: String
    /// Nil when the platform cannot tell.
    public var wasRunning: Bool?
    /// True once no process of the app runs after the stop, false when one still did at the end of the wait, nil when the platform cannot tell.
    public var stopped: Bool?

    public init(app: String, wasRunning: Bool?, stopped: Bool? = nil) {
        self.app = app
        self.wasRunning = wasRunning
        self.stopped = stopped
    }
}

/// The bounded wait after a stop for the app's process to go.
public enum AppStopConfirmation {
    public static let within: Duration = .seconds(5)

    /// `stillRunning` reads once a try: true while a process remains, nil when the read could not tell. True only when the last read still saw one.
    public static func wait(
        every: Duration,
        within: Duration = within,
        clock: ContinuousClock = ContinuousClock(),
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        stillRunning: () async throws -> Bool?
    ) async throws -> Bool? {
        let deadline = clock.now + within
        while true {
            let running = try await stillRunning()
            if running != true || clock.now + every > deadline { return running }
            try await sleep(every)
        }
    }
}

public struct AppLifecycleError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public enum Kind: Equatable, Sendable {
        case notInstalled
        case noLauncher
        case linkNotHandled
        case failed
        case apkUnreadable
        case packageMismatch
        case installFailed
        case bundleUnreadable
        case notProvisioned
        case notDebuggable
        case broadcastRefused
        case receiverNotFound
        case stillRunning
    }

    public let kind: Kind
    public let message: String
    /// The device's own code for the refusal, such as Android's `INSTALL_FAILED_VERSION_DOWNGRADE`.
    public let deviceCode: String?
    public let hint: String?

    public init(_ kind: Kind, _ message: String, deviceCode: String? = nil, hint: String? = nil) {
        self.kind = kind
        self.message = message
        self.deviceCode = deviceCode
        self.hint = hint
    }

    public var description: String { message }
    public var errorDescription: String? { message }

    /// The same failure, saying `app` was stopped when `stopped`, since `--restart` stops it before the link is sent.
    public func noting(stopped: Bool, app: String) -> AppLifecycleError {
        stopped ? AppLifecycleError(kind, "\(message) \(app) was stopped first.", deviceCode: deviceCode, hint: hint) : self
    }

    /// The same failure with `tail` after the message and another hint.
    public func adding(_ tail: String, hint: String?) -> AppLifecycleError {
        AppLifecycleError(kind, "\(message) \(tail)", deviceCode: deviceCode, hint: hint)
    }
}

/// The links `app open` sends: one line of printable ASCII with a scheme, never one that reaches past the app.
public enum AppLink {
    public static let maximumLength = 4096
    /// `intent:` names another component, `file:` and `content:` reach files and other apps' data, and `javascript:` and `data:` carry code.
    public static let refusedSchemes: Set<String> = ["intent", "file", "content", "javascript", "data"]

    /// The URL, or why it is refused, in one sentence.
    public static func validate(_ url: String) throws -> String {
        guard !url.isEmpty, url.utf8.count <= maximumLength else {
            throw AppLifecycleError(.failed, "The link must be 1 to \(maximumLength) bytes long.")
        }
        guard url.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            throw AppLifecycleError(.failed, "The link holds a space, a control character or a character outside ASCII; percent-encode it (a space is %20).")
        }
        guard let colon = url.firstIndex(of: ":"),
              url[..<colon].range(of: #"^[A-Za-z][A-Za-z0-9+.-]*$"#, options: .regularExpression) != nil else {
            throw AppLifecycleError(.failed, "The link needs a scheme, such as https://example.com/path or myapp://screen.")
        }
        let scheme = url[..<colon].lowercased()
        guard !refusedSchemes.contains(scheme) else {
            throw AppLifecycleError(.failed, "\(scheme): links are refused: they reach other apps, files or code. Send an https: link or the app's own scheme.")
        }
        return url
    }
}

/// The JSON objects the `app` commands print with `--json`, in schema order.
public enum AppReport {
    static func header(_ action: String, app: String, device: DeviceID) -> [(String, OrderedJSON)] {
        [("version", .integer(1)), ("action", .string(action)), ("device", .string(device.rawValue)), ("platform", .string(device.platform.rawValue)), ("app", .string(app))]
    }

    static let infoUntrusted = ["name", "appVersion", "build", "installer", "activity"]

    /// `memory` adds the `memory` object, null when the app is not running or the platform does not say.
    public static func info(_ info: AppInfo, memory: AppMemory?? = nil, on device: DeviceID) -> String {
        let date: (Date?) -> OrderedJSON = { value in .optional(value) { .string(ProcessStamp.timestamp($0)) } }
        let read: [(String, OrderedJSON)] = memory.map { [("memory", .optional($0) { $0.json })] } ?? []
        let document = OrderedJSON.object(header("info", app: info.app, device: device) + [
            ("name", .optional(info.name) { .string($0) }),
            ("appVersion", .optional(info.version) { .string($0) }),
            ("build", .optional(info.build) { .string($0) }),
            ("installer", .optional(info.installer) { .string($0) }),
            ("firstInstalled", date(info.firstInstalled)),
            ("lastUpdated", date(info.lastUpdated)),
            ("notifications", .optional(info.notifications) { .string($0 ? "granted" : "denied") }),
            ("debuggable", .optional(info.debuggable) { .bool($0) }),
            ("running", .optional(info.running) { .bool($0) }),
            ("pid", .optional(info.pid) { .integer($0) }),
            ("front", .optional(info.front) { .bool($0) }),
            ("activity", .optional(info.activity) { .string($0) }),
        ] + read)
        return UntrustedPaths.marked(document, infoUntrusted).rendered(compact: true)
    }

    /// `--wait-for`'s result: the element's id, whether it showed and held still in time, how long the wait took and, when it did not, the redacted failure line and nearest element.
    public struct Ready: Equatable, Sendable {
        public let id: String
        public let met: Bool
        public let milliseconds: Int
        public let failure: String?
        public let hint: String?

        public init(id: String, met: Bool, milliseconds: Int, failure: String? = nil, hint: String? = nil) {
            self.id = id
            self.met = met
            self.milliseconds = milliseconds
            self.failure = failure
            self.hint = hint
        }

        /// `condition_not_met` (exit 5) when the element did not show and hold still in time; nil when it did.
        public var error: ErrorPayload? {
            guard !met else { return nil }
            return ErrorPayload(reason: .conditionNotMet, message: failure ?? "--id '\(id)' was not ready", hint: hint)
        }
    }

    public static func launch(_ launch: AppLaunch, action: String, url: String? = nil, ready: Ready? = nil, on device: DeviceID) -> String {
        var members = header(action, app: launch.app, device: device)
        if let url {
            members.append(("url", .string(url)))
            members.append(("linkHandled", .optional(launch.linkHandled) { .bool($0) }))
        }
        members += [
            ("start", .optional(launch.start) { .string($0.rawValue) }),
            ("restarted", .bool(launch.restarted)),
            ("milliseconds", .optional(launch.milliseconds) { .integer($0) }),
            ("waitMilliseconds", .optional(launch.waitMilliseconds) { .integer($0) }),
            ("launchState", .optional(launch.launchState) { .string($0) }),
            ("pid", .optional(launch.pid) { .integer($0) }),
        ]
        guard let ready else { return OrderedJSON.object(members).rendered(compact: true) }
        members.append(("ready", .object([("id", .string(ready.id)), ("met", .bool(ready.met)), ("milliseconds", .integer(ready.milliseconds))])))
        members.append(("error", ready.error.map(\.jsonValue) ?? .null))
        return UntrustedPaths.marked(.object(members), UntrustedPaths.under("error", UntrustedPaths.waitErrorFields)).rendered(compact: true)
    }

    public static func stop(_ stop: AppStop, on device: DeviceID) -> String {
        OrderedJSON.object(header("stop", app: stop.app, device: device) + [
            ("wasRunning", .optional(stop.wasRunning) { .bool($0) }),
            ("stopped", .optional(stop.stopped) { .bool($0) }),
        ]).rendered(compact: true)
    }
}
