import Foundation

/// What `keyboard hide` may send for one screen: the keyboard's own way out, never Return, which can submit a form.
public enum KeyboardHide {
    public enum Step: Equatable, Sendable {
        /// No keyboard is on screen, or on Android no docked keys, where Back would go to the app.
        case absent
        /// Android: Back, which hides docked keys and never reaches the app.
        case back
        /// iOS: the hide key, or Done in the bar on top of the keys.
        case control(UIPoint)
        /// A keyboard with no way out of its own, as an iPhone's has without an app's Done bar.
        case noWayOut
    }

    /// One way `keyboard hide` tried, in the order it tries them.
    public enum Attempt: Equatable, Sendable {
        /// Android: Back over docked keys.
        case back
        /// iOS: an iPad's hide key.
        case hideKey
        /// iOS: Done in the bar an app puts on top of the keys.
        case doneBar
        /// A tap on empty space, with `--tap-outside`.
        case tap
        /// A slow drag up on a scroll view, with `--tap-outside`.
        case drag(Surface)

        /// Its name in `--json`'s `tried` and `worked`.
        public var name: String {
            switch self {
            case .back: "back"
            case .hideKey: "hide-key"
            case .doneBar: "done-bar"
            case .tap: "tap"
            case .drag: "drag"
            }
        }

        /// What a result says it did: `pressed its Done bar`.
        public var done: String {
            switch self {
            case .back: "pressed Back"
            case .hideKey: "pressed its hide key"
            case .doneBar: "pressed its Done bar"
            case .tap: "tapped empty space"
            case .drag(let surface): "dragged up on the \(surface.rawValue)"
            }
        }

        /// What a drag may have moved, the one try that can change the screen.
        public var scrolled: String? {
            guard case .drag(let surface) = self else { return nil }
            return "The \(surface.rawValue) may have scrolled"
        }

        /// How a list of tries names it: `its Done bar`.
        var listed: String {
            switch self {
            case .back: "Back"
            case .hideKey: "its hide key"
            case .doneBar: "its Done bar"
            case .tap: "1 tap on empty space"
            case .drag(let surface): "a drag up on the \(surface.rawValue)"
            }
        }
    }

    /// What a drag went over: a scroll view that holds a text field, else a list.
    public enum Surface: String, Equatable, Sendable {
        case form
        case list
    }

    /// A slow drag up, in points, from a spot clear of the keys, every field and every control.
    public struct Drag: Equatable, Sendable {
        public var start: UIPoint
        public var end: UIPoint
        public var surface: Surface

        public init(start: UIPoint, end: UIPoint, surface: Surface) {
            self.start = start
            self.end = end
            self.surface = surface
        }
    }

    public static func isUp(_ tree: UITree) -> Bool {
        tree.platform == .android ? KeyboardDismiss.docksKeys(in: tree) : UITreeContext.showsKeyboard(tree)
    }

    public static func step(in tree: UITree) -> Step {
        guard isUp(tree) else { return .absent }
        if tree.platform == .android { return .back }
        return KeyboardDismiss.closingControl(in: tree).map(Step.control) ?? .noWayOut
    }

    /// The try `step` sends, or nil when it sends nothing.
    public static func attempt(for step: Step, in tree: UITree) -> Attempt? {
        switch step {
        case .absent, .noWayOut:
            return nil
        case .back:
            return .back
        case .control(let point):
            let hideKey = tree.roots.flatMap { $0.flattened() }.first(where: KeyboardDismiss.isHideControl)?.frame?.center
            return hideKey == point ? .hideKey : .doneBar
        }
    }

    /// An unlabelled layer the hit lands on with nothing of its own there, as the keyboard's window or a React Native layer lists over a whole screen; touches go through it to what lies beneath.
    static func isPassThrough(_ node: UINode) -> Bool {
        [.group, .other].contains(node.role) && node.normalizedLabel == nil && node.normalizedID == nil
    }

    /// Whether a touch the hit-test says reaches `hit` lands on nothing the app acts on: the window or an unlabelled layer, never a control, field, text or row, any of which can open something.
    public static func landsOnNothing(_ hit: UINode?, viewport: UIFrame? = nil) -> Bool {
        guard let hit else { return false }
        if [.application, .window].contains(hit.role) { return true }
        guard [.group, .other].contains(hit.role), hit.normalizedLabel == nil, !hit.isActionable else { return false }
        return hit.normalizedID == nil || isScreenRoot(hit, in: viewport)
    }

