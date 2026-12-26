import Foundation

/// How a cover check knew what is drawn over a tap target.
public enum CoverEvidence: String, Sendable, CaseIterable {
    /// The iOS simulator's own hit-test at the tap point.
    case hitTest
    /// Android's drawing order and window layers, walked down to the tap point.
    case drawingOrder
    /// The order the tree lists elements in, which is not how they are drawn: only a guess.
    case treeOrder
    /// A LogBox toast's touch area, which reaches beyond the frame the tree gives it.
    case logBoxTouchArea
    /// The iOS simulator's hit-test found a view another process draws over the app, such as a system prompt.
    case otherProcess
    /// The touch area of Expo's floating dev menu button, a circle wider than the icon the tree gives.
    case devMenuTouchArea
    /// Android's status or navigation bar, a window of its own over an app drawn behind it, which takes every touch in its frame.
    case systemBar
    /// Android's drawing order inside an app window that is hidden whole, as under a keyboard panel, where every view reads not visible, drawn or not: only a guess.
    case hiddenWindow
    /// The app's own alert on a foldable's screen, which takes every touch in its window while it is up.
    case alert
}

/// What a selector tap would land on instead of its target.
public struct CoverVerdict: Equatable, Sendable {
    public var cover: UINode
    public var evidence: CoverEvidence
    /// True when the evidence is sure enough to refuse the tap; otherwise it only warns.
    public var isConfident: Bool
    /// The page or covered screen the cover is on.
    public var screen: String?
    /// The hit-test found the target, and only another scroll view's or a footer's place in the tree raises the doubt.
    public var hitFoundTarget = false
    /// For a bar group, the bar it draws at the point, the only part of its frame that takes touches.
    public var barStrip: UIFrame?

    public init(cover: UINode, evidence: CoverEvidence, isConfident: Bool, screen: String? = nil) {
        self.cover = cover
        self.evidence = evidence
        self.isConfident = isConfident
        self.screen = screen
    }

    /// True when the tap may still go to a part of the target beside the cover, once a hit-test there finds the target.
    public var leavesPartShowing: Bool {
        isConfident && (evidence == .hitTest || evidence == .devMenuTouchArea)
    }

    /// True when Android draws a plain label on `target`, inside its frame and holding nothing to press, such as a badge on a card; anything else may be a page's or a dialog's, whose background the tree leaves out.
    public func isLabelDrawn(on target: UINode) -> Bool {
        guard isConfident, evidence == .drawingOrder, cover.normalizedLabel != nil, !cover.contains(where: { $0.role.isActionable || $0.role.isTextInput }),
              let frame = cover.frame, let targetFrame = target.frame else { return false }
        return targetFrame.encloses(frame, tolerance: TransitionGuard.frameTolerance)
    }

    /// Where the cover takes touches.
    public var touchFrame: UIFrame? {
        if let barStrip { return barStrip }
        guard evidence == .devMenuTouchArea else { return cover.frame }
        return KnownOverlays.devMenuButtonTouchFrame(of: cover)
    }
}

/// Decides whether a selector tap's point reaches its target, from a hit-test, Android's drawing order or, failing both, tree order.
public enum CoverJudge {
    /// What a tap at `point` on `target` (from `matched`) would reach instead, given the simulator's `hit` if any and a LogBox toast grown by `logBoxInset`; nil when it reaches the target.
    /// With `otherProcessCovers`, set while the tree shows a prompt's host, a hit from a process the tree does not hold covers.
    public static func judge(
        target: UINode,
        matched: UINode,
        point: UIPoint,
        candidates: [UINode],
        roots: [UINode],
        viewport: UIFrame,
        stack: ScreenStack,
        hit: UINode?,
        logBoxInset: Double = 0,
        otherProcessCovers: Bool = false
    ) -> CoverVerdict? {
        judge(
            target: target, matched: matched, point: point, candidates: candidates, on: CoverGround(roots: roots, viewport: viewport, stack: stack), hit: hit,
            logBoxInset: logBoxInset, otherProcessCovers: otherProcessCovers
        )
    }

