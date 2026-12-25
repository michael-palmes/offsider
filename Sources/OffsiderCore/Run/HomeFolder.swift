import CryptoKit
import Darwin
import Foundation

/// The account's home folder, which every file in an evidence run writes as `~`, so sharing the run does not share the account's name.
public struct HomeFolder: Sendable {
    /// Links resolved, as a run records every path.
    public let path: String
    private let mention: NSRegularExpression?

    /// From the password database, so `HOME` moves neither what is shortened nor the file a `~` names.
    @TaskLocal public static var current = HomeFolder(path: UserConfigDirectory.home() ?? NSHomeDirectory())

    public init(path: String) {
        self.path = RunFolder.canonical(path)
        mention = Self.pattern(for: [path, self.path])
    }

    /// Tells this folder from another one without naming it: its inode and creation time, hashed. The device number is left out, as a restart can change it.
    var key: String? {
        var info = stat()
        guard unsafe stat(path, &info) == 0 else { return nil }
        let born = info.st_birthtimespec
        return AuditRecord.hex(SHA256.hash(data: Data("\(info.st_ino):\(born.tv_sec).\(born.tv_nsec)".utf8)).prefix(8))
    }

    /// `text` with the folder's path written `~` wherever it stands, also with JSON's `\/`, a URL's `%2F` or the `-` agents name their folders with for its slashes.
    public func shortened(_ text: String) -> String {
        guard let mention else { return text }
        return mention.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "~")
    }

    /// `shortened` for a sentence that holds a command to paste: a quoted path opens its quote after `~/`, where a shell still expands it.
    func shortenedCommand(_ text: String) -> String {
        shortened(text.replacingOccurrences(of: "'\(path)/", with: "~/'"))
    }

    /// A saved command with an agent's folder name whole again: a shell expands `~/app`, never `/tmp/~-app`.
    func wholeCommand(_ text: String) -> String {
        guard let name = Self.hyphenated(path) else { return text }
        return text.replacingOccurrences(of: "(?<=[^/]/)~", with: NSRegularExpression.escapedTemplate(for: name), options: .regularExpression)
    }

    /// `/Users/me` as `-Users-me`; nil for a folder at the root, whose name alone could be any word.
    private static func hyphenated(_ path: String) -> String? {
        let names = path.split(separator: "/")
        guard names.count > 1 else { return nil }
        return names.map { "-" + $0.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression) }.joined()
    }

    /// The path in any of those spellings, but not as the start of a longer name; repeats are bounded, as a log can hold anything.
    private static func pattern(for paths: Set<String>) -> NSRegularExpression? {
        let slash = #"(?:\\{0,64}/|%(?:25){0,4}2[Ff])"#
        let folders = paths.map { $0.split(separator: "/").map(String.init) }.filter { !$0.isEmpty }
        let spellings = folders.map { $0.map { slash + NSRegularExpression.escapedPattern(for: $0) }.joined() } + paths.compactMap(hyphenated)
        guard !spellings.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: "(?:\(spellings.sorted { $0.count > $1.count }.joined(separator: "|")))(?![A-Za-z0-9_])")
    }
}
