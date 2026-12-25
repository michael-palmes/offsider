import Foundation

public struct BootedDevice: Sendable {
    public let id: DeviceID
    public let name: String

    public init(id: DeviceID, name: String) {
        self.id = id
        self.name = name
    }
}

/// Touch steps that must outlive the process, such as `touch --down` now and `touch --up` later.
public enum DetachedTouchStep: Equatable, Sendable {
    case down(x: Double, y: Double)
    case up(x: Double, y: Double)
    case hold(TimeInterval)
}

/// One platform's device access for a single command run; backends hold the logger.
@MainActor
public protocol DeviceBackend: AnyObject {
    var platform: DevicePlatform { get }
    /// What `devices` says it skipped when this backend cannot list: `iOS Simulators`, `iPhones and iPads`.
    var listingName: String { get }
    func prepare() async throws
    func listDevices() async throws -> [DeviceSummary]
    func requireBootedDevice(_ id: DeviceID) async throws -> BootedDevice
    /// The frontmost app's tree, or with `point` the element there as the only root; `screen` is left nil.
    func accessibilityTree(for id: DeviceID, point: UIPoint?) async throws -> UITree
    /// For `describe-ui` only; nil when the platform cannot report it.
    func screenInfo(for id: DeviceID) async throws -> UIScreenInfo?
    /// The screen's size alone, for a bounds check that does not need the display or posture; nil when the platform cannot report it.
    func screenSize(for id: DeviceID) async throws -> UISize?
    /// Logical points to input-space points; `tree` reuses an accessibility tree the caller already holds.
    func deviceCoordinates(
        for points: [(x: Double, y: Double)],
        tree: UITree?,
        on id: DeviceID
    ) async throws -> [(x: Double, y: Double)]
    func openInputSession(for id: DeviceID) async throws -> any InputSession
    func sendDetachedTouch(_ steps: [DetachedTouchStep], to id: DeviceID) async throws
    func screenshotPNG(for id: DeviceID) async throws -> Data
    /// Portrait bands `--verify` leaves out of screenshot comparisons.
    func volatileScreenBands(for id: DeviceID) async -> ScreenBands
    /// Ends what the backend started for the command, once, after success or failure; returns within a few seconds.
    func close() async
}

/// A backend with more than one way to capture a device's screen, which says how it took the latest screenshot.
@MainActor
public protocol CaptureSourceReporting: AnyObject {
    /// `stream` or `devicectl` on an iPhone or iPad; nil before the first capture.
    func captureSource(for id: DeviceID) -> String?
}

/// A backend whose screenshot masks read more of the screen than its tree output shows.
@MainActor
public protocol MaskTreeReading: AnyObject {
    /// The frontmost app's tree for painting masks; never cached or shown.
    func maskTree(for id: DeviceID) async throws -> UITree
    /// Starts what `maskTree` reads through, so a read inside a held gesture does not wait for it.
    func prepareMaskTree(for id: DeviceID) async throws
}

/// What a command that only looks may read on a phone, beyond what a command that can act may.
public enum PhoneRead {
    /// Set around reads that only look (`describe-ui`, `screenshot`, and `login` naming a prompt after its submit tap): they may read a system window over the allowed app while that app holds focus. Input never sees it.
    @TaskLocal public static var overSystemWindow = false
}

public enum PhoneInput {
    /// Set around one tap on a password sheet's own decline control, read and checked just before: on a test device held to one app, that tap may reach a window android owns. A phone in personal use refuses it as before.
    @TaskLocal public static var declinesSystemSheet = false
}

/// A backend whose phone reads can go ahead under a system window, and can name it.
@MainActor
public protocol SystemWindowReporting: AnyObject {
    /// The system window the latest read went ahead under; nil when none did.
    func systemWindow(for id: DeviceID) -> UITreeContext.Window?
}

/// One widget on the home screen, as the launcher lays it out.
public struct HomeWidget: Equatable, Sendable {
    public let frame: UIFrame
    public let label: String?

    public init(frame: UIFrame, label: String?) {
        self.frame = frame
        self.label = label
    }
}