    /// `judge` against a tree already read for many checks.
    public static func judge(
        target: UINode,
        matched: UINode,
        point: UIPoint,
        candidates: [UINode],
        on ground: CoverGround,
        hit: UINode?,
        logBoxInset: Double = 0,
        otherProcessCovers: Bool = false
    ) -> CoverVerdict? {
        var context = Context(target: target, matched: matched, point: point, candidates: candidates, ground: ground)
        context.logBoxInset = logBoxInset
        context.otherProcessCovers = otherProcessCovers
        // A hit-test answers only for the icon, so it can name the target inside the button's circle.
        if let button = context.devMenuButtonCover() {
            return context.verdict(button, .devMenuTouchArea, confident: true)
        }
        let judged = judged(context, hit: hit)
        if judged?.isConfident == true {
            return judged
        }
        if let alert = ground.alert(blocking: matched), alert.frame?.contains(point) == true {
            return context.verdict(alert, .alert, confident: true)
        }
        // A toast's touch area reaches past its frame, so only a confident verdict outweighs it.
        let toast = context.logBoxTouchCover()
        if toast?.isConfident == true {
            return toast
        }
        return judged ?? toast
    }

    /// The verdict from a hit-test, Android's drawing order or tree order alone; nil when the point is clear.
    private static func judged(_ context: Context, hit: UINode?) -> CoverVerdict? {
        if context.otherProcessCovers, let hit, SystemPrompt.isForeign(hit, in: context.roots) {
            return context.verdict(hit, .otherProcess, confident: true)
        }
        if let hit {
            let judgement = context.judge(hit: hit)
            if case .clear = judgement, let outside = context.candidateOutsideScrollView() {
                var verdict = context.verdict(outside, .treeOrder, confident: false)
                verdict.hitFoundTarget = true
                return verdict
            }
            switch judgement {
            case .clear: return nil
            case .cover(let node, let confident): return context.verdict(node, .hitTest, confident: confident)
            case .guess(let node): return context.verdict(node, .treeOrder, confident: false)
            case .undecided: break
            }
        } else if context.target.isAndroidNode, let judgement = context.drawnJudgement() {
            switch judgement {
            case .clear: return nil
            case .cover(let node, let confident):
                // With its whole window hidden a view Android never draws, such as one at zero opacity, reads like any other.
                if confident, context.isHiddenWithItsWindow(node) {
                    return context.verdict(node, .hiddenWindow, confident: false)
                }
                return context.verdict(node, .drawingOrder, confident: confident)
            case .guess(let node): return context.verdict(node, .treeOrder, confident: false)
            case .undecided: break
            }
        }
        return context.guess(viewport: context.viewport).map { context.verdict($0, .treeOrder, confident: false) }
    }

    /// True only when the simulator's hit-test at `point` answered with the target or something inside it. Android's drawing order is no proof, as React Native leaves an opaque page's background out of the tree.
    public static func surelyReaches(target: UINode, matched: UINode, point: UIPoint, roots: [UINode], viewport: UIFrame, stack: ScreenStack, hit: UINode) -> Bool {
        surelyReaches(target: target, matched: matched, point: point, on: CoverGround(roots: roots, viewport: viewport, stack: stack), hit: hit)
    }

    /// `surelyReaches` against a tree already read for many checks.
    public static func surelyReaches(target: UINode, matched: UINode, point: UIPoint, on ground: CoverGround, hit: UINode) -> Bool {
        Context(target: target, matched: matched, point: point, candidates: [], ground: ground).isOwnHit(hit)
    }

    /// What Android's drawing order surely draws over target at point: the cover a selector tap refuses outright; nil when the point reaches it or the order cannot tell.
    public static func drawnCover(of target: UINode, at point: UIPoint, roots: [UINode], viewport: UIFrame, stack: ScreenStack) -> UINode? {
        guard target.isAndroidNode else { return nil }
        let context = Context(target: target, matched: target, point: point, candidates: [], ground: CoverGround(roots: roots, viewport: viewport, stack: stack))
        guard case .cover(let node, confident: true)? = context.drawnJudgement(), !context.isHiddenWithItsWindow(node) else { return nil }
        return node
    }

    /// True when Android's drawing order, looking beneath views that pass the touch on, puts `target` on top at `point`; false when something else is there or the order cannot tell.
    static func drawnClear(of target: UINode, at point: UIPoint, in tree: UITree) -> Bool {
        guard target.isAndroidNode, let viewport = tree.viewport else { return false }
        let roots = TreeIndex(roots: tree.roots.filter { $0.role != .keyboard })
        let context = Context(target: target, matched: target, point: point, candidates: [], ground: CoverGround(tree: roots, viewport: viewport, stack: ScreenStack.build(roots, viewport: viewport)))
        guard case .clear? = context.drawnJudgement() else { return false }
        return true
    }

    /// True when Android's drawing order puts `target`, or something it holds, on top at `point` with nothing else listed there, not even a view that would pass a touch on; false when the order cannot tell.
    public static func isDrawnOnTop(_ target: UINode, at point: UIPoint, on ground: CoverGround) -> Bool {
        guard target.isAndroidNode, let path = drawnPath(at: point, in: ground.tree, skipping: []) else { return false }
        let top = ground.tree.index(at: path)
        return ground.tree.indexes(of: target).contains { ground.tree.subtree($0).contains(top) }
    }

