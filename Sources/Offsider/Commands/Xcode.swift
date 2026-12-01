import ArgumentParser
import FBControlCore
import Foundation
import OffsiderCore

struct XcodeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xcode",
        abstract: "Show or choose the Xcode every Offsider command uses, without sudo or DEVELOPER_DIR",
        discussion: """
        `xcode use <Xcode.app>` saves the choice in ~/.config/offsider/xcode.json for this Mac user; every later command \
        uses it while DEVELOPER_DIR is unset (DEVELOPER_DIR wins, then the saved Xcode, then xcode-select). Only an \
        Apple-signed Xcode 26 or later is saved, and each command checks it again (xcode_unusable otherwise). Sessions \
        already running keep their Xcode until `offsider session stop`. `xcode reset` goes back to xcode-select's.
        """,
        subcommands: [XcodeShow.self, XcodeUse.self, XcodeReset.self],
        defaultSubcommand: XcodeShow.self
    )
}

extension XcodeChoice {
    static func current(environment: [String: String] = ProcessInfo.processInfo.environment, saved: String?) -> XcodeChoice {
        let resolved = (try? FBXcodeDirectory.resolveDeveloperDirectory()).flatMap { $0.isEmpty ? nil : $0 }
        return XcodeChoice(developerDirectory: resolved, source: resolved.map { _ in DeveloperDirectorySource.of(environment: environment) }, saved: saved)
    }
}

struct XcodeShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show the Xcode Offsider uses and where it came from")

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    func run() async throws {
        let store = try XcodeUse.store()
        let saved: String?
        do {
            saved = try store.load()
        } catch {
            if case .unreadable(let reason) = error {
                Console.current.notice(.warning("Ignoring the saved Xcode in ~/.config/offsider/xcode.json: \(reason).", try: "offsider xcode reset"))
            }
            saved = nil
        }
        let choice = XcodeChoice.current(saved: saved)
        Console.current.data((json ? choice.json : choice.text) + "\n")
    }
}

struct XcodeUse: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "use",
        abstract: "Save the Xcode every later Offsider command uses (Apple-signed, 26 or later)",
        discussion: "Example: offsider xcode use /Applications/Xcode-beta.app"
    )

    @Argument(help: ArgumentHelp("The Xcode app, or its Contents/Developer folder.", valueName: "Xcode.app"))
    var path: String

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    static let minimumMajor = 26

    static func store() throws -> SavedXcodeStore {
        guard let store = SavedXcodeStore.live() else {
            throw CLIError(errorDescription: "This account has no home folder, so no Xcode can be saved.", reason: .commandFailed)
        }
        return store
    }

    /// The developer directory to save, once Apple's signature and the version pass; `trust` and `version` are injected by tests.
    static func check(
        _ path: String, trust: DeveloperDirectoryTrust = .shared,
        version: (String) -> String? = { XcodeChoice.version(of: $0).version }
    ) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
        let developerDirectory = SavedXcode.developerDirectory(for: absolute)
        do {
            _ = try trust.require(developerDirectory, source: .saved)
        } catch let error as UntrustedDeveloperDirectory {
            let other = XcodeSuggestion.instead(of: developerDirectory).saved
            throw CLIError(
                errorDescription: "\(developerDirectory) \(error.problem.summary), so Offsider will not use it." + (other.map { " Try `\($0)`." } ?? ""),
                reason: .xcodeUnusable, hint: other ?? XcodeSuggestion.install
            )
        }
        let found = version(developerDirectory)
        guard let major = found?.split(separator: ".").first.flatMap({ Int($0) }), major >= minimumMajor else {
            let other = XcodeSuggestion.instead(of: developerDirectory).saved
            throw CLIError(
                errorDescription: "\(SavedXcode.app(of: developerDirectory)) is Xcode \(found ?? "of an unknown version"); Offsider needs Xcode \(minimumMajor) or later.",
                reason: .xcodeUnusable, hint: other ?? XcodeSuggestion.install
            )
        }
        return developerDirectory
    }

    func run() async throws {
        let developerDirectory = try Self.check(path)
        try Self.store().save(developerDirectory: developerDirectory)
        let environment = XcodeChoice.shell(ProcessInfo.processInfo.environment)
        if !(environment[SavedXcode.variable] ?? "").isEmpty {
            Console.current.notice(Notice.warning("DEVELOPER_DIR is set in this shell and wins over the saved Xcode."))
        }
        if json {
            Console.current.data(XcodeChoice.after(saving: developerDirectory, environment: environment).json + "\n")
            return
        }
        let version = XcodeChoice.version(of: developerDirectory).version.map { "Xcode \($0) " } ?? ""
        let text = "Saved \(version)at \(SavedXcode.app(of: developerDirectory)) for every later Offsider command."
        Console.current.show(Page([.person([.outcome(.done("Saved \(SavedXcode.app(of: developerDirectory))", aside: version.isEmpty ? nil : version.trimmingCharacters(in: .whitespaces)))]), .agent(text + "\n")]))
    }
}

struct XcodeReset: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "reset", abstract: "Forget the saved Xcode, so Offsider uses xcode-select's again")

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    func run() async throws {
        let removed = try XcodeUse.store().remove()
        if json {
            Console.current.data("{\"version\":1,\"removed\":\(removed)}\n")
            return
        }
        let text = removed ? "Forgot the saved Xcode; later commands use xcode-select's." : "No Xcode was saved."
        Console.current.data(text + "\n")
    }
}