/// A backend that can capture one app's home screen widget and nothing else of the launcher.
@MainActor
public protocol WidgetCapturing: AnyObject {
    /// The app's widgets on the screen in reading order, never empty: refuses unless the home screen is in front, with nothing beyond them showing in their frames.
    func widgets(of app: String, on id: DeviceID) async throws -> [HomeWidget]
    /// The launcher's tree for painting masks; never cached or shown.
    func widgetMaskTree(on id: DeviceID) async throws -> UITree
    /// The whole screen's pixels, with no front-app check: the caller crops them to a widget `widgets(of:on:)` found, and checks it is still there.
    func widgetFullScreenPNG(on id: DeviceID) async throws -> Data
}

extension MaskTreeReading {
    public func prepareMaskTree(for id: DeviceID) async throws {}
}

extension DeviceBackend {
    public var listingName: String { platform.devicesName }

    public func close() async {}

    public func screenSize(for id: DeviceID) async throws -> UISize? {
        try await screenInfo(for: id).map { UISize(width: $0.width, height: $0.height) }
    }

    public func accessibilityTree(for id: DeviceID) async throws -> UITree {
        try await accessibilityTree(for: id, point: nil)
    }

    /// Opens a session, performs one event and closes the session, on failure too.
    public func perform(_ event: InputEvent, on id: DeviceID) async throws {
        let session = try await openInputSession(for: id)
        do {
            try await session.perform(event)
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }
}

/// Optional capability: the platform's own hit-test, which knows what is drawn on top; only the iOS simulator has one.
@MainActor
public protocol PointHitTesting: DeviceBackend {
    /// The element a touch at `point` reaches, as the platform reports it; nil when nothing answers there.
    /// An empty screen-sized group from a process outside a non-empty `appPIDs`, such as a prompt's backdrop, is answered at once.
    func hitTest(at point: UIPoint, on id: DeviceID, appPIDs: Set<Int>) async throws -> UINode?
    /// One read at `point` with no retry, for the many points the on-screen judgement reads at once, where an answer read too soon only leaves an element counted.
    func quickHitTest(at point: UIPoint, on id: DeviceID) async throws -> UINode?
    /// The name of the process a hit's `pid` belongs to, such as `SafariViewService`; nil when it cannot tell.
    func processName(of pid: Int, on id: DeviceID) async -> String?
}

extension PointHitTesting {
    public func hitTest(at point: UIPoint, on id: DeviceID) async throws -> UINode? {
        try await hitTest(at: point, on: id, appPIDs: [])
    }

    public func quickHitTest(at point: UIPoint, on id: DeviceID) async throws -> UINode? {
        try await hitTest(at: point, on: id, appPIDs: [])
    }
}

/// Optional capability: an element kept open after one hit-test, so each later read of it is one short round trip; only the iOS simulator has one.
@MainActor
public protocol ElementWatching: DeviceBackend {
    /// The element a touch at `point` reaches, kept open until the caller closes it; nil when nothing answers there.
    func watchElement(at point: UIPoint, on id: DeviceID) async throws -> (any ElementWatch)?
}

@MainActor
public protocol ElementWatch: AnyObject {
    /// The element as it is now; nil once it no longer answers.
    func read() async -> UINode?
    func close()
}

/// Optional capability: the element with keyboard focus in one short read, for text that went as key presses; only a USB iPhone or iPad has one.
@MainActor
public protocol FocusedElementReading: DeviceBackend {
    /// True when `text` goes to the device as key presses, which a command can send again one at a time.
    func typesWithKeys(_ text: String, on id: DeviceID) async -> Bool
    /// The element with keyboard focus, nil when none has it; a password field comes back without its value.
    func focusedElement(on id: DeviceID) async throws -> UINode?
}

/// Optional capability: one read of the element at a point, never retried, so describe-ui and a missed wait can tell what the screen shows that the tree does not; only the iOS simulator has one.
@MainActor
public protocol PresentationProbing: DeviceBackend {
    /// The element at `point` with its process id; nil when nothing answers there.
    func probe(at point: UIPoint, on id: DeviceID) async throws -> UINode?
    /// True once a tree read has found the device's display zoom, so a probe converts its point and frames to screen points; stays false on a device with none.
    func knowsDisplayZoom(on id: DeviceID) -> Bool
}

extension PresentationProbing {
    public func knowsDisplayZoom(on id: DeviceID) -> Bool { false }
}

/// Point reads a fill started alongside a tree read, whose hit-tests cost almost nothing there; what they found is read only where the fill asks.
@MainActor
public struct GapSamples {
    public let points: [UIPoint]
    /// The answers at the points `wanted` marks, nil elsewhere; `isNew` picks which answers are worth reading in full.
    public let answers: @MainActor (_ wanted: [Bool], _ isNew: (UINode) -> Bool) async -> [UINode?]
    /// See `PresentationProbing.knowsDisplayZoom`, as they started.
    public let zoomKnown: Bool