    /// The hit path, with `skipping` taken as gone, when Android's drawing order or window layers order every set of siblings it passes; nil otherwise.
    static func drawnPath(at point: UIPoint, in tree: TreeIndex, skipping: Set<[Int]>) -> [Int]? {
        let roots = tree.roots
        if roots.count > 1, roots.contains(where: { $0.windowLayer == nil }) {
            return nil
        }
        let path = UITree.hitPath(in: tree, at: point, skipping: skipping)
        guard !path.isEmpty else { return nil }
        let chain = UITree.nodes(along: path, in: roots)
        for (parent, _) in zip(chain, chain.dropFirst()) where parent.children.count > 1 {
            guard UITree.drawingOrders(of: parent.children) != nil else { return nil }
        }
        return path
    }

    /// The drawn chain's top, looking beneath views with nothing to touch at the point (an Expo dev client's tools button, a screen's own empty wrappers), as Android passes the touch on.
    static func drawnTop(at point: UIPoint, in tree: TreeIndex, holding targets: [UINode], viewport: UIFrame, stack: ScreenStack) -> UINode? {
        let roots = tree.roots
        let targetsPage = stack.pages.isEmpty ? nil : targets.flatMap { tree.indexes(of: $0) }.compactMap(stack.page(holding:)).last
        var skipping = Set<[Int]>()
        for _ in 0..<8 {
            guard let path = drawnPath(at: point, in: tree, skipping: skipping) else { return nil }
            let chain = UITree.nodes(along: path, in: roots)
            guard let top = chain.last else { return nil }
            let holdsTarget = targets.contains { target in top.contains { $0.isSameElement(as: target) } }
            // In Compose a node that takes no taps hands the touch to what lies beneath it, as a row's text does to the button beside it.
            if chain.count > 1, !holdsTarget, !top.isActionable, isComposeNode(in: chain) {
                skipping.insert(path)
                continue
            }
            let index = tree.index(at: path)
            guard chain.count > 1, !isPlausibleOccluder(top), !holdsTarget, let frame = top.frame,
                  spans(frame, viewport) ? passesTouch(top, at: index, in: chain, stack: stack, targetsPage: targetsPage) : isOwnEmptySlot(top, in: chain, tree: tree, holding: targets, viewport: viewport, stack: stack) else {
                return top
            }
            skipping.insert(path)
        }
        return nil
    }

    /// A native host off every page passes the touch on; a React Native view only on the target's own page, holding nothing to show or press anywhere, never the page itself.
    private static func passesTouch(_ node: UINode, at index: Int, in chain: [UINode], stack: ScreenStack, targetsPage: ScreenStack.Page?) -> Bool {
        let react = isReactView(node, in: chain)
        if let page = targetsPage, index != page.index, page.content.contains(index) {
            return react && !holdsContent(node)
        }
        return !react && !stack.pages.contains { $0.content.contains(index) }
    }

    /// An empty React Native view inside a part of the screen smaller than the screen that also holds the target, such as a header's slot beside its button; on a screen a page covers it says nothing.
    private static func isOwnEmptySlot(_ node: UINode, in chain: [UINode], tree: TreeIndex, holding targets: [UINode], viewport: UIFrame, stack: ScreenStack) -> Bool {
        guard isReactView(node, in: chain), !holdsContent(node) else { return false }
        return chain.dropLast().contains { ancestor in
            guard !containerRoles.contains(ancestor.role), let frame = ancestor.frame, !spans(frame, viewport) else { return false }
            return targets.contains { target in
                !stack.isBeneath(target, in: tree) && ancestor.contains { $0.isSameElement(as: target) }
            }
        }
    }

    private static func holdsContent(_ node: UINode) -> Bool {
        node.children.contains { $0.contains(where: \.isTelling) }
    }

    /// A node of a Jetpack Compose host, which takes touches only where a modifier handles them.
    static func isComposeNode(in chain: [UINode]) -> Bool {
        chain.contains { $0.androidClassName?.hasPrefix("androidx.compose.") == true }
    }

    /// The classes Android names a React Native view by: `ReactViewGroup`'s own, or a role's.
    private static let reactViewClasses: Set<String> = ["android.view.ViewGroup", "android.view.View"]

