import Foundation
import OffsiderCore
@testable import Offsider

/// A scripted backend: serves `trees` and `screenshots` in order, holding the last, and records input.
@MainActor
class FakeDeviceBackend: DeviceBackend {
    let platform: DevicePlatform
    let trees: [UITree]
    let screenshots: [Data]
    let screen: UIScreenInfo?
    /// What each `screenInfo` read serves in place of `screen`, as a turning screen does.
    var screenNow: (() -> UIScreenInfo?)?
    let session: RecordingInputSession
    let advanceTreeOnInput: Bool
    var bands = ScreenBands(top: 0, bottom: 0)
    /// The text each field, by id, reads once keys have been sent, as a field that took them does.
    var valuesAfterKeys: [String: String] = [:]
    /// Called on every tree read, before the tree is served.
    var onTreeRead: (() -> Void)?
    /// With `advanceTreeOnInput`, seconds on the tree cache clock before reads see an input's screen; screenshots then follow the trees.
    var drawDelay: TimeInterval = 0
    private var pendingDraws: [Date] = []

    private(set) var treeIndex = 0
    private(set) var screenshotIndex = 0
    private(set) var treeReads = 0
    private(set) var screenshotReads = 0
    private(set) var coordinateCalls: [(count: Int, hadTree: Bool)] = []
    private(set) var openedSessions: [DeviceID] = []
    private(set) var detachedTouches: [[DetachedTouchStep]] = []
    /// What `displays(of:)` serves; one main display unless a test sets a foldable's.
    var displayList = DisplayList(
        displays: [DisplayInfo(
            descriptor: DisplayDescriptor(role: .main, platformId: "1", name: "LCD", pixelWidth: 1206, pixelHeight: 2622, scale: 3, nativeOrientation: 0),
            pointWidth: 402, pointHeight: 874, rotationDegrees: 0, active: true
        )],
        posture: nil
    )
    /// Posture reads in order, holding the last; empty serves `displayList.posture`.
    var postures: [Posture?] = []
    var postureRequestError: (any Error)?
    /// One outcome per request in order, before `postureRequestError` applies.
    var postureRequestErrors: [(any Error)?] = []
    private(set) var requestedPostures: [Posture] = []
    /// Hinge readings in order; the last repeats.
    var hingeAngles: [Double] = []
    private(set) var requestedAngles: [Int] = []
    /// What `postureReads` serves, and whether each read asked for a fresh hinge reading.
    var postureReadings: PostureReads?
    private(set) var readsFresh: [Bool] = []
    private(set) var capturedDisplays: [String?] = []
    /// Device-state calls in order, as `name argument`.
    private(set) var stateCalls: [String] = []
    var biometricEnrolment: Bool? = true
    var biometricModality = BiometricModality.face
    /// What an Android permission read serves; nil makes the fake an iOS simulator with no read.
    var packagePermissions: AndroidPackagePermissions?
    var statusBarReading = StatusBarReading(overrides: [:])
    /// What `deviceSettings(on:)` serves.
    var settingsSnapshot = DeviceSettingsSnapshot()
    /// What `bootMarker(for:)` serves.
    var bootMarkerValue: String?
    /// What screen reads serve; on and unlocked unless a test sets otherwise.
    var awake = AwakeReading(screen: .on, lockScreen: .hidden)
    /// Screen reads in order, each becoming `awake`; `awake` alone once they run out.
    var nextAwakes: [AwakeReading] = []
    /// Runs as `openURL` records the link.
    var onOpenURL: (() -> Void)?
    /// Thrown by `openURL` once the link is recorded, as an `am start` that opened nothing would.
    var openURLError: (any Error)?
    /// Thrown by `awakeState` when set, as a dump Offsider cannot read would.
    var awakeError: (any Error)?
    /// What `wake` leaves when the screen was not usable; nil leaves `awake` as it was.
    var afterWake: AwakeReading?
    /// What typing a code leaves, and whether the code was typed at all.
    var afterCode = AwakeReading(screen: .on, lockScreen: .hidden)
    var codeTyped = true
    /// Runs as the code is typed, after `beforeTyping`.
    var whileTyping: (() -> Void)?
    /// Thrown after the marker is written and before the result, as a run that dies mid-code would.
    var codeError: (any Error)?
    private(set) var enteredCodes: [UnlockCode] = []
    /// What `listedName(of:)` serves, as a phone's model or an AVD name.
    var listedDeviceName: String?
    /// Foreground reads in order, holding the last.
    var foregrounds: [ForegroundActivities] = []
    private(set) var foregroundReads = 0
    /// Thrown by every foreground read when set.
    var foregroundError: (any Error)?
    /// What the HOME intent brings to the front; nil changes nothing.
    var foregroundAfterIntent: ForegroundActivities?
    private(set) var homeIntents = 0
    /// `rn open`: the schemes the app registers, the Metro host, and every link sent.
    var expoSchemes = ["exp+playground"]
    var metroHostAnswer = "127.0.0.1"
    /// Thrown by `metroHost` until a reverse is set for the port, as a phone without one does.
    var metroHostError: ExpoDevClientError?
    private(set) var reversesSet: [Int] = []
    /// Ports recorded by an earlier run.
    var reversesRecorded: [Int] = []
    private(set) var openedURLs: [String] = []
    /// `rn open`'s stops and links in order, as `stop <app>` and `open <url>`.
    private(set) var devClientCalls: [String] = []
    private(set) var devMenuOpens = 0
    /// Liveness reads in order, holding the last; empty answers unknown.
    var livenessReadings: [AppLiveness] = []
    private(set) var livenessReads: [(seen: AppProcess?, mayList: Bool)] = []
    var crashReportAnswer: AppCrashReport?
    /// A folder of crash reports, read once the way an iOS simulator's are, in place of `crashReportAnswer`.
    var crashReportFolder: String?
    private(set) var crashReportRequests: [AppProcess] = []

