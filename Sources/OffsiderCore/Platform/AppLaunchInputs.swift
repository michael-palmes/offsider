import Foundation

/// Process arguments (iOS) and string extras (Android) a launch hands a debug or fixture build; never shown, logged or recorded.
public struct AppLaunchInputs: Equatable, Sendable {
    public struct Extra: Equatable, Sendable {
        public var key: String
        public var value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    public var arguments: [String]
    public var extras: [Extra]

    public static let maximumCount = 32
    public static let maximumValueBytes = 1024
    public static let maximumTotalBytes = 8192
    public static let keyPattern = #"^[A-Za-z_][A-Za-z0-9_.]{0,127}$"#

    public init(arguments: [String] = [], extras: [Extra] = []) {
        self.arguments = arguments
        self.extras = extras
    }

    public var isEmpty: Bool { arguments.isEmpty && extras.isEmpty }

    /// `text` with each value of 4 or more characters as `<redacted>`, longest first, so a tool that echoes its argv shows none.
    public func redacting(_ text: String) -> String {
        let values = Set(arguments + extras.map(\.value)).filter { $0.count >= 4 }.sorted { $0.count > $1.count }
        return values.reduce(text) { $0.replacingOccurrences(of: $1, with: "<redacted>") }
    }

    /// `extras` as `key=value`, split at the first `=`; refuses without echoing a value, as values may be secrets.
    public static func parse(arguments: [String], extras: [String]) throws -> AppLaunchInputs {
        guard arguments.count <= maximumCount, extras.count <= maximumCount else {
            throw AppLaunchInputError("Pass at most \(maximumCount) --arg and \(maximumCount) --extra values.")
        }
        for (index, argument) in arguments.enumerated() {
            try check(argument, what: "--arg number \(index + 1)")
        }
        var parsed: [Extra] = []
        var keys: Set<String> = []
        for (index, extra) in extras.enumerated() {
            guard let equals = extra.firstIndex(of: "=") else {
                throw AppLaunchInputError("--extra number \(index + 1) needs the form key=value, such as --extra mode=fixture.")
            }
            let key = String(extra[..<equals])
            let value = String(extra[extra.index(after: equals)...])
            guard key.range(of: keyPattern, options: .regularExpression) != nil else {
                throw AppLaunchInputError("--extra number \(index + 1) has a key Offsider will not send: use letters, digits, `_` and `.`, starting with a letter or `_`, at most 128 characters.")
            }
            guard keys.insert(key).inserted else {
                throw AppLaunchInputError("--extra names the key \(key) twice; Android keeps only one value a key.")
            }
            try check(value, what: "--extra \(key)")
            parsed.append(Extra(key: key, value: value))
        }
        guard (arguments + extras).reduce(0, { $0 + $1.utf8.count }) <= maximumTotalBytes else {
            throw AppLaunchInputError("The --arg and --extra values together are over \(maximumTotalBytes) bytes.")
        }
        return AppLaunchInputs(arguments: arguments, extras: parsed)
    }

    private static func check(_ value: String, what: String) throws {
        guard value.utf8.count <= maximumValueBytes else {
            throw AppLaunchInputError("\(what) is over \(maximumValueBytes) bytes.")
        }
        guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) else {
            throw AppLaunchInputError("\(what) holds a control character, such as a newline or tab, which Offsider will not send.")
        }
    }
}

public struct AppLaunchInputError: Error, Equatable, Sendable, LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Optional capability: a cold launch that hands the app its arguments or extras.
@MainActor
public protocol AppLaunchingWithInputs: AppLifecycleControlling {
    func launchApp(_ app: String, inputs: AppLaunchInputs, on id: DeviceID) async throws -> AppLaunch
}