    /// A React Native view outside a Compose host (whose nodes are `android.view.View` too): React takes its touches in JavaScript, so nothing passes beneath it.
    static func isReactView(_ node: UINode, in chain: [UINode]) -> Bool {
        guard let className = node.androidClassName else { return false }
        if className.hasPrefix("com.facebook.react.") { return true }
        return reactViewClasses.contains(className) && !isComposeNode(in: chain)
    }

    private static let containerRoles: Set<UIRole> = [.window, .application, .scrollView, .list]

    /// True when `area` overlaps `frame` by a point or more of height.
    public static func reaches(_ area: UIFrame, _ frame: UIFrame?) -> Bool {
        guard let frame, let overlap = area.intersection(frame) else { return false }
        return overlap.height >= 1
    }

    /// Covers at least 80 percent of the viewport, as a screen's root or backdrop does.
    static func spans(_ frame: UIFrame, _ viewport: UIFrame) -> Bool {
        guard let visible = frame.intersection(viewport) else { return false }
        return visible.area >= 0.8 * viewport.area
    }

    /// A control, or labelled content that is not a container: something a tap on it would visibly reach. Unlabelled groups wrap content rather than draw over it.
    public static func isPlausibleOccluder(_ node: UINode) -> Bool {
        node.role.isActionable || (node.normalizedLabel != nil && !containerRoles.contains(node.role))
    }

    /// An unlabelled group holding controls, such as a tab bar or a footer bar, whose padding takes a touch though nothing in it is labelled there.
    public static func isBar(_ node: UINode) -> Bool {
        !node.role.isActionable && node.normalizedLabel == nil && !containerRoles.contains(node.role) && node.role != .keyboard
            && node.children.contains { $0.contains { $0.role.isActionable } }
    }

    /// A bar at `point`, nearly as wide as the screen and at most a quarter of its height, that does not lie inside `target`: something drawn over the target there.
    public static func isBar(_ node: UINode, over target: UINode, at point: UIPoint, viewport: UIFrame) -> Bool {
        guard isBar(node), let frame = node.frame, frame.contains(point),
              frame.width >= 0.8 * viewport.width, frame.height <= viewport.height / 4 else { return false }
        return target.frame.map { !$0.encloses(frame, tolerance: TransitionGuard.frameTolerance) } ?? true
    }

    enum HitJudgement {
        case clear
        case cover(UINode, confident: Bool)
        /// Only tree order points at it.
        case guess(UINode)
        case undecided
    }

    struct Context {
        let target: UINode
        let matched: UINode
        let point: UIPoint
        let candidates: [UINode]
        let ground: CoverGround
        /// The target and the matched element with everything inside them.
        let own: [UINode]
        /// The page drawn over the target's screen, if the stack shows one.
        let pageOverTarget: ScreenStack.Page?
        var logBoxInset = 0.0
        var otherProcessCovers = false

        var roots: [UINode] { ground.roots }
        var viewport: UIFrame { ground.viewport }
        var stack: ScreenStack { ground.stack }
        var flat: [UINode] { ground.tree.nodes }
        /// Scroll indicators, which take no taps.
        var indicators: [UINode] { ground.indicators }

        init(target: UINode, matched: UINode, point: UIPoint, candidates: [UINode], ground: CoverGround) {
            self.target = target
            self.matched = matched
            self.point = point
            self.candidates = candidates.filter { candidate in !ground.indicators.contains { $0.isSameElement(as: candidate) } }
            self.ground = ground
            own = target.flattened() + matched.flattened()
            pageOverTarget = [target, matched].lazy.compactMap { ground.stack.page(over: $0, in: ground.tree) }.first
        }

        /// The judgement of what Android's drawing order puts on top at the point; nil when the order cannot tell.
        func drawnJudgement() -> HitJudgement? {
            CoverJudge.drawnTop(at: point, in: ground.tree, holding: [target, matched], viewport: viewport, stack: stack).map(judge(hit:))
        }

        /// `node` is hidden along with its whole app window, as a keyboard panel over an app leaves it.
        func isHiddenWithItsWindow(_ node: UINode) -> Bool {
            ground.tree.firstIndex(of: node).map(ground.tree.flat.isHiddenWithItsWindow) ?? false
        }

        func verdict(_ node: UINode, _ evidence: CoverEvidence, confident: Bool) -> CoverVerdict {
            let screen = ground.tree.firstIndex(of: node).flatMap(stack.screenName(of:))
            var verdict = CoverVerdict(cover: node, evidence: evidence, isConfident: confident, screen: screen)
            verdict.barStrip = BarGroup.strips(of: node, viewport: viewport)?.first { $0.contains(point) }
            return verdict
        }

