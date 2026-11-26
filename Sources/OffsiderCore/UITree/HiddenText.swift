import Foundation

/// How a mask hides an element's label or value: only its shape, so a selector can tell when the hidden part could never be what it asks for, and never learns the hidden text.
public enum HiddenText: Equatable, Sendable {
    case shown
    /// Spans cut out of a label that otherwise shows: `parts` around them, one more than `holes`, as written.
    case spans(parts: [String], holes: [Hole])
    /// Hidden whole because an email address is somewhere in it.
    case holdingEmail
    /// Hidden whole: a rule names the element or one above it, or it copies other hidden text.
    case whole

    /// What a span held: an email address, or a match of the mask's value pattern.
    public enum Hole: Equatable, Sendable {
        case email
        case pattern
    }

    public var isHidden: Bool { self != .shown }

    /// Whether hidden text could equal `wanted` as written or folded (text equal as written folds equal, so the fold alone decides); the same for every text of this shape.
    public func couldEqual(_ wanted: String, pattern: SpanPattern? = nil) -> Bool {
        let wanted = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .shown: return false
        case .whole: return true
        case .holdingEmail: return Self.holdsAt(wanted) || Self.holdsAt(SelectorText.folded(wanted))
        case .spans(let parts, let holes):
            guard Self.patternsMeetPlainText(parts: parts, holes: holes) else { return true }
            let checked = pattern?.characters != nil && wanted.utf16.count <= HoleTemplate.maximumChecked ? pattern : nil
            let template = HoleTemplate(parts: Self.foldedParts(parts), holes: holes.map { $0 == .email ? .address : checked == nil ? .any : .checked })
            let text = Self.decomposed(SelectorText.folded(wanted))
            guard let regex = checked?.regex else { return template.matchesWhole(text) }
            let full = Self.string(text)
            let offsets = Self.utf16Offsets(text)
            return template.matchesWhole(text) { range in
                let span = NSRange(location: offsets[range.lowerBound], length: offsets[range.upperBound] - offsets[range.lowerBound])
                return regex.firstMatch(in: full, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds], range: span)?.range == span
            }
        }
    }

    /// Whether hidden text, folded as `--label-contains` folds it, could hold the folded `wanted`; the same for every hidden text of the same shape.
    public func couldContain(_ wanted: String, pattern: SpanPattern? = nil) -> Bool {
        let folded = SelectorText.folded(wanted)
        guard !folded.isEmpty else { return false }
        switch self {
        case .shown: return false
        case .whole, .holdingEmail: return true
        case .spans(let parts, let holes):
            guard Self.patternsMeetPlainText(parts: parts, holes: holes) else { return true }
            var kinds: [HoleTemplate.Kind] = []
            for hole in holes {
                if hole == .email {
                    kinds.append(.address)
                } else if let characters = pattern?.characters {
                    kinds.append(.characters(characters))
                } else {
                    return true
                }
            }
            return HoleTemplate(parts: Self.foldedParts(parts), holes: kinds).holds(Self.decomposed(folded))
        }
    }

    /// A pattern's span next to text folding changes, an odd space or a joining mark, may fold into it.
    private static func patternsMeetPlainText(parts: [String], holes: [Hole]) -> Bool {
        holes.indices.allSatisfy { index in
            holes[index] == .email || ((parts[index].unicodeScalars.last?.isASCII ?? true) && (parts[index + 1].unicodeScalars.first?.isASCII ?? true))
        }
    }

    private static func utf16Offsets(_ scalars: [Unicode.Scalar]) -> [Int] {
        var offsets = [0]
        offsets.reserveCapacity(scalars.count + 1)
        for scalar in scalars { offsets.append(offsets[offsets.count - 1] + scalar.utf16.count) }
        return offsets
    }

    /// The parts of `label` around what `pattern` and then `email` hide, as `TreeValueMask.maskText` finds them; nil when a span meets text a fold or a compare could join to it, or the label is too long to judge.
    static func spans(of label: String, pattern: NSRegularExpression?, email: NSRegularExpression?) -> (parts: [String], holes: [Hole])? {
        let text = label as NSString
        guard text.length <= HoleTemplate.maximumLength else { return nil }
        var found: [(range: NSRange, hole: Hole)] = []
        var replaced = label
        var offsets: [(at: Int, shift: Int)] = []
        if let pattern {
            let matches = pattern.matches(in: label, range: NSRange(location: 0, length: text.length))
            found += matches.map { ($0.range, .pattern) }
            replaced = pattern.stringByReplacingMatches(
                in: label, range: NSRange(location: 0, length: text.length), withTemplate: NSRegularExpression.escapedTemplate(for: LogRedactor.marker)
            )
            offsets = Self.offsets(of: matches.map(\.range))
        }
        if let email, replaced.contains("@") {
            let shown = replaced as NSString
            for match in email.matches(in: replaced, range: NSRange(location: 0, length: shown.length)) {
                guard let range = Self.original(match.range, offsets: offsets) else { return nil }
                found.append((range, .email))
            }
        }
        found.sort { $0.range.location < $1.range.location }
        guard !found.isEmpty, found.count < HoleTemplate.maximumHoles else { return nil }
        var parts: [String] = []
        var start = 0
        for span in found {
            guard span.range.location >= start else { return nil }
            parts.append(text.substring(with: NSRange(location: start, length: span.range.location - start)))
            start = span.range.location + span.range.length
        }
        parts.append(text.substring(from: start))
        let holes = found.map(\.hole)
        for (index, hole) in holes.enumerated() where hole == .email {
            guard parts[index + 1].unicodeScalars.first.map(\.isASCII) ?? true else { return nil }
        }
        return (parts, holes)
    }

    /// Where each replaced span starts in the replaced text, with how far everything after it moved.
    private static func offsets(of spans: [NSRange]) -> [(at: Int, shift: Int)] {
        let marker = (LogRedactor.marker as NSString).length
        var shift = 0
        return spans.map { span in
            let at = span.location + shift
            shift += marker - span.length
            return (at, shift)
        }
    }

    /// A range of the replaced text as a range of the original; nil when it meets a marker.
    private static func original(_ range: NSRange, offsets: [(at: Int, shift: Int)]) -> NSRange? {
        let marker = (LogRedactor.marker as NSString).length
        var shift = 0
        for offset in offsets {
            if range.location + range.length <= offset.at { break }
            guard range.location >= offset.at + marker else { return nil }
            shift = offset.shift
        }
        return NSRange(location: range.location - shift, length: range.length)
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static let joint = "\u{FFFC}"

    private static func foldedParts(_ parts: [String]) -> [[Unicode.Scalar]] {
        SelectorText.folded(parts.joined(separator: joint)).components(separatedBy: joint).map(decomposed)
    }

    private static func decomposed(_ text: String) -> [Unicode.Scalar] {
        Array(text.decomposedStringWithCanonicalMapping.unicodeScalars)
    }

    private static func holdsAt(_ text: String) -> Bool {
        text.unicodeScalars.contains("@")
    }

}

