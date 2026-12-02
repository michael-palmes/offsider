import Foundation

extension UITree {
    /// The deepest node whose frame contains `point`, through the topmost sibling at each level; nil outside every root.
    public func deepestNode(at point: UIPoint) -> UINode? {
        hitChain(at: point).last
    }

    /// The nodes from a root down to `deepestNode(at:)`; empty outside every root.
    public func hitChain(at point: UIPoint) -> [UINode] {
        Self.hitChain(in: roots, at: point)
    }

    /// `hitChain(at:)` over `roots`, taking roots and siblings top first and skipping nodes Android hides from the user.
    public static func hitChain(in roots: [UINode], at point: UIPoint) -> [UINode] {
        nodes(along: hitPath(in: roots, at: point), in: roots)
    }

    /// `hitChain(in:at:)` as child indexes, the first picking the root; empty outside every root. A node at a path in `skipping` counts as gone, with all it holds.
    static func hitPath(in roots: [UINode], at point: UIPoint, skipping: Set<[Int]> = []) -> [Int] {
        var path: [Int] = []
        for index in topFirstRootIndexes(roots) {
            path.append(index)
            if hitPath(from: roots[index], at: point, parentHidden: true, skipping: skipping, path: &path) {
                return path
            }
            path.removeLast()
        }
        return []
    }

    /// `hitPath(in:at:skipping:)` over a tree already indexed, passing by each branch none of whose frames holds the point.
    static func hitPath(in tree: TreeIndex, at point: UIPoint, skipping: Set<[Int]> = []) -> [Int] {
        var path: [Int] = []
        for index in topFirstRootIndexes(tree.roots) {
            path.append(index)
            if hitPath(at: tree.index(at: [index]), in: tree, point: point, parentHidden: true, skipping: skipping, path: &path) {
                return path
            }
            path.removeLast()
        }
        return []
    }

    private static func hitPath(at index: Int, in tree: TreeIndex, point: UIPoint, parentHidden: Bool, skipping: Set<[Int]>, path: inout [Int]) -> Bool {
        if !skipping.isEmpty, skipping.contains(path) {
            return false
        }
        let node = tree.nodes[index]
        let hidden = node.visibleToUser == false
        if hidden, !parentHidden {
            return false
        }
        guard tree.mayHold(point, at: index) else { return false }
        if clipsAway(point, at: node) { return false }
        let children = tree.children(of: index)
        for position in topFirstIndexes(node.children) {
            path.append(position)
            if hitPath(at: children[position], in: tree, point: point, parentHidden: hidden, skipping: skipping, path: &path) {
                return true
            }
            path.removeLast()
        }
        guard let frame = node.frame, frame.contains(point) else {
            return false
        }
        return true
    }

    /// The nodes from a root down to the one `path` leads to, both included.
    public static func nodes(along path: [Int], in roots: [UINode]) -> [UINode] {
        guard let first = path.first else { return [] }
        var chain = [roots[first]]
        for index in path.dropFirst() {
            chain.append(chain[chain.count - 1].children[index])
        }
        return chain
    }

    /// The pre-order index, as `flattened()` lists them, of the node `path` leads to.
    static func preorderIndex(of path: [Int], in roots: [UINode]) -> Int {
        func count(_ node: UINode) -> Int {
            node.children.reduce(1) { $0 + count($1) }
        }
        guard let first = path.first else { return 0 }
        var index = roots[..<first].reduce(0) { $0 + count($1) }
        var node = roots[first]
        for child in path.dropFirst() {
            index += node.children[..<child].reduce(1) { $0 + count($1) }
            node = node.children[child]
        }
        return index
    }

    /// Siblings top first: by Android drawing order when every sibling has one, else the last listed first.
    public static func topFirst(_ siblings: [UINode]) -> [UINode] {
        topFirstIndexes(siblings).map { siblings[$0] }
    }

    private static func topFirstIndexes(_ siblings: [UINode]) -> [Int] {
        guard siblings.count > 1, let orders = drawingOrders(of: siblings) else {
            return Array(siblings.indices.reversed())
        }
        return siblings.indices.sorted { orders[$0] != orders[$1] ? orders[$0] > orders[$1] : $0 > $1 }
    }

    /// Roots top first: by window layer when every root has one, else the last listed first.
    private static func topFirstRootIndexes(_ roots: [UINode]) -> [Int] {
        let layers = roots.compactMap(\.windowLayer)
        guard roots.count > 1, layers.count == roots.count else {
            return Array(roots.indices.reversed())
        }
        return roots.indices.sorted { layers[$0] != layers[$1] ? layers[$0] > layers[$1] : $0 > $1 }
    }

    /// Each sibling's Android drawing order, or nil when any lacks one.
    static func drawingOrders(of siblings: [UINode]) -> [Int]? {
        let orders = siblings.compactMap(\.drawingOrder)
        return orders.count == siblings.count ? orders : nil
    }

