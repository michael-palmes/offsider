import Foundation

/// Points that resign the software keyboard without pressing a key or a control.
public enum KeyboardDismiss {
    /// How many points `login` tries before it gives up on the keyboard.
    public static let attempts = 3
    /// A tap this close to a form field can land in the field's own wrapper, which keeps focus.
    static let fieldMargin: Double = 16
    /// Two tries this close together would likely reach the same view.
    static let spacing: Double = 44

    /// The first point `points` offers when the form is unknown.
    public static func point(in tree: UITree) -> UIPoint? {
        points(in: tree, limit: 1).first
    }

    /// A hide keyboard control, then space above the topmost field taking turns with space up from the keys, clear of every field and of `tried`.
    public static func points(in tree: UITree, fields: [UIFrame] = [], tried: [UIPoint] = [], limit: Int = attempts) -> [UIPoint] {
        let nodes = tree.roots.flatMap { $0.flattened() }
        guard nodes.contains(where: { $0.role == .keyboard && ($0.frame?.height ?? 0) > 0 }) else { return [] }
        var offered: [UIPoint] = []
        if let hide = nodes.first(where: isHideControl), let frame = hide.frame, frame.width > 0, frame.height > 0 {
            offered.append(frame.center)
        }
        let keys = coverageFrames(in: tree)
        if let top = keys.map(\.y).min(), let viewport = tree.viewport {
            // The bar above the keys, which a wrapper listed after it can hide from the chain.
            let bar = nodes.filter { $0.id?.hasPrefix(KeyboardBar.idPrefix) == true }.compactMap(\.frame)
            let avoid = keys + bar + fields.map { $0.outset(by: fieldMargin) }
            let aboveForm = fields.map(\.y).min().map { scan(tree, from: $0 - fieldMargin - 8, viewport: viewport, avoiding: avoid) } ?? []
            // A foldable's keys can be narrower than the screen, and the room beside them and their bar is the keyboard's too.
            let area = standsBarsUpright(tree, viewport: viewport) ? (bar.map(\.y) + [top]).min() ?? top : top
            let nearKeys = scan(tree, from: area - 24, viewport: viewport, avoiding: avoid)
            for index in 0..<max(aboveForm.count, nearKeys.count) {
                if index < aboveForm.count { offered.append(aboveForm[index]) }
                if index < nearKeys.count { offered.append(nearKeys[index]) }
            }
        }
        var chosen: [UIPoint] = []
        for point in offered where chosen.count < limit {
            if (tried + chosen).allSatisfy({ distance($0, point) >= spacing }) { chosen.append(point) }
        }
        return chosen
    }

    /// One point per row outside `avoid`, from `start` up to the top of the screen: empty space first, then inert text.
    private static func scan(_ tree: UITree, from start: Double, viewport: UIFrame, avoiding avoid: [UIFrame]) -> [UIPoint] {
        let nodes = tree.roots.flatMap { $0.flattened() }
        let upright = standsBarsUpright(tree, viewport: viewport)
        // Beside a foldable's upright bars: their side belongs to the bars, and a tap there closes no keyboard.
        let open = BarGroup.betweenRails(of: nodes, viewport: viewport)
        let xs = [open.x + open.width * 0.5, open.x + 40, open.x + open.width - 40]
            .filter { $0 >= open.x && $0 < open.x + open.width }
        // Any branch of what is in front, as a wrapper can hide a control from the chain; a screen beneath a page takes no touch.
        let stack = ScreenStack.build(roots: tree.roots, viewport: viewport)
        let controls = nodes.enumerated()
            .filter { $0.element.isActionable && !stack.isBeneath(index: $0.offset) }
            .compactMap(\.element.frame) + (upright ? [statusCorner(of: viewport)] : [])
        var found: [UIPoint] = []
        for backgroundOnly in [true, false] {
            var y = start
            while y > viewport.y + 8 {
                let row = xs.lazy.map { UIPoint(x: $0, y: y) }.first { point in
                    guard !avoid.contains(where: { $0.contains(point) }), !controls.contains(where: { $0.contains(point) }) else { return false }
                    let chain = chain(in: tree.roots, at: point, viewport: viewport)
                    guard let hit = chain.last, hit.role != .keyboard, !SignInHit.isHiddenByChrome(chain) else { return false }
                    if chain.contains(where: \.isActionable) { return false }
                    // An unnamed layer over the screen hides from the chain what the app draws there, so on a foldable every branch is asked.
                    if backgroundOnly, upright, !KeyboardHide.listsNothing(at: point, in: tree) { return false }
                    return backgroundOnly ? isBackground(hit) : isSafe(hit)
                }
                if let row { found.append(row) }
                y -= 36
            }
        }
        return found
    }

    /// Where a foldable iPhone draws its time and battery, over the app and in no tree: a tap there opens Control Center.
    static func statusCorner(of viewport: UIFrame) -> UIFrame {
        UIFrame(x: viewport.x + viewport.width - 120, y: viewport.y, width: 120, height: 170)
    }

    private static func standsBarsUpright(_ tree: UITree, viewport: UIFrame) -> Bool {
        tree.platform == .ios && BarGroup.standsBarsUpright(viewport)
    }

    private static func distance(_ lhs: UIPoint, _ rhs: UIPoint) -> Double {
        ((lhs.x - rhs.x) * (lhs.x - rhs.x) + (lhs.y - rhs.y) * (lhs.y - rhs.y)).squareRoot()
    }

    /// The keys, not a keyboard window that spans the screen around them.
    public static func covers(_ point: UIPoint, in tree: UITree) -> Bool {
        coverageFrames(in: tree).contains { $0.contains(point) }
    }