    /// With `advanceTreeOnInput` the tree moves on after each performed event; otherwise after each read. A nil `session` makes a new one.
    init(
        platform: DevicePlatform = .ios,
        trees: [UITree],
        screenshots: [Data] = [],
        screen: UIScreenInfo? = nil,
        session: RecordingInputSession? = nil,
        advanceTreeOnInput: Bool = false
    ) {
        GuardSources.defaultToNoRules()
        self.platform = platform
        self.trees = trees
        self.screenshots = screenshots
        self.screen = screen
        let session = session ?? RecordingInputSession()
        self.session = session
        self.advanceTreeOnInput = advanceTreeOnInput
        if advanceTreeOnInput {
            session.onPerform = { [unowned self] _ in
                if drawDelay > 0 {
                    pendingDraws.append(TreeCacheEnvironment.current.now() + drawDelay)
                } else {
                    treeIndex = min(treeIndex + 1, max(trees.count - 1, 0))
                }
            }
        }
    }

    /// Moves on past every input whose draw delay has passed.
    private func landDraws() {
        let now = TreeCacheEnvironment.current.now()
        while let due = pendingDraws.first, due <= now {
            pendingDraws.removeFirst()
            treeIndex = min(treeIndex + 1, max(trees.count - 1, 0))
        }
    }

    /// The tree the next read serves.
    var currentTree: UITree? {
        trees.isEmpty ? nil : trees[min(treeIndex, trees.count - 1)]
    }

    private func readTree(for id: DeviceID) -> UITree {
        landDraws()
        onTreeRead?()
        treeReads += 1
        var tree = currentTree ?? UITree(platform: platform, device: id.rawValue, roots: [])
        if !advanceTreeOnInput {
            treeIndex = min(treeIndex + 1, max(trees.count - 1, 0))
        }
        if !valuesAfterKeys.isEmpty, session.calls.contains(where: Self.isKeys) {
            tree.roots = tree.roots.map(holdingTypedValues)
        }
        return tree
    }

    private static func isKeys(_ call: RecordingInputSession.Call) -> Bool {
        if case .perform(.composite) = call { return true }
        return false
    }

    private func holdingTypedValues(_ node: UINode) -> UINode {
        var node = node
        if let value = node.id.flatMap({ valuesAfterKeys[$0] }) { node.value = value }
        node.children = node.children.map(holdingTypedValues)
        return node
    }

