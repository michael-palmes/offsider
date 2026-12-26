import Foundation

/// The screen's shape now: portrait when it is at least as tall as it is wide.
public enum ScreenShape: String, Sendable {
    case portrait
    case landscape
}

/// A foldable's posture; `unknown` when the device has two displays but could not say which is active.
public enum Posture: String, CaseIterable, Sendable {
    case closed
    case halfOpened = "half-opened"
    case open
    case unknown
}

/// Which display a screen belongs to: `id` is `main`, `cover`, `inner` or `external`; `platformId` is the platform's own (the simulator screen ID, the Android display ID).
public struct ScreenDisplay: Equatable, Sendable {
    public var id: String
    public var platformId: String

    public init(id: String, platformId: String) {
        self.id = id
        self.platformId = platformId
    }

    /// The display a backend that names none is on: simulator screen 1, Android display 0.
    public static func main(on platform: DevicePlatform) -> ScreenDisplay {
        ScreenDisplay(id: DisplayRole.main.rawValue, platformId: platform == .ios ? "1" : "0")
    }
}

public struct UIScreenInfo: Equatable, Sendable {
    /// Points on iOS, dp on Android, in the current orientation.
    public var width: Double
    public var height: Double
    public var scale: Double?
    /// The coordinate orientation input and capture follow; nil when the device could not report it.
    public var rotation: OrientationCoordinateMath.Orientation?
    /// The device's anticlockwise turn from portrait in degrees, when the backend reads it directly.
    public var rotationDegrees: Int?
    /// Nil means the platform's main display.
    public var display: ScreenDisplay?
    /// Nil on a device with one display.
    public var posture: Posture?
    /// True when the capture already follows the UI (simctl's), so it is not turned; not printed.
    public var captureArrivesUpright: Bool

    public init(
        width: Double,
        height: Double,
        scale: Double? = nil,
        rotation: OrientationCoordinateMath.Orientation? = nil,
        rotationDegrees: Int? = nil,
        display: ScreenDisplay? = nil,
        posture: Posture? = nil,
        captureArrivesUpright: Bool = false
    ) {
        self.width = width
        self.height = height
        self.scale = scale
        self.rotation = rotation
        self.rotationDegrees = rotationDegrees
        self.display = display
        self.posture = posture
        self.captureArrivesUpright = captureArrivesUpright
    }

    public var shape: ScreenShape { height >= width ? .portrait : .landscape }

    /// The backend's degrees, else the coordinate orientation's.
    public var resolvedRotationDegrees: Int? { rotationDegrees ?? rotation?.rotationDegrees }

    public func resolvedDisplay(on platform: DevicePlatform) -> ScreenDisplay {
        display ?? .main(on: platform)
    }
}

/// The `describe-ui` envelope, shared by every platform.
public struct UITree: Equatable, Sendable {
    public static let schemaVersion = 2

    public var platform: DevicePlatform
    public var device: String
    public var screen: UIScreenInfo?
    public var roots: [UINode]
    /// True when the source stopped before the whole tree, so a missing node may still be on screen; JSON does not carry it.
    public var sourceTruncated = false
    /// True when another command read the screen at the same time, which can lose elements, so the tree counts as `sourceTruncated`; JSON does not carry it.
    public private(set) var overlapped = false
    /// Set when the tree was cut to `UITreeLimits` as it was built; `describe-ui` prints its note. JSON does not carry it.
    public var truncated: UITreeTruncation?
    /// True when the tree came from a foldable simulator's inner display, as its hit-test always reads the cover; JSON does not carry it.
    public var isBeyondHitTest = false
    /// True when the tree is SpringBoard's own (the home screen, Control Center, a permission alert), as the simulator's backend found; JSON does not carry it.
    public var isSpringBoard = false
    /// Every window Android's accessibility service lists; nil on iOS and with the uiautomator fallback.
    public var windows: [UIWindowInfo]?
    /// What describe-ui's read at the screen's centre found; nil when it did not read or found nothing.
    public var presented: UITreeContext.Presented?
    public var staleFrame: UITreeContext.StaleFrame?
    /// Subtrees Android's helper left out as not visible to the user; nil on iOS, with uiautomator and with an older helper.
    public var hiddenBranches: Int?
    /// Up to five of those branches by id, label or class; nil when the helper does not name them.
    public var namedHiddenBranches: [UITreeContext.HiddenBranch]?
    /// How many elements a gap fill added that the plain read leaves out; nil when none did. Never cached.
    public var filledFromGaps: Int?
    /// A prompt another process draws over an iOS app, which `describe-ui` found with a point read; JSON carries it only in `context`.
    public var systemPrompt: SystemPrompt?
    /// The system window a phone's read went ahead under, with the allowed app still holding focus beneath it; nil otherwise.
    public var systemWindow: UITreeContext.Window?
    /// Toasts the app in scope raised lately, newest last; nil where the source cannot see toasts (iOS, uiautomator). Never cached.
    public var toasts: [UIToast]?
    /// The context a decoded describe-ui JSON carried, which its windows no longer can.
    var decodedContext: UITreeContext?
    /// Set by `redacted(_:)` for output: what it hid. JSON carries `redacted` and `revealed` only when either is above zero.
    public var redaction: UITreeRedactionCounts?
    /// Which of the elements read for it a touch at their point would not reach; nil until a command reads it. JSON does not carry it.
    public var front: FrontReading?

    public var context: UITreeContext { decodedContext ?? UITreeContext(tree: self) }