        private func isOwn(_ node: UINode) -> Bool {
            own.contains { $0.isLoosely(node) } || [target, matched].contains { OwnContent.isOwn(node, of: $0, in: ground.tree, stack: stack) }
        }

        private func isAncestor(_ node: UINode, of descendant: UINode) -> Bool {
            !node.isSameElement(as: descendant) && node.contains { $0.isSameElement(as: descendant) }
        }

        /// The smallest plausible occluder on the page over the point, else the page itself.
        private func cover(on page: ScreenStack.Page) -> UINode {
            let onPage = page.content.sorted().compactMap { $0 < flat.count ? flat[$0] : nil }
            let atPoint = onPage.filter { node in
                node.frame?.contains(point) == true && CoverJudge.isPlausibleOccluder(node) && !indicators.contains { $0.isSameElement(as: node) }
            }
            return atPoint.min { $0.area < $1.area } ?? flat[page.index]
        }

        /// The hit as an element of the tree, found again when it moved by up to a point between reads; Android's drawn top carries what it holds, which tells it from a wrapper that looks the same.
        private func placed(_ hit: UINode) -> UINode? {
            let copies = ground.tree.indexes(of: hit)
            return (hit.isAndroidNode ? copies.first { flat[$0] == hit } : nil).map { flat[$0] }
                ?? BarGroup.answering(among: copies.map { flat[$0] }, at: point, viewport: viewport)
                ?? BarGroup.answering(among: flat.filter { $0.isLoosely(hit) }, at: point, viewport: viewport) ?? namedInTree(hit)
        }

        /// A simulator's point read can give an element another role than its tree read, so its id and frame find it.
        private func namedInTree(_ hit: UINode) -> UINode? {
            guard let id = hit.normalizedID, let frame = hit.frame else { return nil }
            return flat.first { $0.normalizedID == id && $0.frame?.isWithinTolerance(of: frame) == true }
        }

        /// The target read again after its label ticked: the same role and id, or with no id the same role within a point; never an element the tree names apart.
        private func isOwnHit(_ hit: UINode, placed: UINode?) -> Bool {
            if let placed {
                return isOwn(placed)
            }
            return own.contains { node in
                guard node.role == hit.role else { return false }
                if let id = hit.normalizedID {
                    return node.normalizedID == id
                }
                guard node.normalizedID == nil, let mine = node.frame, let theirs = hit.frame else { return false }
                return mine.isWithinTolerance(of: theirs)
            }
        }

        /// Another labelled element in the labelled target's own place, which the hit names: the next page's title over this one's.
        private func elementNamed(by hit: UINode, placed: UINode?) -> UINode? {
            guard let label = hit.normalizedLabel, let frame = hit.frame, let targetFrame = target.frame,
                  let mine = target.normalizedLabel, !mine.contains(label), !label.contains(mine) else { return nil }
            func isOther(_ node: UINode) -> Bool {
                !isOwn(node) && ![target, matched].contains(where: { isAncestor(node, of: $0) })
            }
            if let placed {
                return placed.frame.map { $0.isWithinTolerance(of: targetFrame) } == true && isOther(placed) ? placed : nil
            }
            return flat.first { node in
                node.normalizedLabel == label && node.frame.map { $0.isWithinTolerance(of: frame) } == true && isOther(node)
            }
        }

        /// A screen-filling group with an id, other than the target and holding neither it nor what it matched: a page whose own area took the touch.
        private func pageGroup(_ placed: UINode?) -> UINode? {
            guard let placed, placed.normalizedID != nil, placed.normalizedLabel == nil, !placed.role.isActionable,
                  !CoverJudge.containerRoles.contains(placed.role), !isOwn(placed),
                  ![target, matched].contains(where: { isAncestor(placed, of: $0) }),
                  let frame = placed.frame, CoverJudge.spans(frame, viewport) else { return nil }
            return placed
        }

        /// The hit is the target or inside it.
        func isOwnHit(_ hit: UINode) -> Bool {
            isOwn(hit) || isOwnHit(hit, placed: placed(hit))
        }

        /// An unplaced hit of the target's role over most of its frame, with no other id: maybe the target moved, so never a confident cover.
        private func mayBeTarget(_ hit: UINode) -> Bool {
            [target, matched].contains { node in
                guard node.role == hit.role, let mine = node.frame, let theirs = hit.frame,
                      node.normalizedID == nil || hit.normalizedID == nil,
                      let overlap = mine.intersection(theirs) else { return false }
                return overlap.area >= 0.8 * max(mine.area, theirs.area)
            }
        }

