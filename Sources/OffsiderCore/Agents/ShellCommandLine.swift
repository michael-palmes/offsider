import Foundation

/// A Bash line split into simple commands; anything it cannot follow with confidence, such as a substitution or a loop, makes it nil.
public struct ShellCommandLine: Equatable, Sendable {
    public struct Word: Equatable, Sendable {
        /// The word with quotes and escapes removed.
        public let text: String
        /// True when the shell would change it: a `$` expansion, a glob or a brace outside single quotes.
        public let expands: Bool

        public init(_ text: String, expands: Bool = false) {
            self.text = text
            self.expands = expands
        }
    }

    public struct Redirection: Equatable, Sendable {
        /// Such as `>`, `2>`, `>>`, `<` or `>&`.
        public let operation: String
        public let target: Word
    }

    public struct Command: Equatable, Sendable {
        /// Leading `NAME=value` words.
        public var assignments: [(name: String, value: Word)] = []
        public var words: [Word] = []
        public var redirections: [Redirection] = []
        /// The operator before it, such as `|`, `&&` or `;`; empty for the first command.
        public var joinedBy = ""

        public static func == (lhs: Command, rhs: Command) -> Bool {
            lhs.words == rhs.words && lhs.redirections == rhs.redirections
                && lhs.assignments.map(\.name) == rhs.assignments.map(\.name) && lhs.assignments.map(\.value) == rhs.assignments.map(\.value)
        }

        /// No words, no assignments and no redirections: what an empty segment such as a trailing `;` leaves.
        var isEmpty: Bool { assignments.isEmpty && words.isEmpty && redirections.isEmpty }
    }

    public let commands: [Command]

