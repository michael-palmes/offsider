import Foundation

/// The options every command takes, lifted out of the line wherever they stand before `--`, so each still reads as one plain `offsider <command>` call.
public enum GlobalArguments {
    public static let valued: Set<String> = ["--lease", "--deadline", "--session-idle"]
    public static let flags: Set<String> = ["--timings"]
    /// Options whose next word is always theirs, so an app argument such as `--timings` stays the app's.
    public static let verbatim: Set<String> = ["--arg", "--extra"]

    public static var names: [String] { (valued.union(flags)).sorted() }

    /// The global words and the rest, each in its order; a valued option followed by nothing or by another option is kept alone, so its parse names what is missing.
    public static func split(_ arguments: [String]) -> (global: [String], rest: [String]) {
        var global: [String] = []
        var rest: [String] = []
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let word = arguments[index]
            if word == "--" {
                rest += arguments[index...]
                break
            }
            let name = word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word
            if verbatim.contains(word), index + 1 < arguments.endIndex {
                rest += arguments[index...(index + 1)]
                index += 1
            } else if valued.contains(word) {
                global.append(word)
                let next = index + 1
                if next < arguments.endIndex, !arguments[next].hasPrefix("-") {
                    global.append(arguments[next])
                    index = next
                }
            } else if flags.contains(word) || (word.hasPrefix("--") && word.contains("=") && (valued.contains(name) || flags.contains(name))) {
                global.append(word)
            } else {
                rest.append(word)
            }
            index += 1
        }
        return (global, rest)
    }
}