    /// Whether a tap at `point` lands on nothing the app acts on: what `hitTest` finds there says so, or, on a foldable's inner display, which a simulator's hit-test never reads, everything the tree lists there.
    public static func landsOnNothing(at point: UIPoint, in tree: UITree, hitTest: (UIPoint) async -> UINode?) async -> Bool {
        guard tree.isBeyondHitTest else { return landsOnNothing(await hitTest(point), at: point, in: tree) }
        // Another process's prompt shows in the tree only as an empty host, with its buttons anywhere.
        return SystemPrompt.unseenHost(in: tree) == nil && listsNothing(at: point, in: tree)
    }

    /// True when each element the tree lists at `point`, in any branch, is one a tap does nothing on: no control, field, text, row or list, and no bar.
    static func listsNothing(at point: UIPoint, in tree: UITree) -> Bool {
        guard let viewport = tree.viewport else { return false }
        let there = tree.roots.flatMap { $0.flattened() }.filter { $0.frame?.contains(point) == true }
        return !there.isEmpty && there.allSatisfy { node in
            BarGroup.strips(of: node, viewport: viewport).map { strips in !strips.contains { $0.contains(point) } }
                ?? (BarGroup.isEmpty(node, viewport: viewport) || landsOnNothing(node, viewport: viewport))
        }
    }

    /// `landsOnNothing` for a hit at `point` read against `tree`: a toolbar group answering between its bars draws nothing there, so what the tree holds beneath it is judged instead; a group the tree does not hold still refuses.
    public static func landsOnNothing(_ hit: UINode?, at point: UIPoint, in tree: UITree) -> Bool {
        guard let hit, let viewport = tree.viewport else { return landsOnNothing(hit, viewport: tree.viewport) }
        let nodes = tree.roots.flatMap { $0.flattened() }
        let placed = BarGroup.answering(among: nodes.filter { $0.isLoosely(hit) }, at: point, viewport: viewport)
            ?? hit.normalizedID.flatMap { id in
                nodes.first { node in
                    guard node.normalizedID == id, let mine = node.frame, let theirs = hit.frame else { return false }
                    return mine.isWithinTolerance(of: theirs)
                }
            }
        guard let group = placed, let strips = BarGroup.strips(of: group, viewport: viewport) else { return landsOnNothing(hit, viewport: viewport) }
        guard !strips.contains(where: { $0.contains(point) }) else { return false }
        let chain = KeyboardDismiss.chain(in: tree.roots.compactMap { without(group, in: $0) }, at: point, viewport: viewport)
        return !chain.isEmpty && chain.allSatisfy { landsOnNothing($0, viewport: viewport) }
    }

    private static func without(_ removed: UINode, in node: UINode) -> UINode? {
        guard !node.isSameElement(as: removed) else { return nil }
        var kept = node
        kept.children = node.children.compactMap { without(removed, in: $0) }
        return kept
    }

    /// A screen's own root container, which apps give an id but no label: it spans the screen's width, or all of it but the side a foldable stands its bars on, and a good part of its height, where a row or card with an id does not.
    static func isScreenRoot(_ node: UINode, in viewport: UIFrame?) -> Bool {
        guard let viewport, let frame = node.frame, viewport.width > 0, viewport.height > 0, frame.height >= viewport.height * 0.25 else { return false }
        return frame.width >= viewport.width * 0.9 || BarGroup.leavesOneRail(frame, in: viewport)
    }

    /// The next spot `--tap-outside` tries: empty space clear of every text field, of the keys and of `tried`.
    public static func outsidePoint(in tree: UITree, tried: [UIPoint]) -> UIPoint? {
        let fields = tree.roots.flatMap { $0.flattened() }.filter(\.role.isTextInput).compactMap(\.frame)
        return KeyboardDismiss.points(in: tree, fields: fields, tried: tried, limit: 1).first
    }

    /// How far the drag moves, and the shortest worth sending when the room above the keys is tight.
    static let dragLength: Double = 120
    static let shortestDrag: Double = 60

