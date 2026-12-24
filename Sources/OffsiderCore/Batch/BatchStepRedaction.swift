import Foundation

/// Keeps a `type` step's text and a `key-sequence` step's keycodes out of batch records and errors: the agent wrote the step, so it already knows it.
public enum BatchStepRedaction {
    public static let marker = "<redacted>"

    /// `type`'s flags; a test checks these and `valueOptions` against its help.
    public static let flags: Set<String> = ["--stdin", "--replace", "--allow-path", "--topmost", "--unlisted-field", "--verify", "--verify-ignore-text", "--screenshot-on-fail", "--json", "--help", "-h"]
    /// `type`'s options that take a value, kept with their value.
    public static let valueOptions: Set<String> = ["--file", "--verify-timeout", "--verify-id", "--retries", "--into-id", "--into-label", "--into-label-contains", "--require-focus-id", "--nth", "--app", "--device", "--wait-lock"]

    /// A `type` line with its text as `<N characters>` and every option kept; other lines with their mask and grep selectors as `<N characters>`.
    /// With `stopped`, for a step that ended in an error, the `--has-value` text is the marker too: the field may hold a password.
    public static func redactedLine(_ line: String, tokens: [String]?, stopped: Bool = false) -> String {
        guard let tokens else {
            if isTypeLine(line) { return "type <unparsed>" }
            if isKeySequenceLine(line) { return "key-sequence <unparsed>" }
            guard SelectorRedaction.mentionsSelector(line) || (stopped && line.contains(checkedOption)) else { return line }
            let kind = line.prefix { !$0.isWhitespace }
            let named = !kind.isEmpty && kind.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "-") }
            return (named ? "\(kind) " : "") + "<unparsed>"
        }
        if tokens.first == "key-sequence" { return redactedKeySequence(tokens).joined(separator: " ") }
        guard tokens.first == "type" else {
            let selectors = SelectorRedaction.redacted(tokens)
            let redacted = stopped ? hidingCheckedText(selectors) : selectors
            return redacted == tokens ? line : redacted.joined(separator: " ")
        }
        var output = ["type"]
        var text: [String] = []
        var countIndex: Int?
        classify(tokens) { token, isText in
            if isText {
                text.append(token)
                if countIndex == nil {
                    countIndex = output.count
                    output.append("")
                }
            } else {
                output.append(token)
            }
        }
        if let countIndex {
            output[countIndex] = characterCount(text.joined(separator: " "))
        }
        return output.joined(separator: " ")
    }

    private static let checkedOption = "--has-value"

    /// The tokens with what follows `--has-value` as one marker, up to the next option, so words left unquoted go too.
    private static func hidingCheckedText(_ tokens: [String]) -> [String] {
        var output: [String] = []
        var hidden: Int?
        for token in tokens {
            if let count = hidden, count == 0 || !token.hasPrefix("-") {
                if count == 0 { output.append(marker) }
                hidden = count + 1
            } else if token.hasPrefix(checkedOption + "=") {
                output.append(checkedOption + "=" + marker)
                hidden = 1
            } else {
                output.append(token)
                hidden = token == checkedOption ? 0 : nil
            }
        }
        return output
    }

    /// The step with its keycodes as `<N keys>`, in `--keycodes 4,5` and `--keycodes=4,5` forms.
    private static func redactedKeySequence(_ tokens: [String]) -> [String] {
        var output: [String] = []
        var takingKeys = false
        for token in tokens {
            if takingKeys {
                output.append(keyCount(token))
                takingKeys = false
            } else if token.hasPrefix("--keycodes=") {
                output.append("--keycodes=" + keyCount(String(token.dropFirst("--keycodes=".count))))
            } else {
                takingKeys = token == "--keycodes"
                output.append(token)
            }
        }
        return output
    }

    private static func keyCount(_ keycodes: String) -> String {
        let count = keycodes.split(separator: ",").count
        return "<\(count) key\(count == 1 ? "" : "s")>"
    }

    /// The tokens of a `type` step that are text rather than options or their values, or a `key-sequence` step's list of keycodes; one code spells nothing, and scrubbing it would cut its digits from the rest of the message.
    public static func textTokens(_ tokens: [String]) -> [String] {
        if tokens.first == "key-sequence" {
            let codes = tokens.enumerated().compactMap { index, token -> String? in
                if token.hasPrefix("--keycodes=") { return String(token.dropFirst("--keycodes=".count)) }
                return index > 0 && tokens[index - 1] == "--keycodes" ? token : nil
            }
            return codes.filter { $0.contains(",") }
        }
        guard tokens.first == "type" else { return [] }
        var result: [String] = []
        classify(tokens) { token, isText in
            if isText { result.append(token) }
        }
        return result
    }

    /// Calls `visit` for each token after `type`, saying whether it is text; `--` is kept as an option.
    private static func classify(_ tokens: [String], visit: (String, Bool) -> Void) {
        var index = 1
        var afterTerminator = false
        while index < tokens.count {
            let token = tokens[index]
            if afterTerminator {
                visit(token, true)
            } else if token == "--" {
                afterTerminator = true
                visit(token, false)
            } else if flags.contains(token) || valueOptions.contains(where: { token.hasPrefix($0 + "=") }) {
                visit(token, false)
            } else if valueOptions.contains(token) {
                visit(token, false)
                if index + 1 < tokens.count {
                    index += 1
                    visit(tokens[index], false)
                }
            } else {
                visit(token, true)
            }
            index += 1
        }
    }

    /// Replaces each secret (longest first) with the marker, so a parse error cannot echo a step's text.
    public static func scrub(_ message: String, removing secrets: [String]) -> String {
        secrets.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.reduce(message) { text, secret in
            text.replacingOccurrences(of: secret, with: marker)
        }
    }

    public static func isTypeLine(_ line: String) -> Bool {
        line == "type" || line.hasPrefix("type ") || line.hasPrefix("type\t")
    }

    public static func isKeySequenceLine(_ line: String) -> Bool {
        line == "key-sequence" || line.hasPrefix("key-sequence ") || line.hasPrefix("key-sequence\t")
    }

    static func characterCount(_ text: String) -> String {
        let count = text.precomposedStringWithCanonicalMapping.count
        return "<\(count) character\(count == 1 ? "" : "s")>"
    }
}
