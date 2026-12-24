import Foundation

/// A system prompt that offers to save the password after a sign-in, or a saved one before it. Offsider only ever declines it, and only where no person's saved passwords are at stake.
public struct SavePrompt: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Offers to save the password just typed.
        case save
        /// Offers a saved password before typing, as Android's autofill sheet does over a sign-in form.
        case fill
    }

    /// False for a system window Offsider could not tell to be a password prompt.
    public var savesPassword: Bool
    public var kind: Kind = .save
    /// The prompt's own title, such as `Save Password?`; nil when nothing on it could be read.
    public var title: String?
    /// The decline control's label, such as `Not Now`; nil when none was found.
    public var declineLabel: String?
    /// The middle of the decline control; nil when none was found.
    public var decline: UIPoint?
    public var declineFrame: UIFrame?

    public init(savesPassword: Bool = true, title: String?, declineLabel: String? = nil, decline: UIPoint? = nil, declineFrame: UIFrame? = nil) {
        self.savesPassword = savesPassword
        self.title = title
        self.declineLabel = declineLabel
        self.decline = decline
        self.declineFrame = declineFrame
    }

    /// `the "Save Password?" prompt`, for a sentence.
    public var summary: String {
        if kind == .fill {
            return title.map { "the \(TerminalText.quoted(SelectorText.truncated($0))) sheet" } ?? (savesPassword ? "the saved-password sheet" : "a Google Play services sheet")
        }
        if let title { return "the \(TerminalText.quoted(SelectorText.truncated(title))) prompt" }
        return savesPassword ? "the system's save-password prompt" : "a system prompt"
    }

    /// The request for the person holding the device.
    public var ask: String {
        if kind == .fill {
            return declineLabel.map { "Can you tap \($0) on \(summary) on \(PersonAsk.devicePlaceholder)?" } ?? "Can you close \(summary) on \(PersonAsk.devicePlaceholder)?"
        }
        return savesPassword
            ? "Can you tap \(declineLabel ?? "Not Now") on \(summary) on \(PersonAsk.devicePlaceholder)?"
            : "Can you answer \(summary) on \(PersonAsk.devicePlaceholder)?"
    }
}

/// What `login` did about a save-password prompt after submit.
public enum SavePromptOutcome: String, Equatable, Sendable {
    /// Offsider tapped the prompt's decline control and the prompt went.
    case declined
    /// A person closed it while `login` watched.
    case closed
    /// Still up when `login` ended.
    case open
}

/// Finds a save-password prompt and its decline control. Nothing here names a Save, Update or Allow control.
public enum SavePrompts {
    /// The labels `login` taps: each closes the prompt and changes nothing that lasts; only `alert deny` also takes Android's own Never.
    static let declineLabels: Set<String> = ["not now", "no thanks"]
    static let lastingDeclineLabels: Set<String> = ["never"]
    static let iosTitles: Set<String> = ["save password?", "update password?"]
    static let androidDeclineID = "android:id/autofill_save_no"
    static let androidSaveID = "android:id/autofill_save_yes"
    static let androidTitleID = "android:id/autofill_save_title"

    /// True for the title iOS gives its own prompt.
    public static func isIOSTitle(_ title: String?) -> Bool {
        title.map { iosTitles.contains(plain($0)) } ?? false
    }

    public static func isLasting(_ label: String) -> Bool {
        lastingDeclineLabels.contains(plain(label))
    }

    /// True for a button whose whole label is a decline.
    public static func isDecline(_ node: UINode) -> Bool {
        node.role == .button && node.enabled != false && node.normalizedLabel.map { declineLabels.contains(plain($0)) } == true
    }

    /// iOS, where the tree itself lists the prompt, as a runner's tree can; a simulator's prompt needs point reads instead.
    public static func ios(in tree: UITree) -> SavePrompt? {
        guard tree.platform == .ios else { return nil }
        let nodes = tree.roots.flatMap { $0.flattened() }
        guard let title = nodes.first(where: { ($0.role == .text || $0.role == .header) && isIOSTitle($0.normalizedLabel) })?.normalizedLabel else { return nil }
        return prompt(title: title, decline: nodes.first(where: isDecline))
    }

    /// Android, in a tree that lists every window: the system's own save dialog by its ids, or a window from another package holding a password save offer, a Save button and a decline.
    public static func android(in tree: UITree, app: String, lastingDecline: Bool = false) -> SavePrompt? {
        guard tree.platform == .android else { return nil }
        for root in tree.roots {
            let all = root.flattened()
            if all.contains(where: { resourceID(of: $0) == androidSaveID }), let no = all.first(where: { resourceID(of: $0) == androidDeclineID }) {
                let title = all.first { resourceID(of: $0) == androidTitleID }?.normalizedLabel
                return prompt(title: title, decline: declines(no, lasting: lastingDecline) ? no : nil)
            }
            // A node that names no package could be the app's own, so only another package's window counts.
            let nodes = all.filter { package(of: $0).map { $0 != app } ?? false }
            let offer = nodes.first { node in
                guard node.role == .text || node.role == .header, let text = node.normalizedLabel.map(plain) else { return false }
                return text.contains("save") && text.contains("password")
            }
            let saves = nodes.contains { $0.role == .button && $0.normalizedLabel.map { plain($0).hasPrefix("save") } == true }
            if let offer, saves, let no = nodes.first(where: isDecline) {
                return prompt(title: offer.normalizedLabel, decline: no)
            }
        }
        return nil
    }

    static let fillDialogPrefix = "android:id/autofill_dialog_"
    static let fillDeclineID = "android:id/autofill_dialog_no"
    static let fillListID = "android:id/autofill_dialog_list"
    static let systemPackages: Set<String> = ["android", "com.android.systemui"]