    func prepare() async throws {}
    func listDevices() async throws -> [DeviceSummary] { [] }
    func requireBootedDevice(_ id: DeviceID) async throws -> BootedDevice { BootedDevice(id: id, name: "Fake") }

    func accessibilityTree(for id: DeviceID, point: UIPoint?) async throws -> UITree {
        var tree = readTree(for: id)
        if let point {
            tree.roots = tree.deepestNode(at: point).map { [$0] } ?? []
        } else {
            DeviceActivityLedger.current.recordTreeRead(tree, on: id, startedAt: DeviceActivityLedger.current.now())
        }
        return tree
    }

    func screenInfo(for id: DeviceID) async throws -> UIScreenInfo? { screenNow.map { $0() } ?? screen }

    /// Identity; on iOS without a tree it reads one, as the real backend does for the application frame.
    func deviceCoordinates(
        for points: [(x: Double, y: Double)],
        tree: UITree?,
        on id: DeviceID
    ) async throws -> [(x: Double, y: Double)] {
        coordinateCalls.append((count: points.count, hadTree: tree != nil))
        if platform == .ios, tree == nil {
            _ = readTree(for: id)
        }
        return points
    }

    func openInputSession(for id: DeviceID) async throws -> any InputSession {
        openedSessions.append(id)
        return session
    }

    func sendDetachedTouch(_ steps: [DetachedTouchStep], to id: DeviceID) async throws {
        detachedTouches.append(steps)
    }

    func screenshotPNG(for id: DeviceID) async throws -> Data {
        screenshotReads += 1
        guard !screenshots.isEmpty else {
            throw CLIError(errorDescription: "no screenshot scripted")
        }
        if drawDelay > 0 {
            landDraws()
            return screenshots[min(treeIndex, screenshots.count - 1)]
        }
        let data = screenshots[min(screenshotIndex, screenshots.count - 1)]
        screenshotIndex = min(screenshotIndex + 1, screenshots.count - 1)
        return data
    }

    func volatileScreenBands(for id: DeviceID) async -> ScreenBands { bands }

    /// In the class body so a subclass can script a read that never returns.
    func displays(of id: DeviceID) async throws -> DisplayList { displayList }
}

extension FakeDeviceBackend: DisplayControlling, PostureControlling, HingeControlling, PostureReading, DisplayCapturing {
    func postureReads(of id: DeviceID, fresh: Bool) async -> PostureReads? {
        readsFresh.append(fresh)
        return postureReadings
    }

    func hingeAngle(of id: DeviceID) async throws -> Double? {
        guard !hingeAngles.isEmpty else { return nil }
        return hingeAngles.count > 1 ? hingeAngles.removeFirst() : hingeAngles[0]
    }

    func requestHingeAngle(_ degrees: Int, on id: DeviceID) async throws {
        requestedAngles.append(degrees)
    }

    func posture(of id: DeviceID) async throws -> Posture? {
        guard !postures.isEmpty else { return displayList.posture }
        return postures.count > 1 ? postures.removeFirst() : postures[0]
    }

    func requestPosture(_ posture: Posture, on id: DeviceID) async throws {
        requestedPostures.append(posture)
        if !postureRequestErrors.isEmpty, let error = postureRequestErrors.removeFirst() { throw error }
        if let postureRequestError { throw postureRequestError }
    }

    func screenshotPNG(for id: DeviceID, display: String?) async throws -> Data {
        capturedDisplays.append(display)
        return try await screenshotPNG(for: id)
    }
}

/// Small builders for trees in unit tests.
/// A simulator's backend: a hit-test is a point read of the next tree, which answers with the deepest node by sibling order there.
@MainActor
final class HitTestingFakeBackend: FakeDeviceBackend, PointHitTesting {
    private(set) var hitTests = 0
    private(set) var hitPoints: [UIPoint] = []
    /// The app pids each hit-test passed.
    private(set) var hitAppPIDs: [Set<Int>] = []
    /// When set, answers hit-tests in place of the next tree, as another process's view the tree does not hold.
    var hits: ((UIPoint) -> UINode?)?
    /// When set, answers the no-retry read in place of `hits`, as a point caught mid-transition does.
    var quickHits: ((UIPoint) -> UINode?)?
    /// What `processName(of:on:)` serves.
    var processNames: [Int: String] = [:]