    /// `--tap-outside`'s last try on iOS: a slow drag up on the scroll view that holds the field in focus, else on the largest one above the keys, which closes a keyboard set to go on a drag. A drag up never pulls a sheet closed or starts a pull to refresh.
    public static func drag(in tree: UITree) -> Drag? {
        guard tree.platform == .ios, let viewport = tree.viewport else { return nil }
        let keys = KeyboardDismiss.coverageFrames(in: tree)
        guard let keysTop = keys.map(\.y).min() else { return nil }
        let entries = FlatTree(roots: tree.roots).entries
        let nodes = entries.map(\.node)
        let chrome = nodes.filter { KeyboardBar.isBar($0) || $0.id == KeyboardBar.containerID }.compactMap(\.frame).filter { $0.height > 0 }
        let floor = (chrome.map(\.y).filter { $0 < keysTop } + [keysTop]).min() ?? keysTop
        let stack = ScreenStack.build(roots: tree.roots, viewport: viewport)
        func ancestors(of index: Int) -> [Int] {
            var found: [Int] = []
            var parent = entries[index].parent
            while let next = parent {
                found.append(next)
                parent = entries[next].parent
            }
            return found
        }
        func isKeyboardPart(_ node: UINode) -> Bool {
            node.role == .keyboard || KeyboardBar.isBar(node) || node.id == KeyboardBar.containerID
        }
        func band(_ index: Int) -> UIFrame? {
            guard let visible = nodes[index].frame?.intersection(viewport), visible.y < floor else { return nil }
            return UIFrame(x: visible.x, y: visible.y, width: visible.width, height: min(visible.y + visible.height, floor) - visible.y)
        }
        let scrollers = entries.indices.filter { index in
            [.scrollView, .list].contains(nodes[index].role) && !stack.isBeneath(index: index) && band(index) != nil
                && !isKeyboardPart(nodes[index]) && !ancestors(of: index).contains { isKeyboardPart(nodes[$0]) }
        }
        let focused = entries.indices.first { nodes[$0].role.isTextInput && nodes[$0].state.focused == true }
        let holding = focused.map { ancestors(of: $0).filter { scrollers.contains($0) } } ?? []
        let rest = scrollers.filter { !holding.contains($0) }.sorted { lhs, rhs in
            let (left, right) = (band(lhs), band(rhs))
            return (left?.width ?? 0) * (left?.height ?? 0) > (right?.width ?? 0) * (right?.height ?? 0)
        }
        let fields = nodes.filter(\.role.isTextInput).compactMap(\.frame).map { $0.outset(by: KeyboardDismiss.fieldMargin) }
        let avoid = keys + chrome + fields
        let controls = nodes.enumerated().filter { $0.element.isActionable && !stack.isBeneath(index: $0.offset) }.compactMap(\.element.frame)
        for index in holding + rest {
            guard let band = band(index) else { continue }
            let scroller = nodes[index]
            let surface: Surface = scroller.contains(where: \.role.isTextInput) ? .form : .list
            let xs = [band.x + band.width * 0.5, band.x + 40, band.x + band.width - 40].filter { $0 >= band.x && $0 < band.x + band.width }
            var y = band.y + band.height - 24
            while y - (band.y + 8) >= shortestDrag {
                for x in xs {
                    let start = UIPoint(x: x, y: y)
                    guard !avoid.contains(where: { $0.contains(start) }), !controls.contains(where: { $0.contains(start) }) else { continue }
                    let chain = KeyboardDismiss.chain(in: tree.roots, at: start, viewport: viewport)
                    guard let hit = chain.last, hit.role != .keyboard, !SignInHit.isHiddenByChrome(chain),
                          !chain.contains(where: { $0.isActionable || $0.role.isTextInput }),
                          chain.last(where: { [.scrollView, .list].contains($0.role) }) == scroller
                              || isPassThrough(hit) && !chain.contains(where: { [.scrollView, .list].contains($0.role) }) else { continue }
                    return Drag(start: start, end: UIPoint(x: x, y: y - min(dragLength, y - (band.y + 8))), surface: surface)
                }
                y -= 36
            }
        }
        return nil
    }

    /// `its Done bar, 3 taps on empty space and a drag up on the form`: each way tried, in order, with taps counted together.
    public static func list(_ attempts: [Attempt]) -> String {
        var parts: [String] = []
        var taps = 0
        func flush() {
            if taps > 0 { parts.append("\(taps) tap\(taps == 1 ? "" : "s") on empty space") }
            taps = 0
        }
        for attempt in attempts {
            if attempt == .tap {
                taps += 1
                continue
            }
            flush()
            parts.append(attempt.listed)
        }
        flush()
        guard let last = parts.popLast() else { return "" }
        return parts.isEmpty ? last : parts.joined(separator: ", ") + " and " + last
    }

    /// `pressed its Done bar`, then what went before it and what the drag may have moved.
    public static func hidden(by worked: Attempt, after earlier: [Attempt]) -> String {
        var line = worked.done
        if !earlier.isEmpty { line += ", after " + list(earlier) }
        if let scrolled = worked.scrolled { line += "; " + scrolled.prefix(1).lowercased() + scrolled.dropFirst() }
        return line
    }
}
