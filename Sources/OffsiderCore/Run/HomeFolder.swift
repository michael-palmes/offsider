import CryptoKit
import Darwin
import Foundation

/// The account's home folder, which every file in an evidence run writes as `~`, so sharing the run does not share the account's name.
public struct HomeFolder: Sendable {
    /// Links resolved, as a run records every path.
    public let path: String
    /// `/Users/me` as agents name a folder after it, `-Users-me`; nil for a home at the root, whose name alone could be any word.
    private let agentName: String?
    private let mention: NSRegularExpression?
    private let quoted: NSRegularExpression?

    /// From the password database, so `HOME` moves neither what is shortened nor the file a `~` names.
    @TaskLocal public static var current = HomeFolder(path: UserConfigDirectory.home() ?? NSHomeDirectory())

    public init(path: String) {
        self.path = RunFolder.canonical(path)
        agentName = Self.hyphenated(self.path)
        mention = Self.pattern(for: [path, self.path])
        quoted = Self.quotedPattern(for: self.path)
    }

    /// Tells this folder from another one without naming it: its inode and creation time, hashed. The device number is left out, as a restart can change it.
    var key: String? {
        var info = stat()
        guard unsafe stat(path, &info) == 0 else { return nil }
        let born = info.st_birthtimespec
        return AuditRecord.hex(SHA256.hash(data: Data("\(info.st_ino):\(born.tv_sec).\(born.tv_nsec)".utf8)).prefix(8))
    }

    /// `text` with the folder's path written `~` wherever it stands, in any letter case, also with doubled slashes, JSON's `\/`, a URL's `%2F` or the `-` agents name their folders with for its slashes.
    public func shortened(_ text: String) -> String {
        mention.map { Self.replace($0, in: text, with: "~") } ?? text
    }

    /// `shortened` for a sentence that holds a command to paste: a quoted path opens its quote after `~/`, where a shell still expands it.
    func shortenedCommand(_ text: String) -> String {
        shortened(quoted.map { Self.replace($0, in: text, with: "~/'") } ?? text)
    }

    /// A saved command with an agent's folder name whole again: a shell expands `~/app`, never `/tmp/~-app`. A `~me` is another's, as in a link.
    func wholeCommand(_ text: String) -> String {
        guard let agentName else { return text }
        return text.replacingOccurrences(of: "(?<=[^/]/)~" + Self.end, with: NSRegularExpression.escapedTemplate(for: agentName), options: .regularExpression)
    }

    /// `path` as `run.json` holds it: `~/app` in the home folder, `~//tmp/~-app` for one elsewhere that names it, any other as it is.
    /// After that first `~`, `~` is `agentName`, `~1` this folder's path and `~0` a `~` of the path's own, so `wholePath` gives back exactly this path.
    func savedPath(_ path: String) -> String {
        let inside = path.hasPrefix(self.path + "/")
        let own = (inside ? String(path.dropFirst(self.path.count)) : path).replacingOccurrences(of: "~", with: "~0")
        let short = [(self.path, "~1"), (agentName, "~")].reduce(own) { text, spelling in
            guard let whole = spelling.0 else { return text }
            return text.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: whole) + Self.end, with: spelling.1, options: .regularExpression)
        }
        if inside { return "~" + short }
        return short == own ? path : "~/" + short
    }

    /// The path `savedPath` wrote as `saved`; nil for anything it would not have written.
    func wholePath(_ saved: String) -> String? {
        guard saved.hasPrefix("~/") else { return nil }
        let own = saved.dropFirst()
            .replacingOccurrences(of: "~(?![01])", with: NSRegularExpression.escapedTemplate(for: agentName ?? "~"), options: .regularExpression)
            .replacingOccurrences(of: "~1", with: path).replacingOccurrences(of: "~0", with: "~")
        let whole = own.hasPrefix("//") ? String(own.dropFirst()) : path + own
        return savedPath(whole) == saved ? whole : nil
    }

    /// Where a folder's name stops, so another account whose name starts with this one's is left alone.
    private static let end = "(?![A-Za-z0-9_])"

    private static func replace(_ pattern: NSRegularExpression, in text: String, with template: String) -> String {
        pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func hyphenated(_ path: String) -> String? {
        let names = path.split(separator: "/")
        guard names.count > 1 else { return nil }
        return names.map { "-" + $0.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression) }.joined()
    }

    /// The path in any of those spellings, in another letter case only where a path can start, so a link's `/users/me` stays; repeats are bounded, as a log can hold anything.
    private static func pattern(for paths: Set<String>) -> NSRegularExpression? {
        let slash = #"(?:\\{0,64}(?:/|u002[Ff])|%(?:25){0,4}2[Ff])"#
        let folders = paths.map { $0.split(separator: "/").map(String.init) }.filter { !$0.isEmpty }
        let spellings = folders.map { slash + $0.map(NSRegularExpression.escapedPattern).joined(separator: slash + "{1,8}") } + paths.compactMap(hyphenated)
        guard !spellings.isEmpty else { return nil }
        let any = "(?:\(spellings.sorted { $0.count > $1.count }.joined(separator: "|")))"
        return try? NSRegularExpression(pattern: "(?:\(any)|(?<![A-Za-z0-9\\\\])(?i:\(any)))" + end)
    }

    /// An opening quote and the path after it, up to the slash that follows.
    private static func quotedPattern(for path: String) -> NSRegularExpression? {
        let names = path.split(separator: "/").map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !names.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: "'/+" + names.joined(separator: "/+") + "/+", options: .caseInsensitive)
    }
}