    func quickHitTest(at point: UIPoint, on id: DeviceID) async throws -> UINode? {
        if let quickHits {
            hitTests += 1
            hitPoints.append(point)
            return quickHits(point)
        }
        return try await hitTest(at: point, on: id, appPIDs: [])
    }

    func hitTest(at point: UIPoint, on id: DeviceID, appPIDs: Set<Int>) async throws -> UINode? {
        hitTests += 1
        hitPoints.append(point)
        hitAppPIDs.append(appPIDs)
        if let hits { return hits(point) }
        return try await accessibilityTree(for: id, point: point).roots.first
    }

    func processName(of pid: Int, on id: DeviceID) async -> String? {
        processNames[pid]
    }
}

enum FakeUI {
    static func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> UIFrame {
        UIFrame(x: x, y: y, width: width, height: height)
    }

    static func node(
        _ role: UIRole,
        id: String? = nil,
        label: String? = nil,
        value: String? = nil,
        frame: UIFrame? = nil,
        enabled: Bool? = nil,
        state: UIState = UIState(),
        platform: DevicePlatform = .ios,
        drawingOrder: Int? = nil,
        pid: Int? = nil,
        children: [UINode] = []
    ) -> UINode {
        let native: UINative = platform == .ios
            ? .ios(IOSNativeAttributes(pid: pid))
            : .android(AndroidNativeAttributes(resourceId: id, drawingOrder: drawingOrder))
        return UINode(
            role: role, id: id, label: label, value: value, frame: frame,
            enabled: enabled, state: state, native: native, children: children
        )
    }

    /// One `.application` root at the origin, `width` by `height`, holding `children`.
    static func tree(
        platform: DevicePlatform = .ios,
        device: String = "fake-device",
        width: Double = 402,
        height: Double = 874,
        label: String? = "Playground",
        _ children: [UINode] = []
    ) -> UITree {
        let root = node(.application, label: label, frame: frame(0, 0, width, height), platform: platform, children: children)
        return UITree(platform: platform, device: device, roots: [root])
    }

    /// `tree` as a live read gives it, with the class names, iOS types and AX roles a cached tree leaves out; other native attributes stay.
    static func live(_ tree: UITree) -> UITree {
        func dressed(_ node: UINode) -> UINode {
            let (className, type, role) = switch node.role {
            case .application: ("android.widget.FrameLayout", "Application", "AXApplication")
            case .button: ("android.view.ViewGroup", "Button", "AXButton")
            case .header: ("android.widget.TextView", "Heading", "AXHeading")
            case .text: ("android.widget.TextView", "StaticText", "AXStaticText")
            case .textField: ("android.widget.EditText", "TextField", "AXTextField")
            case .switch: ("android.widget.Switch", "CheckBox", "AXCheckBox")
            case .slider: ("android.widget.SeekBar", "Slider", "AXSlider")
            default: ("android.view.ViewGroup", "Group", "AXGroup")
            }
            var live = node
            switch (tree.platform, node.native) {
            case (.android, .android(var attributes)):
                attributes.className = className
                live.native = .android(attributes)
            case (.android, .ios):
                live.native = .android(AndroidNativeAttributes(className: className, resourceId: node.id))
            case (.ios, .ios(var attributes)):
                (attributes.type, attributes.role) = (type, role)
                live.native = .ios(attributes)
            case (.ios, .android):
                live.native = .ios(IOSNativeAttributes(type: type, role: role))
            }
            live.children = node.children.map(dressed)
            return live
        }
        var live = tree
        live.roots = tree.roots.map(dressed)
        return live
    }
}

extension FakeDeviceBackend: PermissionControlling, StatusBarControlling, BiometricControlling {
    func permissions(of app: String, on id: DeviceID) async throws -> AndroidPackagePermissions {
        stateCalls.append("permissions \(app)")
        guard let packagePermissions else { throw CLIError(errorDescription: "no read on this fake") }
        return packagePermissions
    }

