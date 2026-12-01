import Darwin
import Foundation

/// `xcode.json` in `~/.config/offsider`: the Xcode `offsider xcode use` chose, which every command uses while `DEVELOPER_DIR` is unset.
public struct SavedXcodeStore: Sendable {
    public static let fileName = "xcode.json"
    public static let maximumBytes = 4096
    public static let version = 1

    public enum Failure: Error, Equatable, Sendable {
        case unreadable(String)
    }

    let directory: UserConfigDirectory

    public init(directory: UserConfigDirectory) {
        self.directory = directory
    }

    public static func live() -> SavedXcodeStore? {
        UserConfigDirectory.live().map(SavedXcodeStore.init)
    }

    public var path: String {
        ((directory.home as NSString).appendingPathComponent(UserConfigDirectory.configName) as NSString)
            .appendingPathComponent(UserConfigDirectory.offsiderName + "/" + Self.fileName)
    }

    /// The saved developer directory, or nil when none is saved.
    public func load() throws(Failure) -> String? {
        do {
            guard let folder = try directory.existing(),
                  let data = try OffsiderPrivateDirectory.readOwnedFile(named: Self.fileName, in: folder, maxBytes: Self.maximumBytes, uid: directory.uid)
            else { return nil }
            return try Self.parse(data)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .unreadable(String(describing: error))
        }
    }

    public func save(developerDirectory: String) throws {
        let folder = try directory.ensure()
        try OffsiderPrivateDirectory.writeAtomically(Self.encoded(developerDirectory), named: Self.fileName, in: folder, uid: directory.uid)
    }

    /// True when a choice was removed.
    @discardableResult
    public func remove() throws -> Bool {
        guard let folder = try directory.existing() else { return false }
        let target = (folder as NSString).appendingPathComponent(Self.fileName)
        if unsafe unlink(target) == 0 { return true }
        if errno == ENOENT { return false }
        throw PrivateDirectoryError(.system(operation: "unlink", code: errno), path: target)
    }

    static func parse(_ data: Data) throws(Failure) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["version"] as? Int == version,
              let directory = object["developerDirectory"] as? String, directory.hasPrefix("/"), !directory.contains("\0")
        else { throw .unreadable("not a version \(version) file naming an absolute developerDirectory") }
        return directory
    }

    static func encoded(_ developerDirectory: String) -> Data {
        let object: [String: Any] = ["version": version, "developerDirectory": developerDirectory]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return data + Data("\n".utf8)
    }
}

/// The saved Xcode as this process applied it, so a message can name `offsider xcode` rather than `DEVELOPER_DIR` as where it came from.
public enum SavedXcode {
    public static let variable = "DEVELOPER_DIR"

    nonisolated(unsafe) public static var applied: String?

    public enum Outcome: Equatable, Sendable {
        /// `DEVELOPER_DIR` is set, so it wins.
        case environment
        case none
        case applied(String)
        case unreadable(String)
    }

    /// The developer directory to set, when the environment names none and a choice is saved; trust is checked wherever the directory is used, as for `DEVELOPER_DIR`.
    public static func resolve(environment: [String: String], load: () throws(SavedXcodeStore.Failure) -> String?) -> Outcome {
        guard (environment[variable] ?? "").isEmpty else { return .environment }
        do throws(SavedXcodeStore.Failure) {
            guard let directory = try load() else { return .none }
            return .applied(directory)
        } catch {
            switch error {
            case .unreadable(let reason): return .unreadable(reason)
            }
        }
    }

    /// At start-up, before any framework or tool resolves Xcode: sets `DEVELOPER_DIR` for this process and the tools it starts.
    public static func apply(environment: [String: String] = ProcessInfo.processInfo.environment, store: SavedXcodeStore? = .live()) -> Outcome {
        guard let store else { return .none }
        let outcome = resolve(environment: environment, load: store.load)
        if case .applied(let directory) = outcome, unsafe setenv(variable, directory, 1) == 0 {
            applied = directory
        }
        return outcome
    }

    /// The developer directory inside absolute `path`, an Xcode app or its `Contents/Developer` folder, with `.` and `..` folded and symlinks kept as named.
    public static func developerDirectory(for path: String) -> String {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true).map(String.init) where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        let folded = "/" + parts.joined(separator: "/")
        return folded.hasSuffix(".app") ? folded + "/Contents/Developer" : folded
    }

    /// The app a developer directory belongs to, for showing a choice.
    public static func app(of developerDirectory: String) -> String {
        developerDirectory.hasSuffix("/Contents/Developer") ? String(developerDirectory.dropLast("/Contents/Developer".count)) : developerDirectory
    }
}

/// The Xcode a command would use, where it came from and what is saved, as every `offsider xcode` subcommand prints it.
public struct XcodeChoice: Equatable, Sendable {
    public var developerDirectory: String?
    public var source: DeveloperDirectorySource?
    public var saved: String?
    public var version: String?
    public var build: String?

    public init(developerDirectory: String?, source: DeveloperDirectorySource?, saved: String?) {
        self.developerDirectory = developerDirectory
        self.source = source
        self.saved = saved
        (version, build) = developerDirectory.map(Self.version(of:)) ?? (nil, nil)
    }

    /// The version and build `version.plist` beside the developer directory names.
    public static func version(of developerDirectory: String) -> (version: String?, build: String?) {
        let plist = UntrustedRead.propertyList(atPath: ((developerDirectory as NSString).deletingLastPathComponent as NSString).appendingPathComponent("version.plist"))
        return (plist?["CFBundleShortVersionString"] as? String, plist?["ProductBuildVersion"] as? String)
    }

    /// `environment` as the shell set it: the `DEVELOPER_DIR` this process took from the saved Xcode is not the shell's.
    public static func shell(_ environment: [String: String], applied: String? = SavedXcode.applied) -> [String: String] {
        guard let applied, environment[SavedXcode.variable] == applied else { return environment }
        var shell = environment
        shell[SavedXcode.variable] = nil
        return shell
    }

    /// What later commands use once `saved` is written: `DEVELOPER_DIR` when this shell sets it, else the saved Xcode.
    public static func after(saving saved: String, environment: [String: String]) -> XcodeChoice {
        let variable = environment[SavedXcode.variable].flatMap { $0.isEmpty ? nil : $0 }
        return XcodeChoice(developerDirectory: variable ?? saved, source: variable == nil ? .saved : .environment, saved: saved)
    }

    public var json: String {
        func string(_ value: String?) -> OrderedJSON { value.map { .string($0) } ?? .null }
        return OrderedJSON.object([
            ("version", .integer(1)),
            ("developerDirectory", string(developerDirectory)),
            ("app", string(developerDirectory.map(SavedXcode.app(of:)))),
            ("source", string(source?.rawValue)),
            ("saved", string(saved)),
            ("xcodeVersion", string(version)),
            ("build", string(build)),
        ]).rendered(compact: true)
    }

    public var text: String {
        guard let developerDirectory, let source else { return "No Xcode is selected. \(XcodeSuggestion.current.advice)" }
        let named = version.map { "Xcode \($0)" + (build.map { " (\($0))" } ?? "") } ?? "Xcode"
        let line = "\(named) at \(SavedXcode.app(of: developerDirectory)), from \(source.rawValue)."
        guard let saved, source != .saved else { return line }
        return line + " Saved but not in use, as DEVELOPER_DIR wins: \(SavedXcode.app(of: saved))."
    }
}