/// Text with holes: an email address of unknown length (ASCII letters, digits and `._%+-` around one `@`), anything at all, or what a check accepts.
struct HoleTemplate {
    static let maximumLength = 4096
    static let maximumHoles = 64
    /// Past this, a pattern's span stands for any text, as each check runs the pattern once per place it could end.
    static let maximumChecked = 160

    enum Kind: Equatable {
        case address
        case any
        case checked
        /// One or more of these.
        case characters(Set<Unicode.Scalar>)
    }

    let parts: [[Unicode.Scalar]]
    let holes: [Kind]

    /// Whether some fill of the holes makes the template exactly `text`; `check` judges a `.checked` hole's fill by its range in `text`.
    func matchesWhole(_ text: [Unicode.Scalar], check: (Range<Int>) -> Bool = { _ in true }) -> Bool {
        var positions: Set<Int> = Self.has(parts[0], in: text, at: 0) ? [parts[0].count] : []
        for (index, kind) in holes.enumerated() {
            var ends = Set<Int>()
            if kind == .any, let first = positions.min() {
                ends = Set(first...text.count)
            } else {
                for start in positions {
                    ends.formUnion(fills(kind, from: start, in: text, check: check))
                }
            }
            let next = parts[index + 1]
            positions = Set(ends.filter { Self.has(next, in: text, at: $0) }.map { $0 + next.count })
            if positions.isEmpty { return false }
        }
        return positions.contains(text.count)
    }

