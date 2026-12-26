import Foundation

/// A toolbar group over the whole screen holding only bar items along its edges, as SwiftUI's `Toolbar` group around a navigation bar and a tab bar: it draws those bars and nothing between them, so it is no page and covers nothing there.
public enum BarGroup {
    /// A top bar's items end within this share of the screen's height from its top, a large title and a search field included.
    static let topShare = 0.25
    /// A bottom bar's items start within this share of the screen's height from its bottom, a toolbar over a tab bar included.
    static let bottomShare = 0.2
    /// An upright bar's items lie within this share of the screen's width from one side, as a foldable iPhone's Back and tab bar do.
    static let railShare = 0.2
    /// Bars stand upright only on a screen with sides this close, as a foldable's: an ordinary iPhone's are 1.78 times apart or more.
    static let railAspect = 1.6

    /// The bands of the screen the group draws: from its top edge to the bottom of its top items, from the top of its bottom items to its bottom edge, and the full height of the side its upright bars stand on; nil when `node` is not such a group. Android's drawing order already says what such a view covers, and its background may be opaque, so only iOS has them; a page with only a title and a button is shaped the same, so only a group named or typed as a toolbar is one.
    public static func strips(of node: UINode, viewport: UIFrame) -> [UIFrame]? {
        let node = unwrapped(node, viewport: viewport)
        guard !node.isAndroidNode, isToolbar(node), !node.role.isActionable, !node.role.isTextInput, !excludedRoles.contains(node.role), !node.children.isEmpty,
              let frame = node.frame, frame.encloses(viewport, tolerance: ScreenStack.tolerance),
              !FlatTree.overlayTypes.contains(where: { node.native.typeName?.lowercased().contains($0) == true }) else { return nil }
        let top = viewport.y, bottom = viewport.y + viewport.height, left = viewport.x, right = viewport.x + viewport.width
        let topLimit = top + viewport.height * topShare, bottomLimit = bottom - viewport.height * bottomShare
        let rail = standsBarsUpright(viewport) ? viewport.width * railShare : nil
        var topEdge: Double?, bottomEdge: Double?, leftEdge: Double?, rightEdge: Double?
        var holdsItem = false
        // Each item with the upright bar it is inside: its lower tabs are that bar's, though they end near the bottom.
        var pending = node.children.map { (item: $0, upright: UIFrame?.none) }
        while let next = pending.popLast() {
            var upright = next.upright
            if let drawn = next.item.frame?.intersection(viewport), !isWrapper(next.item, drawn: drawn, viewport: viewport) {
                if upright?.encloses(drawn, tolerance: 0) != true {
                    upright = nil
                    if drawn.y + drawn.height <= topLimit {
                        topEdge = max(topEdge ?? top, drawn.y + drawn.height)
                    } else if drawn.y >= bottomLimit {
                        bottomEdge = min(bottomEdge ?? bottom, drawn.y)
                    } else if let rail, drawn.x + drawn.width <= left + rail {
                        leftEdge = max(leftEdge ?? left, drawn.x + drawn.width)
                        upright = drawn
                    } else if let rail, drawn.x >= right - rail {
                        rightEdge = min(rightEdge ?? right, drawn.x)
                        upright = drawn
                    } else {
                        return nil
                    }
                }
                holdsItem = holdsItem || next.item.isTelling || rail != nil && next.item.normalizedID != nil
            }
            pending.append(contentsOf: next.item.children.map { (item: $0, upright: upright) })
        }
        guard holdsItem, leftEdge == nil || rightEdge == nil else { return nil }
        return [
            topEdge.map { UIFrame(x: left, y: top, width: viewport.width, height: $0 - top) },
            bottomEdge.map { UIFrame(x: left, y: $0, width: viewport.width, height: bottom - $0) },
            leftEdge.map { UIFrame(x: left, y: top, width: $0 - left, height: viewport.height) },
            rightEdge.map { UIFrame(x: $0, y: top, width: right - $0, height: viewport.height) },
        ].compactMap { $0 }
    }

    /// True when `node` is a bar group.
    public static func isBarGroup(_ node: UINode, viewport: UIFrame) -> Bool {
        strips(of: node, viewport: viewport) != nil
    }