    /// Whether `upper` is drawn over `lower` (a descendant over its ancestor), and whether more than tree order decided; nil when either is missing.
    public static func zOrder(of upper: UINode, over lower: UINode, in roots: [UINode]) -> (isAbove: Bool, byDrawingOrder: Bool)? {
        guard let upperPath = indexPath(to: upper, in: roots), let lowerPath = indexPath(to: lower, in: roots) else {
            return nil
        }
        return zOrder(upperPath, over: lowerPath, in: roots)
    }

    /// `zOrder(of:over:in:)` over a tree already indexed.
    public static func zOrder(of upper: UINode, over lower: UINode, in tree: TreeIndex) -> (isAbove: Bool, byDrawingOrder: Bool)? {
        guard let upper = tree.firstIndex(of: upper), let lower = tree.firstIndex(of: lower) else {
            return nil
        }
        return zOrder(at: upper, over: lower, in: tree)
    }

    /// `zOrder(of:over:in:)` for the nodes at two pre-order indexes.
    public static func zOrder(at upper: Int, over lower: Int, in tree: TreeIndex) -> (isAbove: Bool, byDrawingOrder: Bool) {
        zOrder(tree.indexPath(to: upper), over: tree.indexPath(to: lower), in: tree.roots)
    }

    private static func zOrder(_ upperPath: [Int], over lowerPath: [Int], in roots: [UINode]) -> (isAbove: Bool, byDrawingOrder: Bool) {
        guard upperPath[0] == lowerPath[0] else {
            let layers = roots.compactMap(\.windowLayer)
            if layers.count == roots.count, layers[upperPath[0]] != layers[lowerPath[0]] {
                return (layers[upperPath[0]] > layers[lowerPath[0]], true)
            }
            return (upperPath[0] > lowerPath[0], false)
        }
        var parent = roots[upperPath[0]]
        var depth = 1
        while depth < upperPath.count, depth < lowerPath.count, upperPath[depth] == lowerPath[depth] {
            parent = parent.children[upperPath[depth]]
            depth += 1
        }
        guard depth < upperPath.count, depth < lowerPath.count else {
            return (upperPath.count > lowerPath.count, true)
        }
        let upperIndex = upperPath[depth], lowerIndex = lowerPath[depth]
        if let orders = drawingOrders(of: parent.children), orders[upperIndex] != orders[lowerIndex] {
            return (orders[upperIndex] > orders[lowerIndex], true)
        }
        return (upperIndex > lowerIndex, false)
    }

    /// Child indexes from `roots` down to `node`, the first picking the root; nil when it is not there.
    public static func indexPath(to node: UINode, in roots: [UINode]) -> [Int]? {
        for (index, root) in roots.enumerated() {
            if let path = indexPath(to: node, from: root) {
                return [index] + path
            }
        }
        return nil
    }

    private static func indexPath(to node: UINode, from current: UINode) -> [Int]? {
        if current.isSameElement(as: node) {
            return []
        }
        for (index, child) in current.children.enumerated() {
            if let path = indexPath(to: node, from: child) {
                return [index] + path
            }
        }
        return nil
    }

    /// An Android scroll view shows what it holds only inside its frame, so a row scrolled past an edge takes no touch beyond it.
    private static func clipsAway(_ point: UIPoint, at node: UINode) -> Bool {
        guard node.isAndroidNode, [.scrollView, .list].contains(node.role), let frame = node.frame, frame.width > 0, frame.height > 0 else { return false }
        return !frame.contains(point)
    }

    /// A node Android hides from the user takes no touch, unless its parent or window is hidden too, as a whole app is behind a floating keyboard.
    private static func hitPath(from node: UINode, at point: UIPoint, parentHidden: Bool, skipping: Set<[Int]>, path: inout [Int]) -> Bool {
        if !skipping.isEmpty, skipping.contains(path) {
            return false
        }
        let hidden = node.visibleToUser == false
        if hidden, !parentHidden {
            return false
        }
        if clipsAway(point, at: node) { return false }
        for index in topFirstIndexes(node.children) {
            path.append(index)
            if hitPath(from: node.children[index], at: point, parentHidden: hidden, skipping: skipping, path: &path) {
                return true
            }
            path.removeLast()
        }
        guard let frame = node.frame, frame.contains(point) else {
            return false
        }
        return true
    }
}

extension UINode {
    /// Compares every field but the children, so a copy of a node still identifies it in its tree.
    public func isSameElement(as other: UINode) -> Bool {
        role == other.role
            && id == other.id
            && label == other.label
            && value == other.value
            && frame == other.frame
            && enabled == other.enabled
            && state == other.state
            && native == other.native
    }

    /// Android's z-order among the node's siblings; nil on iOS or when the dump gave none.
    public var drawingOrder: Int? {
        if case .android(let attributes) = native { return attributes.drawingOrder }
        return nil
    }

    /// The window layer on an Android window's root; nil elsewhere.
    public var windowLayer: Int? {
        if case .android(let attributes) = native { return attributes.windowLayer }
        return nil
    }

    /// Android's visible-to-user flag; nil on iOS.
    public var visibleToUser: Bool? {
        if case .android(let attributes) = native { return attributes.visibleToUser }
        return nil
    }
}
