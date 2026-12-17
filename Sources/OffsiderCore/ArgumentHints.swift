import Foundation

/// Options that do not exist, matched before parsing so the error names the right one instead of "unknown option"; never remapped.
public enum ArgumentHints {
    public struct Hint: Equatable, Sendable {
        public let message: String
        /// A name removed in 0.3.0 or 0.13.0, reported as `legacy_argument`; otherwise a plain usage error.
        public let isLegacy: Bool

        public init(message: String, isLegacy: Bool) {
            self.message = message
            self.isLegacy = isLegacy
        }
    }

    public static let udidMessage = "--udid was renamed to --device in 0.3.0. Run offsider devices to find device IDs."
    public static let listSimulatorsMessage = "list-simulators was renamed to list-devices in 0.3.0."

    /// `device-access` became `devices add`, `remove` and `status` in 0.13.0.
    public static func deviceAccessMessage(_ subcommand: String?) -> String {
        switch subcommand {
        case "allow": return "device-access allow was renamed to devices add in 0.13.0: run offsider devices add."
        case "remove": return "device-access remove was renamed to devices remove in 0.13.0: run offsider devices remove."
        default: return "device-access was renamed to devices status in 0.13.0: run offsider devices status."
        }
    }

    private static let internalBrokerCommand = "hid-broker"

    /// `credential` takes its action first, so a permission rule such as `offsider credential remove*` sees every write.
    public static let credentialActionFirst = "Put the action straight after credential, such as offsider credential status --app com.example.app."

    /// The options a permission rule matches from the start of the command: `type --file` types a file's contents.
    static let flagsFirst = ["type": "--file"]

    public static func flagFirst(command: String, flag: String) -> String {
        "Put \(flag) straight after \(command), such as offsider \(command) \(flag)\(flag == "--file" ? " notes.txt" : "") --device <id>."
    }

    /// Setters that change the whole device, whichever app is in front; a stray `--app <id>` would land in their argument.
    static let deviceWide = ["appearance", "content-size", "orientation", "posture", "stay-awake"]

    public static func takesNoApp(_ command: String) -> String {
        "\(command) changes the whole device, whichever app is in front, so it takes no --app. Run it without --app."
    }

    /// Per command: an option it lacks, and what to use instead.
    static let misnamed: [String: [String: String]] = Dictionary(uniqueKeysWithValues: deviceWide.map { ($0, ["--app": takesNoApp($0)]) }).merging([
        "wait": partialLabel("wait").merging([
            "--verify-timeout": "wait takes --timeout <seconds>, not --verify-timeout.",
        ]) { $1 },
        "assert": partialLabel("assert").merging([
            "--timeout": "assert checks once and has no --timeout. To wait for the condition, run offsider wait with the same selector and --timeout <seconds>.",
        ]) { $1 },
        "tap": partialLabel("tap").merging([
            "--timeout": "tap has no --timeout: --wait-timeout <seconds> waits for the element to appear, and --verify-timeout <seconds> (with --verify) waits for the tap's effect.",
        ]) { $1 },
        "slider": partialLabel("slider"),
        "describe-ui": [
            "--json": "describe-ui prints JSON by default and takes --json only with --find; --format chooses json, ndjson or text.",
        ],
        "turnstile": Dictionary(uniqueKeysWithValues: ["--timeout", "--poll-interval", "--jitter", "--seed"].map { ($0, turnstileReadOnly) }),
        "shutdown": [
            "--device": "shutdown takes the name as its argument, not --device, such as offsider shutdown <name>.",
        ],
        "login": [
            "--turnstile": "login no longer takes --turnstile: it never taps Turnstile, and stops with turnstile_required when a widget is on screen so a person can complete it.",
        ],
    ]) { $0.merging($1) { own, _ in own } }

    public static let turnstileReadOnly = "turnstile no longer taps; it reads the widget's state. A checkbox or challenge is for a person: --wait <seconds> carries on when it passes."

    /// `--label-prefix` and `--label-includes`, guesses at `--label-contains`.
    private static func partialLabel(_ command: String) -> [String: String] {
        let message = "\(command) takes --label-contains <text> for part of a label, in the same case."
        return ["--label-prefix": message, "--label-includes": message]
    }

    /// The hint for `arguments` (without the executable path), or nil to leave them to the parser.
    public static func hint(for arguments: [String]) -> Hint? {
        guard let first = arguments.first, first != internalBrokerCommand else { return nil }
        if first == "list-simulators" {
            return Hint(message: listSimulatorsMessage, isLegacy: true)
        }
        if first == "device-access" {
            return Hint(message: deviceAccessMessage(arguments.dropFirst().first), isLegacy: true)
        }
        let options = arguments.prefix { $0 != "--" }
        if options.contains(where: { matches($0, "--udid") }) {
            return Hint(message: udidMessage, isLegacy: true)
        }
        if first == "credential", let next = arguments.dropFirst().first, next.hasPrefix("-"), next != "--help", next != "-h" {
            return Hint(message: credentialActionFirst, isLegacy: false)
        }
        if let flag = flagsFirst[first], options.dropFirst(2).contains(where: { matches($0, flag) }) {
            return Hint(message: flagFirst(command: first, flag: flag), isLegacy: false)
        }
        guard let table = misnamed[first] else { return nil }
        if first == "describe-ui", options.contains("--find") { return nil }
        for option in options.dropFirst() {
            if let message = table.first(where: { matches(option, $0.key) })?.value {
                return Hint(message: message, isLegacy: false)
            }
        }
        return nil
    }

    /// The letters written as `--x` or `--x=<value>` before any `--`, in order and once each.
    public static func doubleDashedLetters(_ arguments: [String]) -> [Character] {
        var letters: [Character] = []
        for argument in arguments.prefix(while: { $0 != "--" }) where argument.hasPrefix("--") {
            let name = argument.dropFirst(2).prefix { $0 != "=" }
            guard name.count == 1, let letter = name.first, letter.isASCII, letter.isLetter, !letters.contains(letter) else { continue }
            letters.append(letter)
        }
        return letters
    }

    /// `Use -x, not --x.` for each written letter the command takes only with one dash; nil when none is.
    public static func oneDashHint(written: [Character], oneDashOnly: Set<Character>) -> Hint? {
        let wrong = written.filter(oneDashOnly.contains)
        guard !wrong.isEmpty else { return nil }
        let listed = { (dashes: String) in wrong.map { dashes + String($0) }.joined(separator: " and ") }
        return Hint(message: "Use \(listed("-")), not \(listed("--")).", isLegacy: false)
    }

    /// Whether the options before any `--` ask for `--json`, so a failure before the command parses still prints its envelope.
    public static func asksForJSON(_ arguments: [String]) -> Bool {
        arguments.prefix { $0 != "--" }.contains("--json")
    }

    private static func matches(_ argument: String, _ option: String) -> Bool {
        argument == option || argument.hasPrefix(option + "=")
    }
}
