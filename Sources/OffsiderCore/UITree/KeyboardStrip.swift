import Foundation

/// The strip an Android keyboard draws above its first row of keys (suggestions, a clipboard or autofill chip): painted whole in screenshots, as a chip can show text no element lists.
public enum KeyboardStrip {
    /// Gboard's own buttons in its strip carry key ids too, and a chip sits between them.
    static let gboardHeaderID = ":id/key_pos_header_"
    /// How far past its outermost keys a floating keyboard's panel can reach.
    static let margin: Double = 8

    /// Every Android keyboard window with bounds, and the tree read for it: the root of its layer, else the only one.
    static func windows(in tree: UITree) -> [(bounds: UIFrame, root: UINode?)] {
        guard tree.platform == .android, let windows = tree.windows else { return [] }
        let roots = tree.roots.filter { $0.role == .keyboard }
        let keyboards = windows.filter { $0.kind == "inputMethod" && ($0.bounds.map(hasArea) ?? false) }
        return keyboards.compactMap { window in
            window.bounds.map { ($0, roots.first { $0.windowLayer == window.layer } ?? (keyboards.count == 1 ? roots.first : nil)) }
        }
    }

    /// The keys, buttons and hidden text a keyboard lists, without Android's own back button, which sits at the screen's edge however the keyboard floats.
    static func listed(in root: UINode) -> [UINode] {
        root.children.flatMap { $0.flattened() }.filter { node in
            isNamed(node) && node.frame.map(hasArea) == true && node.normalizedID?.hasPrefix(KeyboardText.navigationID) != true
        }
    }

    private static func hasArea(_ frame: UIFrame) -> Bool {
        frame.width > 0 && frame.height > 0
    }

    private static func isNamed(_ node: UINode) -> Bool {
        node.normalizedLabel != nil || KeyboardText.isHidden(node)
    }

    /// A key of the rows, never a button of the strip: in Gboard by its id, elsewhere by a name of one character, as no toolbar button has.
    static func isRowKey(_ node: UINode, rule: KeyboardText.Rule) -> Bool {
        guard !KeyboardText.isHidden(node) else { return false }
        if rule.byID { return KeyboardText.hasKeyID(node) && node.normalizedID?.contains(gboardHeaderID) != true }
        guard let scalars = node.normalizedLabel?.unicodeScalars, scalars.count == 1, let only = scalars.first else { return false }
        return !only.properties.isEmojiPresentation
    }

    /// The top of the first row of keys: outside Gboard a row at least half as full as the fullest, as a word suggestion can be one character too.
    static func rowsTop(in listed: [UINode], rule: KeyboardText.Rule) -> Double? {
        let keys = listed.filter { isRowKey($0, rule: rule) }.compactMap(\.frame)
        guard !rule.byID else { return keys.map(\.y).min() }
        let rows = keys.map { key in (top: key.y, count: Set(keys.filter { abs($0.center.y - key.center.y) < key.height / 2 }.map { $0.center.x.rounded() }).count) }
        let fullest = rows.map(\.count).max() ?? 0
        return rows.filter { $0.count * 2 >= fullest }.map(\.top).min()
    }

    private static func screen(of tree: UITree) -> UIFrame? {
        UIFrame.union(of: (tree.windows ?? []).compactMap(\.bounds).filter(hasArea))
    }

    /// The windows that name nothing, painted whole; one that spans the screen only while no keyboard lists a view, as the app shows through the rest.
    static func unread(in tree: UITree) -> [UIFrame] {
        let listsViews = tree.roots.contains { $0.role == .keyboard && !$0.children.isEmpty }
        let screen = screen(of: tree)
        return windows(in: tree).filter { window in
            guard window.root.map({ listed(in: $0).isEmpty }) ?? true else { return false }
            return !listsViews || screen.map { KeyboardDismiss.isBackdrop(window.bounds, in: $0) } != true
        }.map(\.bounds)
    }

    /// The outermost views smaller than the screen, without Android's own back button.
    private static func shown(in node: UINode, screen: UIFrame) -> [UIFrame] {
        guard node.normalizedID?.hasPrefix(KeyboardText.navigationID) != true else { return [] }
        if let frame = node.frame, hasArea(frame), !KeyboardDismiss.isBackdrop(frame, in: screen) { return [frame] }
        return node.children.flatMap { shown(in: $0, screen: screen) }
    }

    /// One frame for each keyboard with room above its keys, or as far as one with no keys lists anything; `unplaced` where nothing listed says where the strip is.
    public static func placement(in tree: UITree) -> KeyboardBar.Placement {
        var placement = KeyboardBar.Placement()
        guard let screen = screen(of: tree) else { return placement }
        let whole = unread(in: tree)
        for (bounds, root) in windows(in: tree) where !whole.contains(bounds) {
            guard let root, let box = UIFrame.union(of: listed(in: root).compactMap(\.frame)) else {
                placement.frames += (root?.children ?? []).flatMap { shown(in: $0, screen: screen) }
                placement.unplaced = true
                continue
            }
            let listed = listed(in: root)
            let rows = rowsTop(in: listed, rule: KeyboardText.Rule(root))
            let backdrop = KeyboardDismiss.isBackdrop(bounds, in: screen)
            let docked = box.width >= 0.8 * bounds.width
            let wide = docked || (rows != nil && !backdrop)
            let bottom = rows ?? box.y + box.height
            let top = backdrop ? rows.map { max(bounds.y, min(box.y, $0 - KeyboardBar.band)) } ?? box.y : bounds.y
            let left = wide ? bounds.x : max(bounds.x, box.x - margin)
            let right = wide ? bounds.x + bounds.width : min(bounds.x + bounds.width, box.x + box.width + margin)
            guard bottom - top >= 1, right > left else { continue }
            placement.frames.append(UIFrame(x: left, y: top, width: right - left, height: bottom - top))
            let placed = rows.map { top in !backdrop || listed.contains { ($0.frame?.center.y ?? top) < top } } ?? (docked && !backdrop)
            placement.unplaced = placement.unplaced || !placed
        }
        return placement
    }

    /// True when the strip lists something a touch reaches, or another process draws, that nothing in it names, as a chip with no text in the tree is. A chip the keyboard does not list at all reads as an empty strip does.
    public static func holdsUnnamed(in tree: UITree) -> Bool {
        let strips = placement(in: tree).frames.compactMap { $0 }
        guard !strips.isEmpty else { return false }
        return windows(in: tree).compactMap(\.root).flatMap { $0.flattened() }.contains { node in
            guard node.isActionable || drawsForAnother(node), let frame = node.frame, hasArea(frame) else { return false }
            return strips.contains { $0.contains(frame.center) } && !node.contains(where: isNamed)
        }
    }

    /// An inline autofill suggestion is drawn by the system in a surface inside the keyboard.
    private static func drawsForAnother(_ node: UINode) -> Bool {
        guard case .android(let attributes) = node.native else { return false }
        return attributes.className?.hasSuffix("SurfaceView") == true
    }
}