        /// A screen-sized group of the app's own a simulator answered with, once its hit-test has retried: it may be a veil over the target, so it is a guess, not proof the point is clear. The application itself says nothing, and a prompt's host has its own check.
        private func isUnexplainedScreenSizedAnswer(_ hit: UINode) -> Bool {
            !hit.isAndroidNode && !otherProcessCovers && !SystemPrompt.isForeign(hit, in: roots)
                && ![.application, .window].contains(hit.role) && hit.frame.map { CoverJudge.spans($0, viewport) } == true
        }

        /// The application or window root, or a node spanning the viewport around the target: a hit on it says nothing about the point.
        private func isScreenRoot(_ hit: UINode, placed: UINode?) -> Bool {
            let rootRoles: Set<UIRole> = [.application, .window]
            guard let placed else {
                return rootRoles.contains(hit.role) && roots.contains { $0.role == hit.role && $0.label == hit.label }
            }
            guard [target, matched].contains(where: { isAncestor(placed, of: $0) }) else { return false }
            return rootRoles.contains(placed.role) || placed.frame.map { CoverJudge.spans($0, viewport) } == true
        }

        /// A bar group answered for a point between its bars, where it draws nothing: like the screen's root, it says nothing about the point.
        private func isBarGroupGap(_ node: UINode) -> Bool {
            BarGroup.strips(of: node, viewport: viewport).map { strips in !strips.contains { $0.contains(point) } } ?? false
        }

        /// A hit on a scroll indicator, placed in the tree or lying along one of its scroll views.
        private func isIndicator(_ hit: UINode, placed: UINode?) -> Bool {
            guard let placed else { return ScrollIndicator.isIndicator(hit, alongAnyScrollViewIn: roots) }
            return indicators.contains { $0.isSameElement(as: placed) }
        }

        /// An unlabelled hit whose own frame does not hold the point answered for another place, as a turned simulator's point read can, so it proves no cover; a label still names its carrier.
        func judge(hit: UINode) -> HitJudgement {
            let judgement = judgeAnswer(hit)
            if case .cover = judgement, hit.normalizedLabel == nil, let frame = hit.frame, !frame.encloses(UIFrame(x: point.x, y: point.y, width: 0, height: 0), tolerance: TransitionGuard.frameTolerance) {
                return .undecided
            }
            return judgement
        }

        private func judgeAnswer(_ hit: UINode) -> HitJudgement {
            let placed = placed(hit)
            if isOwn(hit) || isOwnHit(hit, placed: placed) {
                return .clear
            }
            if let other = elementNamed(by: hit, placed: placed) {
                return .cover(other, confident: true)
            }
            if let page = pageGroup(placed) {
                return .cover(page, confident: true)
            }
            // An unlabelled container holds what lies inside its frame, which an iOS simulator lists beside it rather than within; Android nests it.
            if !target.isActionable, target.normalizedLabel == nil, pageOverTarget == nil, !(placed?.isAndroidNode ?? false), let mine = target.frame, let theirs = (placed ?? hit).frame,
               mine.encloses(theirs, tolerance: TransitionGuard.frameTolerance) {
                return otherScrollContent(hit, placed: placed).map { .cover($0, confident: true) } ?? .clear
            }
            if isIndicator(hit, placed: placed) {
                return .undecided
            }
            let barGap = isBarGroupGap(placed ?? hit)
            if barGap || isScreenRoot(hit, placed: placed) {
                if let page = pageOverTarget {
                    return .cover(cover(on: page), confident: true)
                }
                return controlOverPoint().map { .guess($0) } ?? (!barGap && isUnexplainedScreenSizedAnswer(hit) ? .guess(hit) : .clear)
            }
            if let label = hit.normalizedLabel, let frame = hit.frame {
                // An ancestor of the target holds it, so it never covers it, whatever label it merges.
                let carriers = flat.filter { node in
                    node.frame.map { $0.encloses(frame, tolerance: TransitionGuard.frameTolerance) } == true
                        && node.normalizedLabel.map { $0 == label || $0.contains(label) } == true
                        && !(placed.map { node.isSameElement(as: $0) } ?? false)
                        && (node.role.isActionable || isOwn(node))
                        && ![target, matched].contains(where: { isAncestor(node, of: $0) })
                }
                if carriers.contains(where: isOwn) {
                    return .clear
                }
                if let carrier = carriers.min(by: { $0.area < $1.area }) {
                    return .cover(carrier, confident: true)
                }
            }
            let node = placed ?? hit
            if let placed, ![target, matched].contains(where: { isAncestor(placed, of: $0) }), CoverJudge.isBar(placed, over: target, at: point, viewport: viewport) {
                return .cover(placed, confident: true)
            }
            if let placed, [target, matched].contains(where: { isAncestor(placed, of: $0) }) {
                if !candidates.contains(where: { isAncestor(placed, of: $0) }), pageOverTarget == nil {
                    return .clear
                }
            } else if !node.role.isActionable, !(placed?.isAndroidNode ?? false), let frame = node.frame, let targetFrame = target.frame,
                      targetFrame.encloses(frame, tolerance: TransitionGuard.frameTolerance) {
                // An iOS simulator lists what a target draws beside it; Android nests it, so a node placed elsewhere there is never the target's own.
                let enclosing = candidates.filter { candidate in
                    candidate.role.isActionable && candidate.frame.map { $0.encloses(frame, tolerance: TransitionGuard.frameTolerance) } == true
                }
                return enclosing.min { $0.area < $1.area }.map { .cover($0, confident: false) } ?? .clear
            } else if CoverJudge.isPlausibleOccluder(node) {
                return placed == nil && mayBeTarget(hit) ? .undecided : .cover(node, confident: true)
            }
            if let page = pageOverTarget {
                return .cover(cover(on: page), confident: true)
            }
            if let placed, ![target, matched].contains(where: { isAncestor(placed, of: $0) }) {
                return .cover(placed, confident: isOtherScreenOverGroup(placed))
            }
            return isUnexplainedScreenSizedAnswer(hit) ? .guess(hit) : .undecided
        }

