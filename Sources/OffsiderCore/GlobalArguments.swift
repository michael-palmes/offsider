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
        let lifted = lifted(arguments)
        return (arguments.indices.filter(lifted.contains).map { arguments[$0] }, arguments.indices.filter { !lifted.contains($0) }.map { arguments[$0] })
    }

    /// `arguments` with each value given to the global `option` replaced, every other word left as it stands.
    public static func replacing(_ option: String, with value: String, in arguments: [String]) -> [String] {
        var words = arguments
        for index in lifted(arguments) {
            if arguments[index].hasPrefix(option + "=") {
                words[index] = "\(option)=\(value)"
            } else if arguments[index] == option, index + 1 < arguments.endIndex, !arguments[index + 1].hasPrefix("-") {
                words[index + 1] = value
            }
        }
        return words
    }

    /// The positions of the global words.
    private static func lifted(_ arguments: [String]) -> Set<Int> {
        var lifted: Set<Int> = []
        var index = arguments.startIndex
        while index < arguments.endIndex, arguments[index] != "--" {
            let word = arguments[index]
            let name = word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word
            if verbatim.contains(word) {
                index += 1
            } else if valued.contains(word) {
                lifted.insert(index)
                let next = index + 1
                if next < arguments.endIndex, !arguments[next].hasPrefix("-") {
                    lifted.insert(next)
                    index = next
                }
            } else if flags.contains(word) || (word.hasPrefix("--") && word.contains("=") && (valued.contains(name) || flags.contains(name))) {
                lifted.insert(index)
            }
            index += 1
        }
        return lifted
    }
}