    /// Keys spanning most of the screen's width and a fifth of its height, as docked keys do and a hardware keyboard's toolbar does not.
    public static func showsKeys(in tree: UITree) -> Bool {
        guard let viewport = tree.viewport, viewport.width > 0, viewport.height > 0 else { return true }
        return coverageFrames(in: tree).contains { $0.width >= 0.6 * viewport.width && $0.height >= 0.2 * viewport.height }
    }

    /// Docked keys are on screen, so Back hides them and never reaches the app.
    public static func docksKeys(in tree: UITree) -> Bool {
        !coverageFrames(in: tree).isEmpty && showsKeys(in: tree)
    }

    static func coverageFrames(in tree: UITree) -> [UIFrame] {
        let keyboards = tree.roots.flatMap { $0.flattened() }.filter { $0.role == .keyboard && ($0.frame?.height ?? 0) > 0 }
        guard let viewport = tree.viewport else { return keyboards.compactMap(\.frame) }
        return keyboards.compactMap { keyboard in
            guard let frame = keyboard.frame else { return nil }
            let keys = keyboard.flattened().compactMap(\.frame).filter { candidate in
                candidate.width > 0 && candidate.height > 0 && candidate != frame && !isBackdrop(candidate, in: viewport)
            }
            // An Android window that spans the screen with no keys listed says nothing about where they are.
            if keys.isEmpty, keyboard.isAndroidNode, isBackdrop(frame, in: viewport) { return nil }
            return UIFrame.union(of: keys) ?? frame
        }
    }

    /// A screen-sized keyboard window is not a tap target: the form behind it is.
    static func chain(in nodes: [UINode], at point: UIPoint, viewport: UIFrame) -> [UINode] {
        for node in nodes.reversed() {
            if isBackdropKeyboard(node, in: viewport) { continue }
            if let found = chain(from: node, at: point, viewport: viewport) {
                return found
            }
        }
        return []
    }

    private static func chain(from node: UINode, at point: UIPoint, viewport: UIFrame) -> [UINode]? {
        // The bar clips what scrolls inside it, which iOS 27 lists taller than the screen.
        if KeyboardBar.isBar(node), node.frame?.contains(point) != true { return nil }
        for child in node.children.reversed() {
            if isBackdropKeyboard(child, in: viewport) { continue }
            if let found = chain(from: child, at: point, viewport: viewport) {
                return [node] + found
            }
        }
        guard let frame = node.frame, frame.contains(point) else { return nil }
        return [node]
    }

    private static func isBackdropKeyboard(_ node: UINode, in viewport: UIFrame) -> Bool {
        guard node.role == .keyboard, let frame = node.frame else { return false }
        return isBackdrop(frame, in: viewport)
    }

    /// Covers at least 80 percent of the viewport, as the keyboard's own window does around a strip of keys.
    static func isBackdrop(_ frame: UIFrame, in viewport: UIFrame) -> Bool {
        guard let visible = frame.intersection(viewport), viewport.width > 0, viewport.height > 0 else { return false }
        return visible.width * visible.height >= 0.8 * viewport.width * viewport.height
    }

    /// A control whose one effect may be closing the keyboard: a hide keyboard control, or Done.
    public static func closesKeyboard(_ node: UINode) -> Bool {
        isHideControl(node) || (node.role == .button && [node.label, node.id].contains { $0?.trimmingCharacters(in: .whitespaces).lowercased() == "done" })
    }

    /// The middle of the keyboard's own way out: its hide key, or a Done button in the bar that rides on top of the keys. A Done elsewhere may belong to the form.
    public static func closingControl(in tree: UITree) -> UIPoint? {
        let nodes = tree.roots.flatMap { $0.flattened() }
        if let hide = nodes.first(where: isHideControl), let frame = hide.frame, frame.width > 0, frame.height > 0 { return frame.center }
        guard let keys = coverageFrames(in: tree).map(\.y).min() else { return nil }
        // An app's bar rides on the keyboard's whole area, which starts above the keys: at the suggestions, or at a margin iOS 27 leaves.
        let area = nodes.filter { KeyboardBar.isBar($0) || $0.id == KeyboardBar.containerID }.compactMap(\.frame).filter { $0.height > 0 && $0.y < keys }
        let top = area.map(\.y).min() ?? keys
        return nodes.first { node in
            guard closesKeyboard(node), let frame = node.frame, frame.width > 0, frame.height > 0 else { return false }
            return frame.y + frame.height <= top + 1 && frame.y >= top - accessoryHeight
        }?.frame?.center
    }

    /// How far above the keys an input accessory bar reaches.
    static let accessoryHeight: Double = 64

    static func isHideControl(_ node: UINode) -> Bool {
        guard node.role == .button || node.role == .other, node.frame != nil else { return false }
        let text = [node.label, node.id].compactMap { $0?.lowercased() }.joined(separator: " ")
        return text.contains("hide keyboard") || text.contains("dismiss keyboard")
    }

    /// Empty space: a window or an unlabelled container, never text a link might hide behind.
    private static func isBackground(_ node: UINode) -> Bool {
        switch node.role {
        case .application, .window:
            return true
        case .group, .other:
            return node.label?.isEmpty != false
        case .scrollView:
            return node.label?.isEmpty != false && (node.frame?.height ?? 0) >= 160
        default:
            return false
        }
    }

    private static func isSafe(_ node: UINode) -> Bool {
        switch node.role {
        case .text, .header, .group, .other, .application, .image, .window:
            return true
        case .scrollView:
            return (node.frame?.height ?? 0) >= 160
        default:
            return false
        }
    }
}

extension UIFrame {
    func outset(by margin: Double) -> UIFrame {
        UIFrame(x: x - margin, y: y - margin, width: width + 2 * margin, height: height + 2 * margin)
    }
}
