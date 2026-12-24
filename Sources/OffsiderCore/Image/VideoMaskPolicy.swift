import Foundation

/// Whether `record-video` or `stream-video` may run: tree masks cannot be proven on every frame, so video refuses them.
public enum VideoMaskPolicy {
    public enum Decision: Equatable, Sendable {
        /// Record; `warning` goes to stderr.
        case record(warning: String?)
        /// Record only once one tree read shows no password field on screen; else `video_unmasked`.
        case checkSecureField
        /// `video_unmasked`: masks are in force that video cannot apply.
        case refuse(String)
        /// Exit 64: the flags contradict each other.
        case usage(String)
    }

    /// `treeFlags` are the tree-mask options given, such as `--mask-secure`; `run` is the active run's masks;
    /// `secureByDefault` is false only when `OFFSIDER_MASK_SECURE` turns password masking off.
    public static func decide(command: String, treeFlags: [String], run: RunMasks?, secureByDefault: Bool, unmasked: Bool) -> Decision {
        let flags = list(treeFlags)
        if !treeFlags.isEmpty {
            if unmasked {
                return .usage("--unmasked records without the masks \(flags) \(treeFlags.count == 1 ? "asks" : "ask") for; drop one or the other.")
            }
            return .refuse(
                "\(command) cannot apply \(flags): video cannot be masked reliably frame by frame. "
                    + "For masked evidence use `screenshot` with the same flags, or screenshot steps in a batch; "
                    + "to record anyway, drop \(treeFlags.count == 1 ? "it" : "them") and pass --unmasked."
            )
        }
        // A run's password mask is honoured by the check below; its other masks cannot be.
        let others = run.map { RunMasks(secure: false, emails: $0.emails, ids: $0.ids) }
        let checksSecure = secureByDefault || run?.secure == true
        if unmasked {
            var ambient: [String] = []
            if let run, !run.isEmpty { ambient.append("the evidence run masks \(run.summary)") }
            if checksSecure, run?.secure != true { ambient.append("password fields are masked by default") }
            let because = ambient.isEmpty ? "" : " (\(list(ambient)))"
            return .record(warning: "--unmasked: nothing in this video is masked by the accessibility tree\(because).")
        }
        if let others, !others.isEmpty {
            return .refuse(
                "\(command) will not run while the evidence run masks \(others.summary): video cannot be masked reliably frame by frame. "
                    + "For masked evidence use `screenshot`, which applies those masks, or screenshot steps in a batch; "
                    + "start the run with --no-mask-emails and without --mask-id to allow video, or pass --unmasked to record anyway."
            )
        }
        return checksSecure ? .checkSecureField : .record(warning: nil)
    }

    /// True when the tree shows a password field, or one `revealed` says a toggle turned into plain text: one inside the screen, or one with no frame or no screen to place it on.
    public static func showsSecureField(_ tree: UITree, revealed: RevealedSecrets? = nil) -> Bool {
        let viewport = tree.viewport
        return tree.roots.contains { root in
            root.flattened().contains { node in
                guard node.isSecure || revealed?.matches(node) == true else { return false }
                guard let viewport, let frame = node.frame else { return true }
                return frame.isVisible(in: viewport)
            }
        }
    }

    /// True when the tree shows keyboard text beside the keys, an iOS keyboard's bar, a keyboard it could not read, or Android's copy preview.
    public static func showsKeyboardText(_ tree: UITree) -> Bool {
        keyboardTextRefusal(command: "", in: tree) != nil
    }