    func applyPermission(_ action: PermissionAction, _ targets: [PermissionTarget], app: String, on id: DeviceID) async throws -> PermissionChange {
        stateCalls.append("\(action.rawValue) \(targets.map(\.name).joined(separator: ",")) \(app)")
        guard let packagePermissions else {
            return IOSPermissionArguments.change(action, services: targets.compactMap { if case .service(let service) = $0 { return service } else { return nil } })
        }
        return try AndroidPermissionPlan.make(action, targets, package: app, state: packagePermissions).change
    }

    func statusBar(on id: DeviceID) async throws -> StatusBarReading {
        stateCalls.append("status-bar show")
        return statusBarReading
    }

    func overrideStatusBar(_ override: StatusBarOverride, on id: DeviceID) async throws -> StatusBarReading {
        stateCalls.append("status-bar override \(override.time)")
        return statusBarReading
    }

    func clearStatusBar(on id: DeviceID) async throws {
        stateCalls.append("status-bar clear")
    }

    func biometricEnrolled(on id: DeviceID) async throws -> Bool? {
        stateCalls.append("biometric read")
        return biometricEnrolment
    }

    func setBiometricEnrolment(_ enrolled: Bool, on id: DeviceID) async throws {
        stateCalls.append("biometric enrol \(enrolled)")
        biometricEnrolment = enrolled
    }

    func defaultBiometricModality(on id: DeviceID) async throws -> BiometricModality {
        biometricModality
    }

    func sendBiometric(_ outcome: BiometricOutcome, modality: BiometricModality, fingerID: Int?, on id: DeviceID) async throws -> String {
        stateCalls.append("biometric \(outcome.rawValue) \(modality.rawValue)")
        return BiometricControl.notification(outcome, modality: modality)
    }
}

extension FakeDeviceBackend: BootMarking {
    func bootMarker(for id: DeviceID) async -> String? { bootMarkerValue }
}

extension FakeDeviceBackend: FirstUnlockReading {
    func firstUnlockState(on id: DeviceID) async throws -> AwakeReading {
        stateCalls.append("first unlock read")
        if let awakeError { throw awakeError }
        return awake
    }
}

extension FakeDeviceBackend: AwakeControlling {
    func awakeState(on id: DeviceID) async throws -> AwakeReading {
        stateCalls.append("awake read")
        if let awakeError { throw awakeError }
        if !nextAwakes.isEmpty { awake = nextAwakes.removeFirst() }
        return awake
    }

    func setStayAwake(_ on: Bool, on id: DeviceID) async throws -> (previous: AwakeReading, current: AwakeReading) {
        stateCalls.append("stay-awake \(on)")
        let previous = awake
        awake.stayAwake = on ? [.ac, .usb, .wireless, .dock] : []
        return (previous, awake)
    }

    func wake(on id: DeviceID) async throws -> WakeOutcome {
        stateCalls.append("wake")
        let previous = awake
        guard !previous.isUsable else { return WakeOutcome(previous: previous, current: previous, sent: []) }
        awake = afterWake ?? awake
        return WakeOutcome(previous: previous, current: awake, sent: ["KEYCODE_WAKEUP", "dismiss-keyguard"])
    }

    func listedName(of id: DeviceID) -> String? {
        listedDeviceName
    }

    func enterUnlockCode(_ code: UnlockCode, on id: DeviceID, beforeTyping: @MainActor () throws -> Void) async throws -> UnlockAttempt {
        stateCalls.append("enter code")
        if codeTyped {
            try beforeTyping()
            whileTyping?()
        }
        enteredCodes.append(code)
        if let codeError { throw codeError }
        awake = afterCode
        return UnlockAttempt(typed: codeTyped, reading: awake)
    }
}

extension FakeDeviceBackend: ExpoDevClientOpening {
    func devClientSchemes(_ appID: String, on id: DeviceID) async throws -> [String] { expoSchemes }
    func metroHost(port: Int, on id: DeviceID) async throws -> String {
        if let metroHostError, !reversesSet.contains(port) { throw metroHostError }
        return metroHostAnswer
    }
    func openURL(_ url: String, appID: String, on id: DeviceID) async throws -> Bool? {
        openedURLs.append(url)
        devClientCalls.append("open \(url)")
        onOpenURL?()
        if let openURLError { throw openURLError }
        // As Android's start does, which reads the lock screen whatever covers it.
        return id.platform == .android ? awake.isUsable && awake.coveredLock == .hidden : nil
    }

