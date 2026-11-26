import Foundation

/// A Bash command line split the way the agent hook needs it: simple commands joined by `&&`, `||`, `;`, `|`, `|&`, `&` or newlines.
/// Anything it cannot read with confidence (substitutions, subshells, groups, here-documents, control flow, unbalanced quotes) makes the whole line unreadable.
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

    /// Nil when the line holds anything the splitter cannot follow.
    public static func parse(_ line: String) -> ShellCommandLine? {
        guard line.utf8.count <= maximumBytes else { return nil }
        var parser = Parser(Array(line.unicodeScalars))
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

        init(_ scalars: [Unicode.Scalar]) {
            self.scalars = scalars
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
                    guard endCommand(strict: scalar == ";") else { return nil }
                    index += 1
                case "&":
                    if peek(1) == ">" {
                        guard readRedirection() else { return nil }
                    } else if peek(1) == "&" {
                        guard endCommand(strict: true) else { return nil }
                        dangling = true
                        index += 2
                    } else {
                        guard endCommand(strict: true) else { return nil }
                        index += 1
                    }
                case "|":
                    guard endCommand(strict: true) else { return nil }
                    dangling = true
                    index += peek(1) == "|" || peek(1) == "&" ? 2 : 1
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
            if !current.isEmpty { commands.append(current) }
            return commands
        }

        /// An operator with nothing before it (`&& x`, `; ;`) is a syntax error the shell refuses, so the line is unreadable; a blank line is not.
        mutating func endCommand(strict: Bool) -> Bool {
            guard pendingRedirection == nil else { return false }
            if current.isEmpty { return !strict }
            commands.append(current)
            current = Command()
            dangling = false
            return true
        }

        mutating func take(_ word: (word: Word, digitsOnly: Bool)) -> Bool {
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
        mutating func readWord() -> (word: Word, digitsOnly: Bool)? {
            var text = String.UnicodeScalarView()
            var expands = false
            var quoted = false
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
                            guard let kind = dollar() else { return nil }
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
                    guard let kind = dollar() else { return nil }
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
            return (Word(string, expands: expands), digitsOnly)
        }

        /// At a `$`: true for an expansion, false for a literal dollar, nil for a command or arithmetic substitution.
        func dollar() -> Bool? {
            guard let next = peek(1) else { return false }
            if next == "(" { return nil }
            if next == "{" || next == "_" || next == "?" || next == "@" || next == "*" || next == "#" || next == "!" || next == "$" || next == "-" { return true }
            if next.isASCII, next.properties.isAlphabetic || ("0"..."9").contains(next) { return true }
            return false
        }
    }
}