    /// The refusal for what the tree shows: keyboard text first, then the copy preview; nil when neither shows.
    public static func keyboardTextRefusal(command: String, in tree: UITree) -> String? {
        let viewport = tree.viewport
        let hidden = KeyboardText.hiddenElements(in: tree.roots).contains { node in
            guard let viewport, let frame = node.frame else { return true }
            return frame.isVisible(in: viewport)
        }
        let bar = KeyboardBar.placement(in: tree)
        if bar.unplaced {
            return "\(command) will not start while a keyboard is up and its suggestions cannot be placed: video cannot be masked reliably frame by frame. "
                + "Close the keyboard first (`offsider keyboard hide`), use `screenshot`, which paints a band over them, or pass --unmasked to record anyway."
        }
        if hidden || !bar.isEmpty || !KeyboardText.unreadWindows(in: tree).isEmpty {
            return "\(command) will not start while the keyboard shows suggestions or the clipboard: video cannot be masked reliably frame by frame. "
                + "Close the keyboard first, use `screenshot`, which masks it, or pass --unmasked to record anyway."
        }
        if KeyboardStrip.holdsUnnamed(in: tree) {
            return "\(command) will not start while something beside the keyboard's keys has no name to read: it may be a saved email or password, and video cannot be masked reliably frame by frame. "
                + "Close the keyboard first (`offsider keyboard hide`), use `screenshot`, which paints over it, or pass --unmasked to record anyway."
        }
        guard !CopyPreview.frames(in: tree).isEmpty else { return nil }
        return "\(command) will not start while Android's copy preview shows what was just copied: video cannot be masked reliably frame by frame. "
            + "Wait a few seconds for it to close, use `screenshot`, which masks it, or pass --unmasked to record anyway."
    }

    /// The refusal when a password field is on screen.
    public static func secureFieldRefusal(command: String) -> String {
        "\(command) will not start while a password field is on screen: video cannot be masked reliably frame by frame. "
            + "Leave that screen first, use `screenshot`, which masks it, or pass --unmasked to record anyway."
    }

    /// The refusal when the tree read that checks for a password field fails.
    public static func unreadableRefusal(command: String, error: String) -> String {
        "\(command) could not read the accessibility tree to check for a password field (\(error)), so nothing was recorded. "
            + "Retry, or pass --unmasked to record anyway."
    }

    /// `a`, `a and b`, `a, b and c`.
    static func list(_ items: [String]) -> String {
        guard let last = items.last else { return "" }
        return items.count == 1 ? last : items.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// Admits a `--mask-region` frame only when the screen had the first frame's orientation before and after its capture, and the frame has its size.
public struct VideoFrameGate: Equatable, Sendable {
    public let orientation: DeviceOrientation
    public let width: Int
    public let height: Int
    /// The read after the previous capture, which is this capture's read before.
    private var previous: DeviceOrientation?

    public init(orientation: DeviceOrientation, width: Int, height: Int) {
        self.orientation = orientation
        self.width = width
        self.height = height
        self.previous = orientation
    }

    /// `after` is the orientation read after this frame's capture; nil when it could not be read, which never proves a frame.
    public mutating func admits(width: Int, height: Int, after: DeviceOrientation?) -> Bool {
        defer { previous = after }
        return previous == orientation && after == orientation && width == self.width && height == self.height
    }
}

/// What `record-video --json` prints when the recording ends.
public struct VideoRecordingReport: Equatable, Sendable {
    public var path: String
    public var frames: Int
    public var heldFrames: Int
    /// From the first frame to the last, as they were taken.
    public var seconds: Double
    /// Rectangles painted on every frame; zero without `--mask-region`.
    public var regions: Int
    public var unmasked: Bool
    /// The default limit ended it, not a stop or `--duration`.
    public var reachedLimit: Bool

    public init(path: String, frames: Int, heldFrames: Int, seconds: Double, regions: Int, unmasked: Bool, reachedLimit: Bool = false) {
        self.path = path
        self.frames = frames
        self.heldFrames = heldFrames
        self.seconds = seconds
        self.regions = regions
        self.unmasked = unmasked
        self.reachedLimit = reachedLimit
    }

    /// The rate the frames were taken at; nil with fewer than two frames.
    public static func framesPerSecond(frames: Int, seconds: Double) -> Double? {
        frames > 1 && seconds > 0 ? Double(frames - 1) / seconds : nil
    }

    private static func tenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    public func jsonLine() -> String {
        let maskedBy: [(String, OrderedJSON)] = regions > 0 ? [(MaskKind.region.rawValue, .integer(regions))] : []
        return OrderedJSON.object([
            ("version", .integer(1)),
            ("path", .string(path)),
            ("frames", .integer(frames)),
            ("heldFrames", .integer(heldFrames)),
            ("seconds", .number(Self.tenths(seconds))),
            ("fps", .optional(Self.framesPerSecond(frames: frames, seconds: seconds).map(Self.tenths), OrderedJSON.number)),
            ("maskedBy", .object(maskedBy)),
            ("unmasked", .bool(unmasked)),
            ("reachedLimit", .bool(reachedLimit)),
        ]).rendered(compact: true)
    }
}