    private func fills(_ kind: Kind, from start: Int, in text: [Unicode.Scalar], check: (Range<Int>) -> Bool) -> [Int] {
        switch kind {
        case .any:
            return Array(start...text.count)
        case .checked:
            return ((start + 1)...max(start + 1, text.count)).filter { $0 <= text.count && check(start..<$0) }
        case .characters(let set):
            var end = start
            while end < text.count, set.contains(text[end]) { end += 1 }
            return end > start ? Array((start + 1)...end) : []
        case .address:
            var ends: [Int] = []
            var ats = 0
            var end = start
            while end < text.count, Self.inAddress(text[end]) {
                if text[end] == "@" { ats += 1 }
                if ats > 1 { break }
                end += 1
                if ats == 1 { ends.append(end) }
            }
            return ends
        }
    }

    private static func has(_ part: [Unicode.Scalar], in text: [Unicode.Scalar], at position: Int) -> Bool {
        position + part.count <= text.count && text[position..<(position + part.count)].elementsEqual(part)
    }

    private enum State: Hashable {
        case part(Int, offset: Int)
        /// Inside the hole after part `index`; `known` when it began there, so all of it is in the text.
        case hole(Int, ats: Int, filled: Bool, known: Bool)
        case end
    }

    /// Whether some fill makes the template hold `text` anywhere; every hole is an address or a set of characters.
    func holds(_ text: [Unicode.Scalar]) -> Bool {
        guard !text.isEmpty else { return false }
        var start: Set<State> = []
        for (index, part) in parts.enumerated() {
            for offset in part.indices { start.insert(.part(index, offset: offset)) }
            if index < parts.count - 1 { start.insert(.hole(index, ats: 0, filled: false, known: false)) }
        }
        var states = closure(start)
        for scalar in text {
            states = closure(Set(states.compactMap { step($0, scalar) }))
            if states.isEmpty { return false }
        }
        return true
    }

    private func step(_ state: State, _ scalar: Unicode.Scalar) -> State? {
        switch state {
        case .part(let index, let offset):
            return offset < parts[index].count && parts[index][offset] == scalar ? .part(index, offset: offset + 1) : nil
        case .hole(let index, let ats, _, let known):
            switch holes[index] {
            case .characters(let set):
                return set.contains(scalar) ? .hole(index, ats: 0, filled: true, known: known) : nil
            case .address:
                guard Self.inAddress(scalar) else { return nil }
                guard scalar == "@" else { return .hole(index, ats: ats, filled: true, known: known) }
                return ats == 0 ? .hole(index, ats: 1, filled: true, known: known) : nil
            case .any, .checked:
                return .hole(index, ats: ats, filled: true, known: known)
            }
        case .end:
            return nil
        }
    }

    private func closure(_ states: Set<State>) -> Set<State> {
        var done = states
        var pending = Array(states)
        while let state = pending.popLast() {
            let next: State?
            switch state {
            case .part(let index, let offset) where offset == parts[index].count:
                next = index == parts.count - 1 ? .end : .hole(index, ats: 0, filled: false, known: true)
            case .hole(let index, let ats, let filled, let known) where canLeave(holes[index], ats: ats, filled: filled, known: known):
                next = .part(index + 1, offset: 0)
            default:
                next = nil
            }
            if let next, done.insert(next).inserted { pending.append(next) }
        }
        return done
    }

    /// A hole seen from its start must be whole: an address with its `@`, a set with one character or more.
    private func canLeave(_ kind: Kind, ats: Int, filled: Bool, known: Bool) -> Bool {
        guard known else { return kind != .address || ats <= 1 }
        switch kind {
        case .address: return ats == 1
        case .characters, .checked: return filled
        case .any: return true
        }
    }

    private static func inAddress(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "A"..."Z", "a"..."z", "0"..."9", ".", "_", "%", "+", "-", "@": true
        default: false
        }
    }
}

