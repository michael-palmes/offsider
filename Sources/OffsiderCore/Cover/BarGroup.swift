import Foundation

/// A toolbar group over the whole screen holding only bar items along its top and bottom edges, as SwiftUI's `Toolbar` group around a navigation bar and a tab bar: it draws those bars and nothing between them, so it is no page and covers nothing there.
public enum BarGroup {
    /// A top bar's items end within this share of the screen's height from its top, a large title and a search field included.
    static let topShare = 0.25
    /// A bottom bar's items start within this share of the screen's height from its bottom, a toolbar over a tab bar included.
    static let bottomShare = 0.2

    /// The bands across the screen the group draws: from its top edge to the bottom of its top items, and from the top of its bottom items to its bottom edge; nil when `node` is not such a group. Android's drawing order already says what such a view covers, and its background may be opaque, so only iOS has them; a page with only a title and a button is shaped the same, so only a group named or typed as a toolbar is one.
    public static func strips(of node: UINode, viewport: UIFrame) -> [UIFrame]? {
        guard !node.isAndroidNode, isToolbar(node), !node.role.isActionable, !node.role.isTextInput, !excludedRoles.contains(node.role), !node.children.isEmpty,
              let frame = node.frame, frame.encloses(viewport, tolerance: ScreenStack.tolerance),
              !FlatTree.overlayTypes.contains(where: { node.native.typeName?.lowercased().contains($0) == true }) else { return nil }
        let top = viewport.y, bottom = viewport.y + viewport.height
        let topLimit = top + viewport.height * topShare, bottomLimit = bottom - viewport.height * bottomShare
        var topEdge: Double?, bottomEdge: Double?
        var holdsItem = false
        var pending = node.children
        while let item = pending.popLast() {
            pending.append(contentsOf: item.children)
            guard let drawn = item.frame?.intersection(viewport), !isWrapper(item, drawn: drawn, viewport: viewport) else { continue }
            if drawn.y + drawn.height <= topLimit {
                topEdge = max(topEdge ?? top, drawn.y + drawn.height)
            } else if drawn.y >= bottomLimit {
                bottomEdge = min(bottomEdge ?? bottom, drawn.y)
            } else {
                return nil
            }
            holdsItem = holdsItem || item.isTelling
        }
        guard holdsItem else { return nil }
        return [
            topEdge.map { UIFrame(x: viewport.x, y: top, width: viewport.width, height: $0 - top) },
            bottomEdge.map { UIFrame(x: viewport.x, y: $0, width: viewport.width, height: bottom - $0) },
        ].compactMap { $0 }
    }

    /// True when `node` is a bar group.
    public static func isBarGroup(_ node: UINode, viewport: UIFrame) -> Bool {
        strips(of: node, viewport: viewport) != nil
    }

    /// True when `node` draws at `point`: inside one of its bars for a bar group, else anywhere in its frame.
    public static func draws(_ node: UINode, at point: UIPoint, viewport: UIFrame) -> Bool {
        guard let strips = strips(of: node, viewport: viewport) else { return node.frame?.contains(point) == true }
        return strips.contains { $0.contains(point) }
    }

    private static func isToolbar(_ node: UINode) -> Bool {
        [node.label, node.id, node.native.typeName].contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("toolbar") == .orderedSame }
    }

    /// An unlabelled, unpressable view the size of the screen, as SwiftUI nests around a toolbar's items: what it holds is judged, not its frame.
    private static func isWrapper(_ node: UINode, drawn: UIFrame, viewport: UIFrame) -> Bool {
        !node.isTelling && !excludedRoles.contains(node.role) && drawn.width * drawn.height >= 0.8 * viewport.width * viewport.height
    }

    private static let excludedRoles: Set<UIRole> = [.application, .window, .scrollView, .list, .keyboard]
}