    static let maximumBytes = 64 * 1024
    static let reservedWords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "function", "select", "!", "[[", "]]", "{", "}", "coproc", "time",
    ]

    /// How `NAME=value` set earlier in the line fills in a later `$NAME`; without it every `$` stays an expansion.
    public struct Resolving: Sendable {
        /// A name whose value the line alone decides: not one the shell changes, reads or exports.
        public var resolvable: @Sendable (String) -> Bool
        /// A command that cannot change the shell's variables, such as an external program.
        public var keepsVariables: @Sendable (Command) -> Bool

        public init(resolvable: @escaping @Sendable (String) -> Bool, keepsVariables: @escaping @Sendable (Command) -> Bool) {
            self.resolvable = resolvable
            self.keepsVariables = keepsVariables
        }
    }

    /// A value the shell passes on as it is: no `$`, quote-free characters only, so splitting and globbing leave it whole.
    public static func isLiteralValue(_ word: Word) -> Bool {
        !word.expands && !word.text.isEmpty && word.text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "._-:/@+,=%".unicodeScalars.contains($0)) }
    }

    /// Nil when the line holds anything the splitter cannot follow.
    public static func parse(_ line: String, resolving: Resolving? = nil) -> ShellCommandLine? {
        guard line.utf8.count <= maximumBytes else { return nil }
        var parser = Parser(Array(line.unicodeScalars), resolving: resolving)
        guard let commands = parser.run(), !commands.contains(where: { $0.words.first.map { reservedWords.contains($0.text) } ?? false }) else { return nil }
        return ShellCommandLine(commands: commands)
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0
        var commands: [Command] = []
        var current = Command()
        var pendingRedirection: String?
        /// After `&&`, `||` or a pipe, which need a command on both sides.
        var dangling = false
        let resolving: Resolving?
        /// Values a `$NAME` takes: set once, unconditionally, by a plain assignment earlier in the line.
        var known: [String: String] = [:]
        var assigned: Set<String> = []
        var poisoned: Set<String> = []
        /// The operator before the current command; empty at the start.
        var previous = ""

        init(_ scalars: [Unicode.Scalar], resolving: Resolving?) {
            self.scalars = scalars
            self.resolving = resolving
        }

        var peek: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

        func peek(_ offset: Int) -> Unicode.Scalar? {
            index + offset < scalars.count ? scalars[index + offset] : nil
        }

        mutating func run() -> [Command]? {
            while let scalar = peek {
                switch scalar {
                case " ", "\t":
                    index += 1
                case "\n", ";":
                    guard endCommand(strict: scalar == ";", next: String(scalar)) else { return nil }
                    index += 1
                case "&":
                    if peek(1) == ">" {
                        guard readRedirection() else { return nil }
                    } else if peek(1) == "&" {
                        guard endCommand(strict: true, next: "&&") else { return nil }
                        dangling = true
                        index += 2
                    } else {
                        guard endCommand(strict: true, next: "&") else { return nil }
                        index += 1
                    }
                case "|":
                    let next = peek(1) == "|" ? "||" : peek(1) == "&" ? "|&" : "|"
                    guard endCommand(strict: true, next: next) else { return nil }
                    dangling = true
                    index += next.unicodeScalars.count
                case "<", ">":
                    guard readRedirection() else { return nil }
                case "(", ")", "`":
                    return nil
                case "#":
                    while let next = peek, next != "\n" { index += 1 }
                default:
                    guard let word = readWord() else { return nil }
                    guard take(word) else { return nil }
                }
            }
            guard pendingRedirection == nil, !dangling || !current.isEmpty else { return nil }
            if !current.isEmpty {
                settle(current, next: "")
                current.joinedBy = previous
                commands.append(current)
            }
            return commands
        }

        /// An operator with nothing before it (`&& x`, `; ;`) is a syntax error the shell refuses, so the line is unreadable; a blank line is not.
        mutating func endCommand(strict: Bool, next: String) -> Bool {
            guard pendingRedirection == nil else { return false }
            if current.isEmpty { return !strict }
            settle(current, next: next)
            current.joinedBy = previous
            commands.append(current)
            current = Command()
            dangling = false
            previous = next
            return true
        }

        /// Learns a plain assignment that always runs and always lasts; forgets what a command could have changed.
        mutating func settle(_ command: Command, next: String) {
            guard let resolving else { return }
            guard command.words.isEmpty, command.redirections.isEmpty else {
                for assignment in command.assignments { forget(assignment.name) }
                if !resolving.keepsVariables(command) { known.removeAll() }
                return
            }
            let always = ["", ";", "\n", "&"].contains(previous) && [";", "\n", "&&"].contains(next)
            for (name, value) in command.assignments {
                if !resolving.resolvable(name) {
                    forget(name)
                    known.removeAll()
                } else if always, !poisoned.contains(name), ShellCommandLine.isLiteralValue(value) {
                    known[name] = value.text
                } else {
                    forget(name)
                }
            }
        }

        mutating func forget(_ name: String) {
            known[name] = nil
            poisoned.insert(name)
        }

        /// At a `$` that expands: the value and the length of `$NAME` or `${NAME}` when the line set it, else nil.
        func resolved() -> (value: String, length: Int)? {
            guard resolving != nil else { return nil }
            let braced = peek(1) == "{"
            var end = index + (braced ? 2 : 1)
            let start = end
            while end < scalars.count, scalars[end] == "_" || (scalars[end].isASCII && (scalars[end].properties.isAlphabetic || ("0"..."9").contains(scalars[end]))) { end += 1 }
            guard end > start, !("0"..."9").contains(scalars[start]) else { return nil }
            let name = String(String.UnicodeScalarView(scalars[start..<end]))
            if braced {
                guard end < scalars.count, scalars[end] == "}" else { return nil }
                end += 1
            }
            if end < scalars.count, ["[", ":", "{", "(", "."].contains(scalars[end]) { return nil }
            guard let value = known[name] else { return nil }
            return (value, end - index)
        }

        mutating func take(_ word: (word: Word, digitsOnly: Bool, dollar: Bool)) -> Bool {
            if let operation = pendingRedirection {
                current.redirections.append(Redirection(operation: operation, target: word.word))
                pendingRedirection = nil
                return true
            }
            if word.digitsOnly, let next = peek, next == ">" || next == "<" {
                return readRedirection(fd: word.word.text)
            }
            if current.words.isEmpty, let equals = word.word.text.firstIndex(of: "="), isName(word.word.text[..<equals]) {
                let name = String(word.word.text[..<equals])
                let value = String(word.word.text[word.word.text.index(after: equals)...])
                current.assignments.append((name, Word(value, expands: word.word.expands)))
                if assigned.contains(name) || word.dollar { forget(name) }
                assigned.insert(name)
                return true
            }
            current.words.append(word.word)
            return true
        }

        func isName(_ text: Substring) -> Bool {
            guard let first = text.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return false }
            return text.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) }
        }

        /// `>`, `>>`, `<`, `>&`, `&>`, `>|`, `2>` and the like; a here-document or process substitution is unreadable.
        mutating func readRedirection(fd: String = "") -> Bool {
            guard pendingRedirection == nil else { return false }
            var operation = fd
            if peek == "&" {
                operation.append("&")
                index += 1
            }
            guard let first = peek else { return false }
            operation.unicodeScalars.append(first)
            index += 1
            if first == "<", peek == "<" || peek == "(" { return false }
            if first == ">", peek == "(" { return false }
            if first == ">", let next = peek, next == ">" || next == "|" || next == "&" {
                operation.unicodeScalars.append(next)
                index += 1
            } else if first == "<", peek == "&" || peek == ">" {
                operation.unicodeScalars.append(peek!)
                index += 1
            }
            pendingRedirection = operation
            return true
        }

        /// One word up to the next unquoted blank or operator.
        mutating func readWord() -> (word: Word, digitsOnly: Bool, dollar: Bool)? {
            var text = String.UnicodeScalarView()
            var expands = false
            var quoted = false
            var dollar = false
            loop: while let scalar = peek {
                switch scalar {
                case " ", "\t", "\n", ";", "&", "|", "<", ">", "(", ")":
                    break loop
                case "`":
                    return nil
                case "\\":
                    guard let next = peek(1) else { return nil }
                    index += 2
                    if next != "\n" { text.append(next) }
                    quoted = true
                case "'":
                    index += 1
                    while let inner = peek, inner != "'" {
                        text.append(inner)
                        index += 1
                    }
                    guard peek == "'" else { return nil }
                    index += 1
                    quoted = true
                case "\"":
                    index += 1
                    while let inner = peek, inner != "\"" {
                        if inner == "`" { return nil }
                        if inner == "$" {
                            guard let kind = self.dollar() else { return nil }
                            dollar = true
                            if kind, let found = resolved() {
                                text.append(contentsOf: found.value.unicodeScalars)
                                index += found.length
                                continue
                            }
                            if kind { expands = true }
                            text.append(inner)
                            index += 1
                            continue
                        }
                        if inner == "\\", let next = peek(1), ["$", "`", "\"", "\\", "\n"].contains(next) {
                            if next != "\n" { text.append(next) }
                            index += 2
                            continue
                        }
                        text.append(inner)
                        index += 1
                    }
                    guard peek == "\"" else { return nil }
                    index += 1
                    quoted = true
                case "$":
                    if peek(1) == "'" { return nil }
                    guard let kind = self.dollar() else { return nil }
                    dollar = true
                    if kind, let found = resolved() {
                        text.append(contentsOf: found.value.unicodeScalars)
                        index += found.length
                        quoted = true
                        continue
                    }
                    if kind { expands = true }
                    text.append(scalar)
                    index += 1
                case "*", "?", "[", "{", "}", "~":
                    if scalar != "~" || text.isEmpty { expands = true }
                    text.append(scalar)
                    index += 1
                default:
                    text.append(scalar)
                    index += 1
                }
            }
            let string = String(text)
            let digitsOnly = !quoted && !string.isEmpty && string.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
            return (Word(string, expands: expands), digitsOnly, dollar)
        }

        /// At a `$`: true for an expansion, false for a literal dollar, nil for a command or arithmetic substitution.
        func dollar() -> Bool? {
            guard let next = peek(1) else { return false }
            if next == "(" { return nil }
            if next == "{" || next == "_" || next == "?" || next == "@" || next == "*" || next == "#" || next == "!" || next == "$" || next == "-" || next == "=" || next == "~" || next == "^" || next == "+" { return true }
            if next.isASCII, next.properties.isAlphabetic || ("0"..."9").contains(next) { return true }
            return false
        }
    }
}