    /// True when `node` is a toolbar group over the whole screen with nothing in it, as a foldable turned on its side lists for a bar with no items: it draws nothing.
    static func isEmpty(_ node: UINode, viewport: UIFrame) -> Bool {
        !node.isAndroidNode && isToolbar(node) && [.group, .other].contains(node.role) && !node.isActionable
            && node.frame?.encloses(viewport, tolerance: ScreenStack.tolerance) == true
            && !node.children.contains { $0.contains { $0.isTelling || $0.normalizedID != nil } }
    }

    /// True when `node` is a bar group on a screen near enough to square to list each bar's group apart, in an order that is not how they are drawn.
    static func isListedApart(_ node: UINode, viewport: UIFrame) -> Bool {
        standsBarsUpright(viewport) && isBarGroup(node, viewport: viewport)
    }

    /// The one of `alike`, elements a hit-test answers for in the same words, that a hit at `point` is judged by. A foldable lists a `Toolbar` group over the whole screen for each of its bars, so the one drawing a bar there comes first, then one that is a page: a gap in one group never clears what another draws.
    static func answering(among alike: [UINode], at point: UIPoint, viewport: UIFrame) -> UINode? {
        guard alike.count > 1, alike.contains(where: isToolbar) else { return alike.first }
        let groups = alike.map { (node: $0, strips: strips(of: $0, viewport: viewport)) }
        guard let gap = groups.first(where: { $0.strips != nil }) else { return alike.first }
        return (groups.first { $0.strips?.contains { $0.contains(point) } == true }
            ?? groups.first { $0.strips == nil && $0.node.children.contains { $0.contains(where: \.isTelling) } }
            ?? gap).node
    }

    /// True on a screen near enough to square that iOS may stand its bars upright along one side.
    static func standsBarsUpright(_ viewport: UIFrame) -> Bool {
        let short = min(viewport.width, viewport.height)
        return short > 0 && max(viewport.width, viewport.height) <= short * railAspect
    }

    /// True when `frame` runs from one side of the screen to an upright bar's place on the other, as a screen beside one does; a card with a margin on both sides does not.
    static func leavesOneRail(_ frame: UIFrame, in viewport: UIFrame) -> Bool {
        let before = frame.x - viewport.x, after = viewport.x + viewport.width - frame.x - frame.width
        return standsBarsUpright(viewport) && min(before, after) <= ScreenStack.tolerance && max(before, after) <= viewport.width * railShare
    }

    /// The part of the screen between the upright bars of `nodes`; all of it when none stands upright.
    static func betweenRails(of nodes: [UINode], viewport: UIFrame) -> UIFrame {
        guard standsBarsUpright(viewport) else { return viewport }
        let rails = nodes.flatMap { strips(of: $0, viewport: viewport) ?? [] }.filter { $0.width < viewport.width }
        let left = rails.filter { $0.x <= viewport.x }.map { $0.x + $0.width }.max() ?? viewport.x
        let right = rails.filter { $0.x > viewport.x }.map(\.x).min() ?? viewport.x + viewport.width
        return UIFrame(x: left, y: viewport.y, width: max(right - left, 0), height: viewport.height)
    }

    /// The toolbar group inside `node` when unnamed layers holding one thing each wrap it, as SwiftUI lists a foldable's tab bar; else `node`. A layer with anything beside the group, even an empty view, may be a page with a backdrop.
    private static func unwrapped(_ node: UINode, viewport: UIFrame) -> UINode {
        guard standsBarsUpright(viewport) else { return node }
        var inner = node
        while !isToolbar(inner), inner.children.count == 1, KeyboardHide.isPassThrough(inner), inner.frame?.encloses(viewport, tolerance: ScreenStack.tolerance) == true {
            inner = inner.children[0]
        }
        return isToolbar(inner) ? inner : node
    }

    private static func isToolbar(_ node: UINode) -> Bool {
        [node.label, node.id, node.native.typeName].contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("toolbar") == .orderedSame }
    }

    /// An unlabelled, unpressable view the size of the screen holding other views, as SwiftUI nests around a toolbar's items: what it holds is judged, not its frame; an empty one may be a backdrop.
    private static func isWrapper(_ node: UINode, drawn: UIFrame, viewport: UIFrame) -> Bool {
        !node.isTelling && !node.children.isEmpty && !excludedRoles.contains(node.role) && drawn.width * drawn.height >= 0.8 * viewport.width * viewport.height
    }

    private static let excludedRoles: Set<UIRole> = [.application, .window, .scrollView, .list, .keyboard]
}
