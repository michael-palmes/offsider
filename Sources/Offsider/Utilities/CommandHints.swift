import ArgumentParser
import Foundation
import OffsiderCore

/// `ArgumentHints`, plus the hints that read the command tree, so a new one-dash option needs no list.
enum CommandHints {
    static func hint(for arguments: [String], root: any ParsableCommand.Type = OffsiderCommand.self) -> ArgumentHints.Hint? {
        if let hint = ArgumentHints.hint(for: arguments) { return hint }
        let written = ArgumentHints.doubleDashedLetters(arguments)
        guard !written.isEmpty else { return nil }
        return ArgumentHints.oneDashHint(written: written, oneDashOnly: oneDashLetters(of: command(for: arguments, under: root)))
    }

    /// The command the leading words of `arguments` name, as far as they match subcommands or their aliases.
    static func command(for arguments: [String], under root: any ParsableCommand.Type) -> any ParsableCommand.Type {
        var command = root
        for word in arguments {
            guard let next = command.configuration.subcommands.first(where: { $0._commandName == word || $0.configuration.aliases.contains(word) }) else { break }
            command = next
        }
        return command
    }

    /// The letters of the options `command` takes only as `-x`, read from the parser's own definition; a letter some option takes as `--x` is left out.
    static func oneDashLetters(of command: any ParsableCommand.Type) -> Set<Character> {
        guard let dump = try? JSONDecoder().decode(Dump.self, from: Data(command._dumpHelp().utf8)) else { return [] }
        let names = (dump.command.arguments ?? []).map { $0.names ?? [] }
        let long = Set(names.joined().filter { $0.kind == "long" }.map(\.name))
        let letters = names.filter { !$0.isEmpty && $0.allSatisfy { $0.kind == "short" } }.joined().compactMap { $0.name.count == 1 ? $0.name.first : nil }
        return Set(letters.filter { !long.contains(String($0)) })
    }

    private struct Dump: Decodable {
        struct Command: Decodable { let arguments: [Argument]? }
        struct Argument: Decodable { let names: [Name]? }
        struct Name: Decodable {
            let kind: String
            let name: String
        }

        let command: Command
    }
}