    public init(points: [UIPoint], answers: @escaping @MainActor ([Bool], (UINode) -> Bool) async -> [UINode?], zoomKnown: Bool) {
        self.points = points
        self.answers = answers
        self.zoomKnown = zoomKnown
    }
}

/// Optional capability: finds what an app draws but hides from accessibility, which a plain read leaves out. What it adds is never cached.
@MainActor
public protocol TreeGapFilling: DeviceBackend {
    /// Starts a fill's first reads, to run alongside the tree read; nil when a fill has no use for them.
    func startGapSamples(on id: DeviceID) async -> GapSamples?
    /// `tree`, as a plain read returned it, with those elements added.
    func fillingGaps(in tree: UITree, on id: DeviceID, samples: GapSamples?) async -> UITree
}

extension DeviceBackend {
    /// `tree` with what the app hides from accessibility, on a backend that can read it.
    public func withGapsFilled(_ tree: UITree, on id: DeviceID, samples: GapSamples? = nil) async -> UITree {
        guard let filler = self as? any TreeGapFilling else { return tree }
        let filled = await filler.fillingGaps(in: tree, on: id, samples: samples)
        if filled.filledFromGaps != nil { DeviceActivityLedger.current.recordFill(filled, on: id) }
        return filled
    }

    /// A tree from `read` with what the app hides from accessibility, for a mask to paint, its first point reads started alongside it.
    public func readingWithGaps(on id: DeviceID, read: () async throws -> UITree) async throws -> UITree {
        try await inOneTurn(on: id) {
            let samples = await startGapSamples(on: id)
            return await withGapsFilled(try await read(), on: id, samples: samples)
        }
    }

    /// Runs `reads` with no other command's read among them, on a backend whose reads take turns.
    public func inOneTurn<T>(on id: DeviceID, _ reads: () async throws -> T) async throws -> T {
        guard let taker = self as? any ReadTurnTaking else { return try await reads() }
        return try await taker.takingTurn(on: id, reads)
    }

    public func startGapSamples(on id: DeviceID) async -> GapSamples? {
        await (self as? any TreeGapFilling)?.startGapSamples(on: id)
    }
}

/// Optional capability: reads that overlap another command's can each lose elements, so commands take turns; only the iOS simulator's do.
@MainActor
public protocol ReadTurnTaking: DeviceBackend {
    /// Runs `reads` as one turn, once other commands' reads have ended; its own reads, nested or side by side, share it.
    func takingTurn<T>(on id: DeviceID, _ reads: () async throws -> T) async throws -> T
}

/// Optional capability: the platform's own tree reply before mapping, for the committed tree goldens.
@MainActor
public protocol RawAccessibilitySource: DeviceBackend {
    func rawAccessibilitySource(for id: DeviceID) async throws -> Data
}

/// Optional capability: raw pixel streaming for `stream-video --format bgra`.
@MainActor
public protocol RawVideoStreaming: DeviceBackend {
    func streamBGRA(
        from id: DeviceID,
        fps: Int,
        quality: Int,
        scale: Double,
        to fileDescriptor: Int32,
        isCancelled: @escaping @Sendable () async -> Bool
    ) async throws
}

/// Optional capability: a string that changes when the device boots again, so a cached tree from an earlier boot is ignored.
@MainActor
public protocol BootMarking: DeviceBackend {
    func bootMarker(for id: DeviceID) async -> String?
}