        /// For a group holding its own scroll view, what the hit names in another scroll view: not its content, though it lies inside its frame.
        private func otherScrollContent(_ hit: UINode, placed: UINode?) -> UINode? {
            guard target.flattened().contains(where: { [.scrollView, .list].contains($0.role) }) else { return nil }
            let frame = hit.frame
            let named = placed ?? hit.normalizedLabel.flatMap { label in
                flat.first { node in
                    node.normalizedLabel?.contains(label) == true && frame.map { node.frame?.encloses($0, tolerance: TransitionGuard.frameTolerance) == true } == true
                }
            }
            guard let named, !own.contains(where: { $0.isSameElement(as: named) }), let index = ground.tree.firstIndex(of: named) else { return nil }
            return ground.tree.chain(to: index).dropLast().contains { [.scrollView, .list].contains($0.role) } ? named : nil
        }

        /// An unlabelled group is judged by what shows there: Android draws a scrolling list or a page over it, reaching past it and so not its own, with the group's content beneath.
        private func isOtherScreenOverGroup(_ node: UINode) -> Bool {
            guard node.isAndroidNode, !target.isActionable, target.normalizedLabel == nil, let mine = target.frame, let theirs = node.frame,
                  !mine.encloses(theirs, tolerance: TransitionGuard.frameTolerance) else { return false }
            if [.scrollView, .list].contains(node.role), node.children.contains(where: { $0.flattened().contains(where: \.isTelling) }) {
                return true
            }
            guard let index = ground.tree.firstIndex(of: node), let page = stack.pages.last(where: { $0.content.contains(index) }) else { return false }
            return ground.tree.firstIndex(of: target).map { !page.content.contains($0) } ?? false
        }

        /// The nearest scroll view or list holding the target or the matched element.
        private var scrollAncestor: UINode? {
            for node in [target, matched] {
                guard let index = ground.tree.firstIndex(of: node) else { continue }
                if let scroll = ground.tree.chain(to: index).dropLast().last(where: { [.scrollView, .list].contains($0.role) }) {
                    return scroll
                }
            }
            return nil
        }

        /// The smallest candidate at the point outside the target's scroll view, such as a footer floating over it: a hit-test may answer with what the scroll view holds beneath it.
        func candidateOutsideScrollView() -> UINode? {
            guard let scroll = scrollAncestor else { return nil }
            let inside = scroll.flattened()
            return candidates.filter { candidate in
                guard !isOwn(candidate), let frame = candidate.frame, frame.contains(point), !CoverJudge.spans(frame, viewport),
                      !inside.contains(where: { $0.isSameElement(as: candidate) }),
                      !candidate.contains(where: { $0.isSameElement(as: scroll) }),
                      !isOnScreenBeneathTarget(candidate) else { return false }
                return scroll.frame.map { !frame.encloses($0, tolerance: 0) } ?? true
            }.min { $0.area < $1.area }
        }

