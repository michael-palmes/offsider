import Foundation

/// Optional capability: installing an APK, removing an app, reading its preference names and sending a broadcast to it. Android only; `AppBundleManaging` installs on iOS.
@MainActor
public protocol AppManaging: AppPreferenceReading {
    /// Streams the APK with `app` as the package it must declare, which the device enforces too.
    func installApp(_ file: ApkFile, as app: String, on id: DeviceID) async throws -> AppInstall
    func uninstallApp(_ app: String, on id: DeviceID) async throws -> AppUninstall
    func sendBroadcast(_ action: String, receiver: String?, to app: String, on id: DeviceID) async throws -> AppBroadcast
}

/// Optional capability: an app's preference and AsyncStorage key names, never a value. Android, and AsyncStorage keys on an iOS simulator.
@MainActor
public protocol AppPreferenceReading: DeviceBackend {
    func appPreferences(_ app: String, on id: DeviceID) async throws -> AppPreferences
}

/// Optional capability: clearing one app's data and caches, as a fresh install has it. Android only.
@MainActor
public protocol AppDataClearing: DeviceBackend {
    func clearAppData(_ app: String, on id: DeviceID) async throws -> AppClear
}

public struct AppClear: Equatable, Sendable {
    public var app: String
    /// Clearing stops the app; true when it was running.
    public var wasRunning: Bool

    public init(app: String, wasRunning: Bool) {
        self.app = app
        self.wasRunning = wasRunning
    }
}

public struct AppInstall: Equatable, Sendable {
    public var app: String
    public var replaced: Bool
    public var bytes: Int
    public var milliseconds: Int
    /// The device's refusal that made `--reinstall` remove the installed copy and its data first; nil when nothing was removed.
    public var reinstalledFor: String?

    /// The two refusals a test loop meets (an older build, another signing key), which only removing the installed copy gets past.
    public static let replaceRefusals: Set<String> = ["INSTALL_FAILED_VERSION_DOWNGRADE", "INSTALL_FAILED_UPDATE_INCOMPATIBLE"]

    public init(app: String, replaced: Bool, bytes: Int, milliseconds: Int, reinstalledFor: String? = nil) {
        self.app = app
        self.replaced = replaced
        self.bytes = bytes
        self.milliseconds = milliseconds
        self.reinstalledFor = reinstalledFor
    }
}

public struct AppUninstall: Equatable, Sendable {
    public var app: String
    public var wasInstalled: Bool

    public init(app: String, wasInstalled: Bool) {
        self.app = app
        self.wasInstalled = wasInstalled
    }
}

/// One preference file's key names and types. There is deliberately no place here for a value, a length or a hash.
public struct AppPreferenceFile: Equatable, Sendable {
    public struct Key: Equatable, Sendable {
        public var name: String
        public var type: String

        public init(name: String, type: String) {
            self.name = name
            self.type = type
        }
    }

    public var name: String
    public var keys: [Key]
    /// Android's binary XML, which `grep` cannot read; its keys stay unlisted.
    public var binary: Bool

    public init(name: String, keys: [Key], binary: Bool = false) {
        self.name = name
        self.keys = keys
        self.binary = binary
    }
}

/// The key names in an app's AsyncStorage database. As with a preference file, there is no place here for a value, a length or a hash.
public struct AppKeyStore: Equatable, Sendable {
    /// Why a database that exists was not read, as `--json` and the notes name it.
    public enum Unread: String, CaseIterable, Sendable {
        case format, utf16, schema, corrupt, large, unfinished, changing, failed
    }

    public var database: String
    public var keys: [String]
    /// Names too long for their page to hold whole, each listed cut short.
    public var cut: Int
    /// Nil when the database was read.
    public var unread: Unread?
    /// A second AsyncStorage database the app also has, which is left unread.
    public var other: String?

    public init(database: String, keys: [String], cut: Int = 0, unread: Unread? = nil, other: String? = nil) {
        self.database = database
        self.keys = keys
        self.cut = cut
        self.unread = unread
        self.other = other
    }
}

public struct AppPreferences: Equatable, Sendable {
    public var app: String
    public var files: [AppPreferenceFile]
    /// Nil when the app has no AsyncStorage database.
    public var asyncStorage: AppKeyStore?

    public init(app: String, files: [AppPreferenceFile], asyncStorage: AppKeyStore? = nil) {
        self.app = app
        self.files = files
        self.asyncStorage = asyncStorage
    }

    public var keyCount: Int { files.reduce(0) { $0 + $1.keys.count } }
}

public struct AppBroadcast: Equatable, Sendable {
    public var app: String
    public var action: String
    public var receiver: String?
    /// The receivers the app's manifest lists for this action; empty leaves only one registered while the app runs.
    public var receivers: [String]
    public var resultCode: Int?

    public init(app: String, action: String, receiver: String?, receivers: [String], resultCode: Int?) {
        self.app = app
        self.action = action
        self.receiver = receiver
        self.receivers = receivers
        self.resultCode = resultCode
    }
}

/// Optional capability: Android's airplane mode. A change Offsider made is recorded, so `session stop` undoes that and nothing else.
@MainActor
public protocol AirplaneControlling: DeviceBackend {
    func airplaneMode(on id: DeviceID) async throws -> Bool
    func setAirplaneMode(_ enabled: Bool, on id: DeviceID) async throws -> AirplaneChange
}