    func stopApp(_ appID: String, on id: DeviceID) async throws { devClientCalls.append("stop \(appID)") }
}

extension FakeDeviceBackend: MetroReverseSetting {
    func addMetroReverse(port: Int, on id: DeviceID) async throws { reversesSet.append(port) }
    func recordedMetroPorts(on id: DeviceID) async -> [Int] { reversesRecorded + reversesSet }
}

extension FakeDeviceBackend: AppLivenessReading {
    func appLiveness(_ appID: String, seen: AppProcess?, tree: UITree?, mayList: Bool, on id: DeviceID) async -> AppLiveness {
        livenessReads.append((seen, mayList))
        guard !livenessReadings.isEmpty else { return .unknown }
        return livenessReadings[min(livenessReads.count - 1, livenessReadings.count - 1)]
    }

    func crashReport(_ appID: String, process: AppProcess, since: Date, on id: DeviceID) async -> AppCrashReport? {
        crashReportRequests.append(process)
        if let crashReportFolder {
            return await SimulatorCrashReports.awaitReport(for: appID, pid: process.pid, udid: id.rawValue, since: since, directory: crashReportFolder, attempts: 1)
        }
        return crashReportAnswer
    }
}

extension FakeDeviceBackend: ReactNativeDevMenuOpening {
    /// Counts as input, so a backend that advances on input shows the next tree.
    func openDevMenu(_ id: DeviceID) async throws {
        devMenuOpens += 1
        if advanceTreeOnInput { session.onPerform?(.shortKeyPress(0)) }
    }
}

extension FakeDeviceBackend: ForegroundReading {
    func foreground(on id: DeviceID) async throws -> ForegroundActivities {
        foregroundReads += 1
        if let foregroundError { throw foregroundError }
        if homeIntents > 0, let foregroundAfterIntent { return foregroundAfterIntent }
        let reading = foregrounds.first ?? ForegroundActivities(top: nil, home: nil)
        if foregrounds.count > 1 { foregrounds.removeFirst() }
        return reading
    }

    func startHomeIntent(on id: DeviceID) async throws {
        homeIntents += 1
    }
}

/// A booted device whose log serves `entries` in order, for `logs`.
@MainActor
final class FakeLogBackend: LogReading {
    let platform: DevicePlatform
    let entries: [LogEntry]
    let notes: [LogNote]
    private(set) var queries: [LogQuery] = []

    init(platform: DevicePlatform = .android, entries: [LogEntry], notes: [LogNote] = []) {
        self.platform = platform
        self.entries = entries
        self.notes = notes
    }

    func readLogs(_ query: LogQuery, on id: DeviceID, onEntry: @escaping @MainActor (LogEntry) -> Void, onNote: @escaping @MainActor (LogNote) -> Void) async throws {
        queries.append(query)
        notes.forEach(onNote)
        entries.forEach(onEntry)
    }

    func prepare() async throws {}
    func listDevices() async throws -> [DeviceSummary] { [] }
    func requireBootedDevice(_ id: DeviceID) async throws -> BootedDevice { BootedDevice(id: id, name: "Fake") }
    func accessibilityTree(for id: DeviceID, point: UIPoint?) async throws -> UITree { UITree(platform: platform, device: id.rawValue, roots: []) }
    func screenInfo(for id: DeviceID) async throws -> UIScreenInfo? { nil }
    func deviceCoordinates(for points: [(x: Double, y: Double)], tree: UITree?, on id: DeviceID) async throws -> [(x: Double, y: Double)] { points }
    func openInputSession(for id: DeviceID) async throws -> any InputSession { RecordingInputSession() }
    func sendDetachedTouch(_ steps: [DetachedTouchStep], to id: DeviceID) async throws {}
    func screenshotPNG(for id: DeviceID) async throws -> Data { Data() }
    func volatileScreenBands(for id: DeviceID) async -> ScreenBands { ScreenBands(top: 0, bottom: 0) }
}

extension FakeDeviceBackend: DeviceSettingsReading {
    func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot {
        stateCalls.append("settings read")
        return settingsSnapshot
    }
}