    public init(platform: DevicePlatform, device: String, screen: UIScreenInfo? = nil, roots: [UINode], sourceTruncated: Bool = false, windows: [UIWindowInfo]? = nil) {
        self.platform = platform
        self.device = device
        self.screen = screen
        (self.roots, self.truncated) = UITreeLimits.limit(roots)
        self.sourceTruncated = sourceTruncated
        self.windows = windows
    }

    /// Marks a tree that may lack elements as another read ran beside its own.
    public mutating func markOverlapped() {
        overlapped = true
        sourceTruncated = true
    }

    /// This tree, marked with `markOverlapped`.
    public func overlapping() -> UITree {
        var tree = self
        tree.markOverlapped()
        return tree
    }

    public var applicationFrame: UIFrame? {
        Self.applicationFrame(in: roots)
    }

    /// The application root's frame, else the first root's.
    public static func applicationFrame(in roots: [UINode]) -> UIFrame? {
        roots.first { $0.role == .application }?.frame ?? roots.first?.frame
    }

    /// Pretty-printed JSON with every key in schema order and explicit nulls.
    public func jsonData() -> Data {
        Data((jsonValue.rendered() + "\n").utf8)
    }

    var jsonValue: OrderedJSON {
        .object([
            ("version", .integer(Self.schemaVersion)),
            ("platform", .string(platform.rawValue)),
            ("device", .string(device)),
            ("screen", screen.map { $0.jsonValue(on: platform) } ?? .null),
            ("context", context.jsonValue),
        ] + redactionMembers + [
            ("roots", .array(roots.map(\.jsonValue))),
        ])
    }

    /// `redacted` and `revealed` after `context`, only when the output hid something; `keyboardElements` and `copyPreviews` only when it hid one.
    var redactionMembers: [(String, OrderedJSON)] {
        guard let redaction, !redaction.isEmpty else { return [] }
        var members: [(String, OrderedJSON)] = [("redacted", .integer(redaction.redacted)), ("revealed", .integer(redaction.revealed))]
        if redaction.keyboard > 0 { members.append(("keyboardElements", .integer(redaction.keyboard))) }
        if redaction.copyPreview > 0 { members.append(("copyPreviews", .integer(redaction.copyPreview))) }
        return members
    }
}

extension UIScreenInfo {
    func jsonValue(on platform: DevicePlatform) -> OrderedJSON {
        .object([
            ("width", .number(width)),
            ("height", .number(height)),
            ("scale", .optional(scale, OrderedJSON.number)),
            ("orientation", .string(shape.rawValue)),
            ("rotation", .optional(resolvedRotationDegrees, OrderedJSON.integer)),
            ("display", resolvedDisplay(on: platform).jsonValue),
            ("posture", .optional(posture?.rawValue, OrderedJSON.string)),
        ])
    }
}

extension ScreenDisplay {
    var jsonValue: OrderedJSON {
        .object([("id", .string(id)), ("platformId", .string(platformId))])
    }
}

extension UIFrame {
    var jsonValue: OrderedJSON {
        .object([
            ("x", .number(x)),
            ("y", .number(y)),
            ("width", .number(width)),
            ("height", .number(height)),
        ])
    }
}

extension UINode {
    var jsonValue: OrderedJSON {
        .object(jsonFields + [("children", .array(children.map(\.jsonValue)))])
    }

    /// Every neutral key except `children`, in schema order.
    var jsonFields: [(String, OrderedJSON)] {
        [
            ("role", .string(role.rawValue)),
            ("id", .optional(id, OrderedJSON.string)),
            ("label", .optional(label, OrderedJSON.string)),
            ("value", .optional(value, OrderedJSON.string)),
            ("frame", frame.map(\.jsonValue) ?? .null),
            ("enabled", .optional(enabled, OrderedJSON.bool)),
            ("state", .object([
                ("checked", .optional(state.checked, OrderedJSON.bool)),
                ("selected", .optional(state.selected, OrderedJSON.bool)),
                ("focused", .optional(state.focused, OrderedJSON.bool)),
            ])),
            ("native", native.jsonValue),
        ]
    }
}

extension UINative {
    var jsonValue: OrderedJSON {
        switch self {
        case .ios(let native):
            return .object([
                ("type", .optional(native.type, OrderedJSON.string)),
                ("role", .optional(native.role, OrderedJSON.string)),
                ("subrole", .optional(native.subrole, OrderedJSON.string)),
                ("roleDescription", .optional(native.roleDescription, OrderedJSON.string)),
                ("title", .optional(native.title, OrderedJSON.string)),
                ("help", .optional(native.help, OrderedJSON.string)),
                ("hint", .optional(native.hint, OrderedJSON.string)),
                ("customActions", .array(native.customActions.map(OrderedJSON.string))),
                ("contentRequired", .optional(native.contentRequired, OrderedJSON.bool)),
                ("pid", .optional(native.pid, OrderedJSON.integer)),
                ("axFrame", .optional(native.axFrame, OrderedJSON.string)),
            ])
        case .android(let native):
            return .object([
                ("className", .optional(native.className, OrderedJSON.string)),
                ("resourceId", .optional(native.resourceId, OrderedJSON.string)),
                ("package", .optional(native.package, OrderedJSON.string)),
                ("pixelFrame", native.pixelFrame.map(\.jsonValue) ?? .null),
                ("text", .optional(native.text, OrderedJSON.string)),
                ("contentDescription", .optional(native.contentDescription, OrderedJSON.string)),
                ("hint", .optional(native.hint, OrderedJSON.string)),
                ("stateDescription", .optional(native.stateDescription, OrderedJSON.string)),
                ("roleDescription", .optional(native.roleDescription, OrderedJSON.string)),
                ("testTag", .optional(native.testTag, OrderedJSON.string)),
            ])
        }
    }
}
