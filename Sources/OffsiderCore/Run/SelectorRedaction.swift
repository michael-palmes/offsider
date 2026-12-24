import Foundation

/// Keeps mask, grep and exclude selectors, text checked against a value, and the account `login --identity` names, out of run manifests and batch records, since they often spell personal data.
public enum SelectorRedaction {
    /// Options whose values become `<N characters>`. `--mask-id` values are the app's own element ids and `--mask-region` values are coordinates, so both stay.
    public static let options: Set<String> = ["--mask-text", "--mask-label", "--mask-label-contains", "--grep", "--exclude"]
    /// Options whose one value becomes `<redacted>`, keeping not even its length: `login --identity` is a test account's email, `--has-value` or `--value` can be a password someone checks a field for, and `app launch --arg` and `--extra` may carry a token.
    public static let withheld: Set<String> = ["--identity", "--has-value", "--value", "--arg", "--extra"]

    /// The tokens with each selector value as `<N characters>` and each withheld value as `<redacted>`, in `--option value ...` and `--option=value` forms. `command` is the first token unless given; `slider --value` is a percentage and stays.
    public static func redacted(_ tokens: [String], of command: String? = nil) -> [String] {
        let withheld = (command ?? tokens.first) == "slider" ? withheld.subtracting(["--value"]) : withheld
        var result: [String] = []
        var taking: String?
        for token in tokens {
            if let option = taking, withheld.contains(option) || !token.hasPrefix("-") {
                if withheld.contains(option) {
                    result.append(BatchStepRedaction.marker)
                    taking = nil
                } else {
                    result.append(BatchStepRedaction.characterCount(token))
                }
                continue
            }
            taking = options.contains(token) || withheld.contains(token) ? token : nil
            if let equals = token.firstIndex(of: "=") {
                let name = String(token[..<equals])
                let value = String(token[token.index(after: equals)...])
                if withheld.contains(name) {
                    result.append(String(token[...equals]) + BatchStepRedaction.marker)
                    continue
                }
                if options.contains(name) {
                    result.append(String(token[...equals]) + BatchStepRedaction.characterCount(value))
                    continue
                }
            }
            result.append(token)
        }
        return result
    }

    /// Whether a line that could not be split into tokens may still hold a selector or a withheld value.
    public static func mentionsSelector(_ line: String) -> Bool {
        options.union(withheld).contains { line.contains($0) }
    }
}
