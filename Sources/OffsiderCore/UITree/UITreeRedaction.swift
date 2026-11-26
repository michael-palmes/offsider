import Foundation

/// How many values one tree's output hid: masked or patterned text, revealed password fields, keyboard text and copy previews.
public struct UITreeRedactionCounts: Equatable, Sendable {
    public var redacted: Int
    public var revealed: Int
    public var keyboard: Int
    public var copyPreview: Int

    public init(redacted: Int = 0, revealed: Int = 0, keyboard: Int = 0, copyPreview: Int = 0) {
        self.redacted = redacted
        self.revealed = revealed
        self.keyboard = keyboard
        self.copyPreview = copyPreview
    }

    public var isEmpty: Bool { redacted == 0 && revealed == 0 && keyboard == 0 && copyPreview == 0 }

    /// `# redacted: 2 values, 1 revealed password field, 1 keyboard element, 1 copy preview`.
    public var footer: String {
        var parts: [String] = []
        if redacted > 0 { parts.append("\(redacted) value\(redacted == 1 ? "" : "s")") }
        if revealed > 0 { parts.append("\(revealed) revealed password field\(revealed == 1 ? "" : "s")") }
        if keyboard > 0 { parts.append("\(keyboard) keyboard element\(keyboard == 1 ? "" : "s")") }
        if copyPreview > 0 { parts.append("\(copyPreview) copy preview\(copyPreview == 1 ? "" : "s")") }
        return "# redacted: " + parts.joined(separator: ", ")
    }
}

/// What hides element values: masked ids and labels (from `offsider.mask.json` and the evidence run), value patterns,
/// email addresses and password fields a show-password toggle revealed.
public struct TreeValueMask: @unchecked Sendable {
    public var ids: Set<String>
    public var labels: Set<String>
    public var foldedLabels: Set<String>
    public var labelContains: [String]
    public var patterns: [NSRegularExpression]
    public var emails: Bool
    public var revealed: RevealedSecrets?
    /// What the device's reads showed that only their nesting hides, for messages that name one element.
    public var nested = NestedMasks()

    public static let none = TreeValueMask()