public struct AirplaneChange: Equatable, Sendable {
    public var previous: Bool
    public var current: Bool
    /// True when Offsider turned it on, so `session stop` turns it off.
    public var resetBySessionStop: Bool

    public init(previous: Bool, current: Bool, resetBySessionStop: Bool) {
        self.previous = previous
        self.current = current
        self.resetBySessionStop = resetBySessionStop
    }
}

/// The action and receiver names `app broadcast` sends, checked before they reach a shell.
public enum AppBroadcastName {
    public static let maximumLength = 256

    public static func validate(action: String) throws -> String {
        guard !action.isEmpty, action.utf8.count <= maximumLength, action.range(of: #"^[A-Za-z][A-Za-z0-9_.$-]*\z"#, options: .regularExpression) != nil else {
            throw AppLifecycleError(.failed, "The action must be letters, digits, dots, underscores or dashes, at most \(maximumLength) characters, such as com.example.app.action.REFRESH.")
        }
        return action
    }

    /// A class in the app: `.Receiver` or `com.example.app.Receiver`. Never another app's component: the package is always the one allowed.
    public static func validate(receiver: String) throws -> String {
        guard receiver.utf8.count <= maximumLength, receiver.range(of: #"^\.?[A-Za-z_][A-Za-z0-9_$]*(\.[A-Za-z_][A-Za-z0-9_$]*)*\z"#, options: .regularExpression) != nil else {
            throw AppLifecycleError(.failed, "The receiver must be a class in the app, such as .RefreshReceiver or com.example.app.RefreshReceiver.")
        }
        return receiver
    }
}

/// `--json` for `app install`, `uninstall`, `prefs` and `broadcast`, in schema order.
public enum AppManagementReport {
    /// `path` on every platform; Android keeps `apk` beside it, as it was the only name before.
    public static func install(_ install: AppInstall, path: String, on device: DeviceID) -> String {
        OrderedJSON.object(AppReport.header("install", app: install.app, device: device) + [("path", .string(path))]
            + (device.platform == .android ? [("apk", .string(path))] : []) + [
            ("replaced", .bool(install.replaced)),
            ("bytes", .integer(install.bytes)),
            ("milliseconds", .integer(install.milliseconds)),
        ] + (device.platform == .android ? [
            ("reinstalled", .bool(install.reinstalledFor != nil)),
            ("deviceCode", .optional(install.reinstalledFor, OrderedJSON.string)),
        ] : [])).rendered(compact: true)
    }

    public static func uninstall(_ uninstall: AppUninstall, on device: DeviceID) -> String {
        OrderedJSON.object(AppReport.header("uninstall", app: uninstall.app, device: device) + [
            ("wasInstalled", .bool(uninstall.wasInstalled)),
        ]).rendered(compact: true)
    }

    public static func clear(_ clear: AppClear, on device: DeviceID) -> String {
        OrderedJSON.object(AppReport.header("clear", app: clear.app, device: device) + [
            ("cleared", .bool(true)),
            ("wasRunning", .bool(clear.wasRunning)),
        ]).rendered(compact: true)
    }

    public static func preferences(_ preferences: AppPreferences, on device: DeviceID) -> String {
        let files = preferences.files.map { file -> OrderedJSON in
            .object([
                ("name", .string(file.name)),
                ("binary", .bool(file.binary)),
                ("keys", .array(file.keys.map { .object([("name", .string($0.name)), ("type", .string($0.type))]) })),
            ])
        }
        let storage = OrderedJSON.optional(preferences.asyncStorage) { store in
            .object([("database", .string(store.database)), ("keys", .array(store.keys.map { .string($0) })), ("cut", .integer(store.cut))] + (store.unread.map { [("unread", .string($0.rawValue))] } ?? []))
        }
        let document = OrderedJSON.object(AppReport.header("prefs", app: preferences.app, device: device) + [("files", .array(files)), ("asyncStorage", storage)])
        return UntrustedPaths.marked(document, ["files[].name", "files[].keys[].name", "asyncStorage.keys[]"]).rendered(compact: true)
    }

    public static func broadcast(_ broadcast: AppBroadcast, on device: DeviceID) -> String {
        OrderedJSON.object(AppReport.header("broadcast", app: broadcast.app, device: device) + [
            ("actionName", .string(broadcast.action)),
            ("receiver", .optional(broadcast.receiver) { .string($0) }),
            ("receivers", .array(broadcast.receivers.map { .string($0) })),
            ("resultCode", .optional(broadcast.resultCode) { .integer($0) }),
        ]).rendered(compact: true)
    }

    public static func airplane(_ action: String, current: Bool, previous: Bool?, resetBySessionStop: Bool, on device: DeviceID) -> String {
        let word: (Bool) -> OrderedJSON = { .string($0 ? "on" : "off") }
        return OrderedJSON.object([
            ("version", .integer(1)), ("action", .string(action)), ("device", .string(device.rawValue)), ("platform", .string(device.platform.rawValue)),
            ("airplane", word(current)),
            ("previous", .optional(previous, word)),
            ("resetBySessionStop", .bool(resetBySessionStop)),
        ]).rendered(compact: true)
    }
}
