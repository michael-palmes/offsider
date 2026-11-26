import Foundation

/// What a target draws or wraps that the tree lists beside it rather than inside it, as an iOS simulator lists a card's text: never a cover of the target.
public enum OwnContent {
    /// A plain node this wide a share of the target is laid out by it; a badge placed over it is narrower.
    static let fillShare = 0.8

    /// `node` is `target`'s own: on a simulator, labelled content inside its frame, as wide as it and named in its label when it has one; or a control (never a field) wrapping a field or content in its own frame; on its page either way.
    public static func isOwn(_ node: UINode, of target: UINode, in tree: TreeIndex, stack: ScreenStack) -> Bool {
        guard !node.isSameElement(as: target), let frame = node.frame, let mine = target.frame, frame.width > 0, frame.height > 0,
              !node.contains(where: { $0.isSameElement(as: target) }), !target.contains(where: { $0.isSameElement(as: node) }) else { return false }
        if node.role.isActionable || node.role.isTextInput {
            // A scrim spans the screen; a wrapper is the size of what it wraps.
            let screen = tree.roots.first?.frame
            guard node.role.isActionable, !node.role.isTextInput, !target.role.isActionable || target.role.isTextInput, frame.isWithinTolerance(of: mine),
                  screen.map({ frame.width * frame.height < 0.5 * $0.width * $0.height }) ?? true,
                  !node.children.contains(where: { $0.contains { $0.role.isActionable || $0.role.isTextInput } }) else { return false }
        } else {
            // Android nests a view's own text and orders the rest by drawing, so only a simulator's flat listing needs this.
            guard !node.isAndroidNode, node.normalizedLabel != nil, !node.contains(where: { $0.role.isActionable || $0.role.isTextInput }),
                  mine.encloses(frame, tolerance: TransitionGuard.frameTolerance), frame.width >= fillShare * mine.width else { return false }
            if let label = target.normalizedLabel {
                guard let theirs = node.normalizedLabel, SelectorText.folded(label, contains: theirs) else { return false }
            }
        }
        return onSamePage(node, target, in: tree, stack: stack)
    }

    /// Both lie beneath no page, or on the same one.
    static func onSamePage(_ node: UINode, _ target: UINode, in tree: TreeIndex, stack: ScreenStack) -> Bool {
        guard let mine = tree.firstIndex(of: target), let theirs = tree.firstIndex(of: node) else { return false }
        guard stack.isBeneath(index: mine) == stack.isBeneath(index: theirs) else { return false }
        return stack.page(holding: mine)?.index == stack.page(holding: theirs)?.index && stack.page(over: mine)?.index == stack.page(over: theirs)?.index
    }
}

extension UINode {
    /// An Android view that draws nothing a person reads: a leaf with no text of its own, no image and no field, such as a touch area named only for accessibility.
    public var drawsNothing: Bool {
        guard case .android(let attributes) = native, children.isEmpty, attributes.text?.isEmpty != false,
              ![.image, .textField, .secureTextField, .keyboard, .slider, .switch, .checkbox, .radioButton].contains(role) else { return false }
        // React Native names a view by its role, so an empty `Pressable` reads as a `Button` with no text, which a real one always draws.
        return attributes.className.map { ["android.view.View", "android.view.ViewGroup", "android.widget.Button"].contains($0) || $0.hasPrefix("com.facebook.react.views.view.") } ?? false
    }

    /// An Android view that draws text, as a `TextView` does.
    public var drawsText: Bool {
        guard case .android(let attributes) = native else { return false }
        return attributes.text?.contains(where: { !$0.isWhitespace }) == true
    }
}
