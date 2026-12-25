import Foundation

/// An alert the app itself has up, which takes every touch in its window, on its card and beside it, until a button closes it.
///
/// Read only on a screen near enough to square to be a foldable's: unfolded, the simulator's hit-test cannot see the card at all, and folded it answers beside the card with an unnamed layer. On an ordinary iPhone the hit-test finds the card.
enum AlertCard {
    /// How the simulator and the iPhone runner type an alert or an action sheet; a page presented as a sheet is a plain group.
    static let types: Set<String> = ["Sheet", "Alert"]

    /// The index of the topmost alert in `tree`, one with a button that leaves some of the screen showing.
    static func index(in tree: TreeIndex, viewport: UIFrame) -> Int? {
        guard BarGroup.standsBarsUpright(viewport) else { return nil }
        return tree.nodes.indices.last { index in
            let node = tree.nodes[index]
            guard !node.isAndroidNode, let type = node.native.typeName, types.contains(type), let shown = node.frame?.intersection(viewport),
                  !CoverJudge.spans(shown, viewport) else { return false }
            return node.contains { $0.role == .button }
        }
    }

    /// Whether the alert at `alert` keeps touches from `node`: anything else in its window. A keyboard, a LogBox toast or a prompt has a window of its own.
    static func blocks(_ node: UINode, alert: Int, in tree: TreeIndex) -> Bool {
        guard let index = tree.firstIndex(of: node), !tree.subtree(alert).contains(index), !tree.subtree(index).contains(alert) else { return false }
        return window(of: index, in: tree) == window(of: alert, in: tree)
    }

    private static func window(of index: Int, in tree: TreeIndex) -> [Int] {
        Array(tree.indexPath(to: index).prefix(2))
    }
}