    public init(
        ids: [String] = [], labels: [String] = [], labelContains: [String] = [], patterns: [NSRegularExpression] = [], emails: Bool = false,
        revealed: RevealedSecrets? = nil
    ) {
        self.ids = Set(ids)
        let trimmed = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.labels = Set(trimmed)
        self.foldedLabels = Set(trimmed.map(SelectorText.folded))
        self.labelContains = labelContains.map(SelectorText.folded).filter { !$0.isEmpty }
        self.patterns = Self.joined(patterns)
        self.emails = emails
        self.revealed = revealed.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A screenshot plan's id, label, text and email masks; password fields and regions have no value to hide here.
    public init(plan: MaskPlan, revealed: RevealedSecrets? = nil) throws {
        self.init(
            ids: plan.ids, labels: plan.labels, labelContains: plan.labelsContaining, patterns: try plan.texts.map(MaskPlan.compile),
            emails: plan.emails, revealed: revealed
        )
    }

    static let email = try! NSRegularExpression(pattern: PersonalData.emailPattern)

    /// The patterns as one alternation, so each string is scanned once; kept apart when one refers back to its own groups.
    static func joined(_ patterns: [NSRegularExpression]) -> [NSRegularExpression] {
        guard patterns.count > 1, !patterns.contains(where: { $0.pattern.range(of: #"\\[1-9k]"#, options: .regularExpression) != nil }),
              let joined = try? NSRegularExpression(pattern: patterns.map { "(?:\($0.pattern))" }.joined(separator: "|"), options: [.caseInsensitive]) else {
            return patterns
        }
        return [joined]
    }

    var hidesElements: Bool { !ids.isEmpty || !labels.isEmpty || !labelContains.isEmpty }

    /// Whether this hides any text at all, so a selector must look at what it hides.
    public var hidesText: Bool { hidesElements || !patterns.isEmpty || emails || revealed != nil }

    /// Whether output shows less than this whole label: a mask names the element and keeps only part of it, a parent copies a masked child's text, or a pattern or email mask hits it.
    public func hidesLabel(_ label: String, id: String?) -> Bool {
        if let masked = masked(label, id: id) { return masked != label }
        if rewritten(label) != nil { return true }
        var count = 0
        _ = maskText(label, count: &count)
        return count > 0
    }

    public func hidesValue(of node: UINode) -> Bool {
        guard hidesElements else { return false }
        return hides(id: node.normalizedID, label: node.normalizedLabel)
    }

    /// Whether a message may not show this element's value: a password field, one a toggle revealed, or one a mask names.
    public func withholdsValue(of node: UINode) -> Bool {
        node.isSecure || revealed?.matches(node) == true || hidesValue(of: node) || node.normalizedValue.map(hitsText) == true
    }

    /// Whether a value pattern or the email mask matches anywhere in `text`, which then hides it whole.
    public func hitsText(_ text: String) -> Bool {
        var count = 0
        _ = maskText(text, count: &count)
        return count > 0
    }

    /// `text` whole as the marker when a value pattern or the email mask matches any of it, counted once; else `text`.
    public func maskedWhole(_ text: String, count: inout Int) -> String {
        guard !patterns.isEmpty || emails else { return text }
        let range = NSRange(text.startIndex..., in: text)
        if patterns.contains(where: { $0.firstMatch(in: text, range: range) != nil }) {
            count += 1
            return LogRedactor.marker
        }
        if emails, text.contains("@"), Self.email.firstMatch(in: text, range: range) != nil {
            count += 1
            return LogRedactor.emailMarker
        }
        return text
    }

    /// Whether an id rule, or one learned from a read, names this element.
    func hidesByID(_ node: UINode) -> Bool {
        guard let id = node.normalizedID else { return false }
        return ids.contains(id) || nested.ids.contains(id)
    }

    /// Whether a rule names `node`, judged on its label with the text an id rule hides below it, and every pattern or email match, blanked: a label rule then matches only text that shows.
    func hidesJudgingShownText(_ node: UINode) -> Bool {
        guard hidesValue(of: node) else { return false }
        if hidesByID(node) { return true }
        guard var label = node.label else { return false }
        func texts(_ node: UINode) -> [String] {
            [node.label, node.role.valueIsScreenText ? node.value : nil, node.native.text].compactMap { $0 }.filter { !$0.isEmpty } + node.children.flatMap(texts)
        }
        func hiddenBelow(_ node: UINode) -> [String] {
            node.children.flatMap { child in hidesByID(child) ? texts(child) : hiddenBelow(child) }
        }
        let blank = "\u{FFFC}"
        for text in hiddenBelow(node).sorted(by: { $0.count > $1.count }) where label.contains(text) {
            label = label.replacingOccurrences(of: text, with: blank)
        }
        for regex in patterns + (emails ? [Self.email] : []) {
            label = regex.stringByReplacingMatches(in: label, range: NSRange(label.startIndex..., in: label), withTemplate: blank)
        }
        return hides(id: node.normalizedID, label: Self.trimmed(label))
    }

    /// Whether a masked id or label names the element with this trimmed `id` and `label`, so output hides its text.
    public func hides(id: String?, label: String?) -> Bool {
        guard hidesElements else { return false }
        if let id, ids.contains(id) || nested.ids.contains(id) { return true }
        guard let label else { return false }
        if labels.contains(label) || nested.labels.contains(label) { return true }
        guard !foldedLabels.isEmpty || !labelContains.isEmpty else { return false }
        let folded = Self.folded(label)
        return foldedLabels.contains(folded) || labelContains.contains { folded.contains($0) }
    }

    /// Whether an exact `labels` entry is the only thing naming the element, which keeps its label whole and hides its value.
    func keepsLabel(_ label: String, id: String?) -> Bool {
        guard let label = Self.trimmed(label) else { return false }
        let folded = Self.folded(label)
        guard labels.contains(label) || foldedLabels.contains(folded) else { return false }
        if let id, ids.contains(id) || nested.ids.contains(id) { return false }
        return !nested.labels.contains(label) && !labelContains.contains { folded.contains($0) }
    }

    /// A masked element's label: whole when only an exact `labels` entry names it, else the marker, so no rule shows any part of hidden text.
    public func maskedLabel(_ label: String, id: String?) -> String {
        guard Self.trimmed(label) != nil else { return label }
        return keepsLabel(label, id: id) ? label : LogRedactor.marker
    }

    /// A label of the element with `id` as tree output shows it: masked when a mask names the element, else with secrets redacted.
    public func shownLabel(_ label: String, id: String?) -> String {
        if let masked = masked(label, id: id) { return masked }
        var count = 0
        return UITree.redactText(rewritten(label) ?? label, mask: self, count: &count, whole: true)
    }

    /// A page or window name, which keeps `LogRedactor`'s email, key-value and JWT passes and adds the mask's patterns.
    public func contextLabel(_ label: String, id: String?) -> String {
        if let masked = masked(label, id: id) { return masked }
        let text = rewritten(label) ?? label
        var count = 0
        let whole = maskedWhole(text, count: &count)
        return count > 0 ? whole : LogRedactor.redact(text).text
    }

    /// `text` with secrets and the mask's patterns replaced, for a message that holds screen text but names no element.
    public func redactedText(_ text: String) -> String {
        var count = 0
        return UITree.redactText(text, mask: self, count: &count)
    }

    /// Whether a label copies a masked element's text, which hides it whole.
    func rewrites(_ label: String) -> Bool {
        rewritten(label) != nil
    }

    private func rewritten(_ label: String) -> String? {
        guard !nested.rewrites.isEmpty, let trimmed = Self.trimmed(label) else { return nil }
        return nested.rewrites[trimmed]
    }

    /// `label` as `maskedLabel` shows it when a mask names the element with `id`, else nil.
    public func masked(_ label: String, id: String?) -> String? {
        hides(id: Self.trimmed(id), label: Self.trimmed(label)) ? maskedLabel(label, id: Self.trimmed(id)) : nil
    }

    /// `node`'s label as tree output shows it.
    public func shownLabel(of node: UINode) -> String? {
        node.label.map { shownLabel($0, id: node.normalizedID) }
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// `SelectorText.folded`, skipped for plain ASCII with single spaces, which it would leave as it is.
    static func folded(_ text: String) -> String {
        var previousSpace = true
        for byte in text.utf8 {
            let space = byte == 0x20
            guard (0x21...0x7E).contains(byte) || (space && !previousSpace), byte != 0x60 else {
                return SelectorText.folded(text)
            }
            previousSpace = space
        }
        return previousSpace ? SelectorText.folded(text) : text
    }

    /// The text with pattern and email matches replaced, adding each replacement to `count`.
    func maskText(_ text: String, count: inout Int) -> String {
        var result = text
        for pattern in patterns {
            result = Self.replace(pattern, in: result, with: LogRedactor.marker, count: &count)
        }
        if emails, result.contains("@") {
            result = Self.replace(Self.email, in: result, with: LogRedactor.emailMarker, count: &count)
        }
        return result
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with marker: String, count: inout Int) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.numberOfMatches(in: text, range: range)
        guard matches > 0 else { return text }
        count += matches
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: marker))
    }
}

/// Which elements' labels and values the masks hide, in `UINode.flattened()` order across the roots, so a selector never matches hidden text.
public struct MaskedFields: Sendable {
    public let labels: [Bool]
    public let values: [Bool]
    /// How each value is hidden, in the same order.
    public let valueShapes: [HiddenText]
    /// The value pattern a label's pattern spans matched, so a selector can check a span against it.
    public let pattern: SpanPattern?
    /// Each label a mask hides only in spans, as read; nil for one shown or hidden whole.
    private let spanned: [String?]
    private let emails: Bool

    /// Nil when `mask` hides nothing; else each element's label and value as the tree cache would keep them, against the raw read.
    public static func of(_ roots: [UINode], mask: TreeValueMask) -> MaskedFields? {
        guard mask.hidesText else { return nil }
        let raw = roots.flatMap { $0.flattened() }
        let kept = UITree.redactedRoots(roots, mask: mask, scope: .cache).flatMap { $0.flattened() }
        guard raw.count == kept.count else { return nil }
        var labels: [Bool] = [], values: [HiddenText] = [], spanned: [String?] = []
        labels.reserveCapacity(raw.count)
        values.reserveCapacity(raw.count)
        spanned.reserveCapacity(raw.count)
        let spans = mask.patterns.count <= 1
        for (node, shown) in zip(raw, kept) {
            let hidden = node.label != shown.label || node.label.map { mask.hidesLabel($0, id: node.normalizedID) } == true
            labels.append(hidden)
            let byRule = node.label != shown.label || node.label.map { mask.masked($0, id: node.normalizedID) != nil || mask.rewrites($0) } == true
            spanned.append(hidden && spans && !byRule ? node.label : nil)
            values.append(node.value == shown.value ? .shown : shown.value == LogRedactor.emailMarker ? .holdingEmail : .whole)
        }
        return MaskedFields(
            labels: labels, values: values.map(\.isHidden), valueShapes: values, pattern: mask.patterns.count == 1 ? SpanPattern.cached(mask.patterns[0]) : nil,
            spanned: spanned, emails: mask.emails
        )
    }

    /// How the label at `index` is hidden; addresses and value pattern matches cut out of a label no rule names are the only hiding whose shape is known, read only when asked.
    public func labelShape(at index: Int) -> HiddenText {
        guard index < labels.count, labels[index] else { return .shown }
        guard let label = spanned[index],
              let spans = HiddenText.spans(of: label, pattern: pattern?.regex, email: emails ? TreeValueMask.email : nil) else { return .whole }
        return .spans(parts: spans.parts, holes: spans.holes)
    }

    /// The elements of `roots` whose label or value is hidden, in `flattened()` order.
    public func hiddenNodes(in roots: [UINode]) -> [UINode] {
        let elements = roots.flatMap { $0.flattened() }
        guard elements.count == labels.count else { return [] }
        return elements.indices.filter { labels[$0] || values[$0] }.map { elements[$0] }
    }
}

/// Elements a read showed that no mask names alone: those under a masked element, and labels that copy a masked element's text.
public struct NestedMasks: Equatable, Sendable {
    public var ids: Set<String> = []
    public var labels: Set<String> = []
    /// A label as read, trimmed, and as output shows it.
    public var rewrites: [String: String] = [:]

    public init() {}

    var count: Int { ids.count + labels.count + rewrites.count }
}

/// The masks the elements a command's messages name honour, read the first time one is named.
public final class OutputMasks: @unchecked Sendable {
    /// None unless the command binds its own; a test binds its own too.
    @TaskLocal public static var current = OutputMasks { .none }

    /// Past this many remembered elements, a long wait over rotating text starts again from its latest read.
    static let maximumNested = 4096

    private let read: @Sendable () -> TreeValueMask
    private let lock = NSLock()
    private var cached: TreeValueMask?
    private var nested = NestedMasks()
    private var revealed: RevealedSecrets?

    public init(_ read: @escaping @Sendable () -> TreeValueMask) {
        self.read = read
    }

    /// The masks with what this command's reads have shown, for naming one element.
    public var mask: TreeValueMask {
        var mask = base
        lock.lock()
        mask.nested = nested
        lock.unlock()
        return mask
    }

    /// The masks alone, for redacting a whole tree, whose nesting then speaks for itself.
    public var base: TreeValueMask {
        lock.lock()
        defer { lock.unlock() }
        var mask = cached ?? read()
        cached = mask
        if let revealed { mask.revealed = revealed }
        return mask
    }

    /// The device's revealed password fields, so a message hides a label that copies one's text.
    public func learn(revealed: RevealedSecrets?) {
        lock.lock()
        defer { lock.unlock() }
        self.revealed = revealed.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Remembers what `tree`'s nesting hides, and its password fields, so a later message about one of its elements hides it too.
    public func note(_ tree: UITree) {
        learnSecure(in: tree)
        let base = base
        guard base.hidesElements || base.revealed != nil else { return }
        var seen = NestedMasks()
        let shown = tree.redacted(base, scope: .cache)
        for (raw, shown) in zip(tree.roots, shown.roots) {
            Self.collect(raw, shown: shown, inherited: false, mask: base, into: &seen)
        }
        lock.lock()
        defer { lock.unlock() }
        if nested.count + seen.count > Self.maximumNested { nested = NestedMasks() }
        nested.ids.formUnion(seen.ids)
        nested.labels.formUnion(seen.labels)
        nested.rewrites.merge(seen.rewrites) { _, new in new }
    }

    /// A field seen as a password field and revealed later in the same command stays hidden.
    private func learnSecure(in tree: UITree) {
        let nodes = tree.roots.flatMap { $0.flattened() }
        guard nodes.contains(where: \.isSecure) else { return }
        let known = base.revealed
        lock.lock()
        defer { lock.unlock() }
        revealed = (revealed ?? known ?? RevealedSecrets()).adding(nodes)
    }

    private static func collect(_ raw: UINode, shown: UINode, inherited: Bool, mask: TreeValueMask, into seen: inout NestedMasks) {
        let own = mask.hidesValue(of: raw)
        if inherited, !own {
            if let id = raw.normalizedID { seen.ids.insert(id) }
            if let label = raw.normalizedLabel { seen.labels.insert(label) }
        } else if !own, let label = raw.normalizedLabel, let text = shown.label, text != raw.label {
            seen.rewrites[label] = text
        }
        let passes = (inherited || own) && raw.passesMaskDown
        for (child, shownChild) in zip(raw.children, shown.children) {
            collect(child, shown: shownChild, inherited: passes, mask: mask, into: &seen)
        }
    }
}

/// Where a tree is going: shown to the reader (every value pattern too), or into the tree cache (values and masked labels only).
public enum TreeRedactionScope: Sendable {
    case output
    case cache
}

extension UITree {
    /// A copy with masked elements' text and revealed values hidden and, for output, secrets in labels and values redacted; ids are never touched.
    /// Output trees carry the counts, which the renderer prints.
    public func redacted(_ mask: TreeValueMask = .none, scope: TreeRedactionScope = .output) -> UITree {
        var counts = UITreeRedactionCounts()
        var copy = self
        var hiddenBelow: [(text: String, shown: String)] = []
        for index in copy.roots.indices {
            hiddenBelow.removeAll(keepingCapacity: true)
            Self.redact(&copy.roots[index], mask: mask, scope: scope, inherited: false, hiddenBelow: &hiddenBelow, counts: &counts)
        }
        copy.toasts = toasts?.map { $0.redacted(mask, count: &counts.redacted) }
        if scope == .output {
            counts.keyboard = KeyboardText.hiddenCount(in: copy.roots)
            counts.copyPreview = CopyPreview.shownCount(in: copy.roots)
            copy.redaction = counts
        }
        return copy
    }

    /// `roots` redacted as `redacted(_:scope:)` redacts a tree, without the counts.
    public static func redactedRoots(_ roots: [UINode], mask: TreeValueMask, scope: TreeRedactionScope) -> [UINode] {
        var copy = roots
        var counts = UITreeRedactionCounts()
        var hiddenBelow: [(text: String, shown: String)] = []
        for index in copy.indices {
            hiddenBelow.removeAll(keepingCapacity: true)
            redact(&copy[index], mask: mask, scope: scope, inherited: false, hiddenBelow: &hiddenBelow, counts: &counts)
        }
        return copy
    }

    /// Children first, so `hiddenBelow` holds each hidden descendant's text and how it reads for this node's label, which may copy it.
    private static func redact(
        _ node: inout UINode, mask: TreeValueMask, scope: TreeRedactionScope, inherited: Bool, hiddenBelow: inout [(text: String, shown: String)],
        counts: inout UITreeRedactionCounts
    ) {
        let isMasked = inherited || mask.hidesJudgingShownText(node)
        let revealed = mask.revealed?.matches(node) == true
        let below = hiddenBelow.count
        let passes = isMasked && node.passesMaskDown
        for index in node.children.indices {
            redact(&node.children[index], mask: mask, scope: scope, inherited: passes, hiddenBelow: &hiddenBelow, counts: &counts)
        }
        if !isMasked, hiddenBelow.count > below {
            rewrite(&node, hiding: hiddenBelow[below...], counts: &counts)
        }
        let original = (label: node.label, value: node.value, text: node.native.text)
        let holdsText = node.value?.isEmpty == false || node.native.text?.isEmpty == false
        if revealed, holdsText { counts.revealed += 1 }
        if isMasked {
            let label = node.label.map { inherited ? (Self.trimmedText($0) == nil ? $0 : LogRedactor.marker) : mask.maskedLabel($0, id: node.normalizedID) }
            if (holdsText && !revealed) || label != node.label { counts.redacted += 1 }
            node.native.hideText(label: node.label, shown: label)
            node.label = label
            node.value = hidden(node.value)
        } else {
            switch scope {
            case .cache:
                node.value = node.value.map { mask.maskedWhole($0, count: &counts.redacted) }
            case .output:
                node.label = node.label.map { redactText($0, mask: mask, count: &counts.redacted, whole: true) }
                if !revealed { node.value = node.value.map { redactText($0, mask: mask, count: &counts.redacted, whole: true) } }
                node.native.redactText { text in
                    revealed && (text == original.value || text == original.text) ? LogRedactor.marker : redactText(text, mask: mask, count: &counts.redacted, whole: true)
                }
            }
        }
        if revealed {
            node.value = SecureText.masked(original.value)
            node.native.text = SecureText.masked(original.text)
        }
        guard isMasked || revealed else { return }
        if isMasked, let label = original.label, let shown = node.label, label != shown { hiddenBelow.append((label, shown)) }
        for text in [node.role.valueIsScreenText ? original.value : nil, original.text].compactMap({ $0 }) where text.contains(where: { !$0.isWhitespace }) {
            hiddenBelow.append((text, LogRedactor.marker))
        }
    }

    /// An ancestor's copies of hidden descendants' text, longest first, so a text inside another never splits it.
    private static func rewrite(_ node: inout UINode, hiding hidden: ArraySlice<(text: String, shown: String)>, counts: inout UITreeRedactionCounts) {
        var changed = false
        let hide = { (text: String) -> String in
            guard hidden.contains(where: { text.contains($0.text) }) else { return text }
            changed = true
            return LogRedactor.marker
        }
        node.label = node.label.map(hide)
        node.value = node.value.map(hide)
        node.native.redactText(hide)
        if changed { counts.redacted += 1 }
    }

    private static func hidden(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return text }
        return LogRedactor.marker
    }

    /// Strings under six bytes cannot hold a code, address, card or phrase, so they skip the patterns; `whole` hides an element's field whole when a mask's pattern or email matches it.
    static func redactText(_ text: String, mask: TreeValueMask, count: inout Int, whole: Bool = false) -> String {
        if whole {
            var hits = 0
            let masked = mask.maskedWhole(text, count: &hits)
            if hits > 0 {
                count += hits
                return masked
            }
        }
        var result = text
        if text.utf8.count >= LogRedactor.minimumValueLength {
            let redacted = LogRedactor.redactValue(text)
            count += redacted.count
            result = redacted.text
        }
        return whole ? result : mask.maskText(result, count: &count)
    }

    private static func trimmedText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension UINative {
    /// Android's text, which repeats a field's value.
    var text: String? {
        get {
            if case .android(let attributes) = self { return attributes.text }
            return nil
        }
        set {
            if case .android(var attributes) = self {
                attributes.text = newValue
                self = .android(attributes)
            }
        }
    }

    /// A masked element's screen text: a copy of its label as `shown`, everything else hidden.
    mutating func hideText(label: String?, shown: String?) {
        let hide = { (text: String) in text == label ? (shown ?? LogRedactor.marker) : (text.isEmpty ? text : LogRedactor.marker) }
        redactText(hide)
    }

    /// Every attribute that carries screen text, transformed in place.
    mutating func redactText(_ transform: (String) -> String) {
        switch self {
        case .ios(var attributes):
            attributes.title = attributes.title.map(transform)
            attributes.help = attributes.help.map(transform)
            attributes.hint = attributes.hint.map(transform)
            attributes.roleDescription = attributes.roleDescription.map(transform)
            attributes.customActions = attributes.customActions.map(transform)
            self = .ios(attributes)
        case .android(var attributes):
            attributes.text = attributes.text.map(transform)
            attributes.contentDescription = attributes.contentDescription.map(transform)
            attributes.hint = attributes.hint.map(transform)
            attributes.stateDescription = attributes.stateDescription.map(transform)
            attributes.roleDescription = attributes.roleDescription.map(transform)
            self = .android(attributes)
        }
    }
}

extension UIRole {
    /// A toggle's or range's value is a state such as `1` or `25%`, which no label copies.
    var valueIsScreenText: Bool {
        ![.switch, .checkbox, .radioButton, .slider, .progress].contains(self)
    }
}

extension UINode {
    /// A mask on the app or a window names the screen itself, whose name may hold anything, so it stops there.
    var passesMaskDown: Bool { role != .application && role != .window }
}