/// A mask's value pattern, and the characters its matches hold when folding a selector's text can never change one: ASCII letters, digits and punctuation, single spaces between them, and bounded counts. Nil characters for any other pattern, whose spans then stand for any text.
public struct SpanPattern: @unchecked Sendable {
    public let regex: NSRegularExpression
    public let characters: Set<Unicode.Scalar>?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: SpanPattern] = [:]

    /// `SpanPattern(regex)`, read once per pattern and kept for the next read.
    public static func cached(_ regex: NSRegularExpression) -> SpanPattern {
        let key = "\(regex.options.rawValue) \(regex.pattern)"
        lock.lock()
        defer { lock.unlock() }
        if let known = known[key] { return known }
        if known.count >= 32 { known.removeAll() }
        let read = SpanPattern(regex)
        known[key] = read
        return read
    }

    public init(_ regex: NSRegularExpression) {
        self.regex = regex
        characters = regex.options.contains(.allowCommentsAndWhitespace) ? nil : Self.characters(of: Array(regex.pattern.unicodeScalars), caseless: regex.options.contains(.caseInsensitive))
    }

    private static let plainPunctuation = Set("-_%@:/#,'=".unicodeScalars)
    private static let escapable = Set(".+-()[]{}?|\\/_%#@:,'=".unicodeScalars)

    private enum Last {
        case start, open, bar, atom, space
    }

    /// Every character a match can hold, or nil when the pattern uses anything past the plain subset.
    private static func characters(of pattern: [Unicode.Scalar], caseless: Bool) -> Set<Unicode.Scalar>? {
        var found = Set<Unicode.Scalar>()
        func add(_ scalar: Unicode.Scalar) {
            found.insert(scalar)
            guard caseless, scalar.isASCII, scalar.properties.isAlphabetic else { return }
            found.formUnion(String(scalar).lowercased().unicodeScalars)
            found.formUnion(String(scalar).uppercased().unicodeScalars)
        }
        var last = Last.start
        var index = 0
        while index < pattern.count {
            let scalar = pattern[index]
            index += 1
            switch scalar {
            case "(":
                guard last != .space else { return nil }
                if index < pattern.count, pattern[index] == "?" {
                    guard index + 1 < pattern.count, pattern[index + 1] == ":" else { return nil }
                    index += 2
                }
                last = .open
            case ")", "|":
                guard last == .atom || (scalar == ")" && last == .open) else { return nil }
                last = scalar == ")" ? .atom : .bar
            case "?":
                guard last == .atom || last == .space else { return nil }
            case "{":
                guard last == .atom else { return nil }
                var close = index
                while close < pattern.count, pattern[close] != "}" { close += 1 }
                guard close < pattern.count, String(String.UnicodeScalarView(pattern[index..<close])).range(of: #"^[0-9]+(,[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
                index = close + 1
            case " ":
                guard last == .atom, index < pattern.count, isAtomStart(pattern[index]) || (pattern[index] == "?" && index + 1 < pattern.count && isAtomStart(pattern[index + 1])) else {
                    return nil
                }
                found.insert(" ")
                last = .space
            case "\\":
                guard index < pattern.count else { return nil }
                let escaped = pattern[index]
                index += 1
                if escaped == "b" { continue }
                guard escapable.contains(escaped) else { return nil }
                add(escaped)
                last = .atom
            case "[":
                guard let end = parseClass(pattern, from: index, add: add) else { return nil }
                index = end
                last = .atom
            default:
                guard scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || plainPunctuation.contains(scalar) else { return nil }
                add(scalar)
                last = .atom
            }
        }
        return last == .atom && !found.isEmpty ? found : nil
    }

    private static func isAtomStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "[" || scalar == "\\" || (scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || plainPunctuation.contains(scalar)))
    }

    /// A class of ASCII letters, digits, ranges between them and a few marks, never negated; the index after its `]`.
    private static func parseClass(_ pattern: [Unicode.Scalar], from start: Int, add: (Unicode.Scalar) -> Void) -> Int? {
        var index = start
        guard index < pattern.count, pattern[index] != "^" else { return nil }
        var members = 0
        while index < pattern.count, pattern[index] != "]" {
            var scalar = pattern[index]
            index += 1
            if scalar == "\\" {
                guard index < pattern.count, escapable.contains(pattern[index]) else { return nil }
                scalar = pattern[index]
                index += 1
            } else {
                guard scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || "._%+-@".unicodeScalars.contains(scalar) else { return nil }
            }
            if index + 1 < pattern.count, pattern[index] == "-", pattern[index + 1] != "]" {
                let upper = pattern[index + 1]
                index += 2
                let kinds = [scalar, upper].map { ("a"..."z").contains($0) ? 0 : ("A"..."Z").contains($0) ? 1 : ("0"..."9").contains($0) ? 2 : -1 }
                guard kinds[0] >= 0, kinds[0] == kinds[1], scalar.value <= upper.value else { return nil }
                for value in scalar.value...upper.value { Unicode.Scalar(value).map(add) }
            } else {
                add(scalar)
            }
            members += 1
        }
        guard index < pattern.count, members > 0 else { return nil }
        return index + 1
    }
}