        /// On a page or screen-sized view the target is not on, with the target listed after it: the screen a sheet was presented over, which a clean hit-test is right about.
        private func isOnScreenBeneathTarget(_ candidate: UINode) -> Bool {
            guard pageOverTarget == nil, let index = ground.tree.firstIndex(of: candidate), let held = ground.tree.firstIndex(of: target) else { return false }
            if let page = stack.page(holding: index), !page.content.contains(held) {
                return true
            }
            let path = ground.tree.indexPath(to: index), targetPath = ground.tree.indexPath(to: held)
            let shared = zip(path, targetPath).prefix { $0 == $1 }.count
            guard shared < path.count, shared < targetPath.count, targetPath[shared] > path[shared] else { return false }
            var branch = roots[path[0]]
            for index in path[1..<(shared + 1)] {
                branch = branch.children[index]
            }
            guard let shown = branch.frame?.intersection(viewport) else { return false }
            return ScreenStack.share(of: shown, in: viewport) >= ScreenStack.minimumShare
        }

        /// Expo's floating dev menu button when its circle takes the point: never the target's own icon, one inside the target, one beneath a page or one Android draws below it.
        func devMenuButtonCover() -> UINode? {
            ground.devMenuButtons.first { button in
                guard let frame = button.frame, KnownOverlays.devMenuButton(button, takes: point), !isOwn(button), !stack.isBeneath(button, in: ground.tree) else { return false }
                if let order = UITree.zOrder(of: button, over: target, in: ground.tree), order.byDrawingOrder, !order.isAbove { return false }
                return !holdsDevMenuIcon(frame)
            }
        }

        /// The target wraps the icon, as a control no bigger than the button does, or a container holds it: a row wider than the button can lie under it.
        private func holdsDevMenuIcon(_ icon: UIFrame) -> Bool {
            guard let mine = target.frame, mine.encloses(icon, tolerance: TransitionGuard.frameTolerance) else { return false }
            let wrapper = KnownOverlays.devMenuButtonSize + 10
            return (mine.width <= wrapper && mine.height <= wrapper) || (!target.isActionable && target.normalizedLabel == nil)
        }

        /// The first control over the point that is neither the target's own, inside its frame, nor a backdrop: a root hit says nothing, so it is only a guess.
        private func controlOverPoint() -> UINode? {
            candidates.first { candidate in
                guard candidate.role.isActionable, !isOwn(candidate), let frame = candidate.frame, !CoverJudge.spans(frame, viewport) else { return false }
                return target.frame.map { !$0.encloses(frame, tolerance: 0) } ?? true
            }
        }

        /// A LogBox toast over the target whose touch area takes the point beyond its frame; a guess when that area only reaches the target's frame.
        func logBoxTouchCover() -> CoverVerdict? {
            let toasts = candidates.compactMap { candidate -> (node: UINode, area: UIFrame)? in
                guard let area = KnownOverlays.logBoxTouchArea(of: candidate, in: viewport, inset: logBoxInset), !stack.isBeneath(candidate, in: ground.tree),
                      UITree.zOrder(of: candidate, over: target, in: ground.tree)?.isAbove == true else { return nil }
                return (candidate, area)
            }
            if let taking = toasts.first(where: { $0.area.contains(point) && $0.node.frame?.contains(point) == false }) {
                return verdict(taking.node, .logBoxTouchArea, confident: true)
            }
            return toasts.first { CoverJudge.reaches($0.area, target.frame) }.map { verdict($0.node, .logBoxTouchArea, confident: false) }
        }

        /// Without a hit-test or drawing order: a page over the target's screen, else the first candidate neither inside the target nor a backdrop.
        func guess(viewport: UIFrame) -> UINode? {
            if let page = pageOverTarget {
                return cover(on: page)
            }
            let targetFrame = target.frame
            return candidates.first { candidate in
                guard let frame = candidate.frame else { return true }
                if CoverJudge.spans(frame, viewport) { return false }
                guard let targetFrame else { return true }
                return !targetFrame.encloses(frame, tolerance: 0)
            }
        }
    }
}

extension UINode {
    /// The same element read again: role, id and label equal and the frame within a point.
    func isLoosely(_ other: UINode) -> Bool {
        guard role == other.role, id == other.id, label == other.label else { return false }
        switch (frame, other.frame) {
        case (nil, nil):
            return true
        case (let mine?, let theirs?):
            return mine.isWithinTolerance(of: theirs)
        default:
            return false
        }
    }

    var androidClassName: String? {
        guard case .android(let attributes) = native else { return nil }
        return attributes.className
    }

    var area: Double {
        frame.map { $0.width * $0.height } ?? .infinity
    }
}

extension UIFrame {
    var area: Double { width * height }

    /// Each edge and size within `TransitionGuard.frameTolerance`.
    public func isWithinTolerance(of other: UIFrame) -> Bool {
        let tolerance = TransitionGuard.frameTolerance
        return abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}