    /// Android's autofill sheet offering a saved password over an app's window, its header drawn by the autofill service (Google's, say): the system's own ids in a window android owns. Its decline is the system's no button; a saved login, Continue and a decline that lasts are never offered.
    /// The app beneath is a window the tree lists; or `beneath`, the one app the window manager says holds the focus under the sheet, as when the sheet takes the focus and a read walks it alone, and then the tree lists no other app.
    public static func fillDialog(in tree: UITree, beneath app: String? = nil) -> SavePrompt? {
        guard tree.platform == .android else { return nil }
        for (index, root) in tree.roots.enumerated() {
            let all = root.flattened()
            guard all.contains(where: isFillDialogNode) else { continue }
            let others = tree.roots.enumerated().filter { $0.offset != index && $0.element.role != .keyboard }
            let apps = Set(others.flatMap { $0.element.flattened().compactMap(package(of:)) }).subtracting(systemPackages)
            guard app.map({ apps.isSubset(of: [$0]) }) ?? !apps.isEmpty else { return nil }
            let no = all.first { resourceID(of: $0) == fillDeclineID && package(of: $0) == "android" }
            let decline = no.flatMap { node in node.enabled != false && node.normalizedLabel.map { !isLasting($0) } != false && node.frame != nil ? node : nil }
            let list = all.first { resourceID(of: $0) == fillListID }?.frame
            let shown = all.filter { node in
                guard node.role == .text || node.role == .header, node.normalizedLabel?.isEmpty == false, let centre = node.frame?.center else { return false }
                return list.map { !$0.contains(centre) } ?? true
            }
            let header = shown.first { $0.role == .header || resourceID(of: $0)?.hasSuffix(":id/title") == true }
            let title = (header ?? (list == nil ? nil : shown.first))?.normalizedLabel.flatMap(shownTitle)
            var prompt = SavePrompt(title: title, declineLabel: decline?.normalizedLabel, decline: decline?.frame?.center, declineFrame: decline?.frame)
            prompt.kind = .fill
            return prompt
        }
        return nil
    }

    /// One of the autofill sheet's own nodes: a system id in a window android owns.
    public static func isFillDialogNode(_ node: UINode) -> Bool {
        resourceID(of: node)?.hasPrefix(fillDialogPrefix) == true && package(of: node) == "android"
    }

    /// True while any of the autofill sheet's own nodes is on screen, whatever is beneath it.
    public static func holdsFillDialog(_ tree: UITree) -> Bool {
        tree.platform == .android && tree.roots.contains { $0.flattened().contains(where: isFillDialogNode) }
    }

    static let playServices = "com.google.android.gms"

    /// A sheet's header as output shows it, masked and redacted as a system window's title is: an autofill service may name the account.
    static func shownTitle(_ title: String) -> String? {
        UITreeContext.HiddenBranch.shown(id: nil, label: title, className: nil, frame: nil).label
    }

    /// A Google Play services window over an app's window, for naming only: Offsider never taps one it cannot tell to be the autofill sheet.
    public static func playServicesSheet(in tree: UITree) -> SavePrompt? {
        guard tree.platform == .android else { return nil }
        let owned = { (node: UINode) in package(of: node) == playServices || resourceID(of: node)?.hasPrefix(playServices + ":id/") == true }
        for (index, root) in tree.roots.enumerated() where root.role != .keyboard {
            let all = root.flattened()
            guard all.contains(where: owned) else { continue }
            let beneath = tree.roots.enumerated().contains { other in
                other.offset != index && other.element.role != .keyboard
                    && other.element.flattened().contains { package(of: $0).map { !systemPackages.contains($0) && $0 != playServices } ?? false }
            }
            guard beneath else { continue }
            let title = all.first { ($0.role == .text || $0.role == .header) && resourceID(of: $0)?.hasSuffix(":id/title") == true }?.normalizedLabel.flatMap(shownTitle)
            var prompt = SavePrompt(savesPassword: false, title: title)
            prompt.kind = .fill
            return prompt
        }
        return nil
    }

    /// Where a simulator's prompt is read for its decline control: rows below its title, each read at its left, its right and its middle, as the buttons sit side by side on a card or stacked on a sheet.
    public static func probeRows(below title: UIFrame, in viewport: UIFrame) -> [[UIPoint]] {
        let xs = [title.x + title.width * 0.15, title.x + title.width * 0.85, title.x + title.width / 2]
        let end = min(viewport.y + viewport.height - 8, title.y + title.height + probeDepth)
        return stride(from: title.y + title.height + probeStep, to: end, by: probeStep).map { y in xs.map { UIPoint(x: $0, y: y) } }
    }

    /// Less than a button's height, so no row of buttons falls between two reads.
    static let probeStep: Double = 30
    static let probeDepth: Double = 300

    private static func prompt(title: String?, decline: UINode?) -> SavePrompt {
        SavePrompt(title: title, declineLabel: decline?.normalizedLabel, decline: decline?.frame?.center, declineFrame: decline?.frame)
    }

    private static func declines(_ node: UINode, lasting: Bool = false) -> Bool {
        let labels = lasting ? declineLabels.union(lastingDeclineLabels) : declineLabels
        return node.enabled != false && node.normalizedLabel.map { labels.contains(plain($0)) } == true
    }

    private static func package(of node: UINode) -> String? {
        guard case .android(let attributes) = node.native else { return nil }
        return attributes.package
    }

    private static func resourceID(of node: UINode) -> String? {
        guard case .android(let attributes) = node.native else { return nil }
        return attributes.resourceId
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().split { $0.isWhitespace }.joined(separator: " ")
    }
}
