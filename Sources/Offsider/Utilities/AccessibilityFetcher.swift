import Foundation
import FBControlCore
import FBSimulatorControl
import OffsiderCore

struct AccessibilityRecoveryDependencies {
    typealias ProcessRunner = @MainActor (
        _ executableURL: URL,
        _ arguments: [String],
        _ timeout: TimeInterval
    ) async throws -> Int32
    typealias Waiter = @MainActor (_ duration: Duration) async throws -> Void

    let runProcess: ProcessRunner
    let wait: Waiter
    var rebootHint = SimulatorRebootHint()

    static let live = AccessibilityRecoveryDependencies(
        runProcess: AccessibilityFetcher.runProcess,
        wait: { duration in try await Task.sleep(for: duration) }
    )
}

struct AccessibilityPoint: Equatable {
    let x: Double
    let y: Double

    var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

// MARK: - Accessibility Fetcher
@MainActor
struct AccessibilityFetcher {
    /// Set by `describe-ui`: an empty tree after the retries checks `launchctl` and warns when an app is running.
    @TaskLocal static var warnsWhenEmpty = false

    static func fetchAccessibilityInfoJSONData(
        for simulatorUDID: String,
        point: AccessibilityPoint? = nil,
        logger: OffsiderLogger,
        recoveryDependencies: AccessibilityRecoveryDependencies = .live
    ) async throws -> Data {
        guard let target = try await cachedSimulator(udid: simulatorUDID, logger: logger) else {
            throw CLIError.deviceNotFound(id: simulatorUDID)
        }
        guard target.state == .booted else {
            throw CLIError.deviceNotBooted(id: simulatorUDID, state: FBiOSTargetStateStringFromState(target.state).rawValue)
        }
        await AccessibilityHold.adopt(target)
        return try await fetchAccessibilityInfoJSONData(
            from: target,
            point: point,
            logger: logger,
            recoveryDependencies: recoveryDependencies
        )
    }

    static func fetchAccessibilityInfoJSONData(
        from target: FBSimulator,
        point: AccessibilityPoint? = nil,
        appPIDs: Set<Int> = [],
        logger: OffsiderLogger,
        recoveryDependencies: AccessibilityRecoveryDependencies = .live
    ) async throws -> Data {
        // The turn covers the setup and its end too, as opening or closing an automation session can disturb another command's read.
        try await SimulatorReads.turn(at: target.udid) { _ in
            try await Timings.measure("accessibility") {
                try await retryingStartupFailure(simulatorUDID: target.udid, frontmost: point == nil, logger: logger) {
                    try await retryingAfterTestManagerRecovery(
                        simulatorUDID: target.udid,
                        logger: logger,
                        dependencies: recoveryDependencies
                    ) {
                        try await AccessibilityHold.reading(udid: target.udid) {
                            if let point {
                                return try await fetchAccessibilityInfoJSONData(from: target, at: point, appPIDs: appPIDs)
                            }
                            return try await fetchFrontmostAccessibilityInfoJSONData(from: target)
                        }
                    }
                }
            }
        }
    }

    private static func fetchAccessibilityInfoJSONData(
        from target: FBSimulator,
        at point: AccessibilityPoint,
        appPIDs: Set<Int>
    ) async throws -> Data {
        try await retryingTransientPointFallback(at: point, appPIDs: appPIDs, onEmpty: { AccessibilityHold.readCameBackEmpty(udid: target.udid) }) {
            let accessibilityElement = try await target.accessibilityElement(at: point.cgPoint)
            defer { accessibilityElement.close() }
            return try serializedAccessibilityData(from: accessibilityElement, keys: TraitsRequest.process.keys)
        }
    }

    /// The front app's element with only what places a point on it; one read, as an empty tree still carries the app's frame.
    static func fetchFrontmostFrameJSONData(from target: FBSimulator, logger: OffsiderLogger) async throws -> Data {
        try await SimulatorReads.turn(at: target.udid) { _ in
            try await Timings.measure("accessibility-frame") {
                try await retryingStartupFailure(simulatorUDID: target.udid, frontmost: true, logger: logger) {
                    try await retryingAfterTestManagerRecovery(simulatorUDID: target.udid, logger: logger, dependencies: .live) {
                        try await AccessibilityHold.reading(udid: target.udid) {
                            let accessibilityElement = try await target.accessibilityElementForFrontmostApplication()
                            defer { accessibilityElement.close() }
                            let data = try serializedAccessibilityData(from: accessibilityElement, keys: frameKeys)
                            if try !containsAccessibilityDescendant(in: data) { AccessibilityHold.readCameBackEmpty(udid: target.udid) }
                            return data
                        }
                    }
                }
            }
        }
    }

    /// The front application's type and process from one read with no retry or recovery, so `app info` stays quick.
    static func probeFrontmostProcessJSONData(from target: FBSimulator) async throws -> Data {
        try await SimulatorReads.turn(at: target.udid) { _ in
            try await Timings.measure("accessibility-front") {
                try await AccessibilityHold.reading(udid: target.udid) {
                    let accessibilityElement = try await target.accessibilityElementForFrontmostApplication()
                    defer { accessibilityElement.close() }
                    return try serializedAccessibilityData(from: accessibilityElement, keys: [.type, .pid])
                }
            }
        }
    }

    /// What names the application root, its frame and its process; each key costs one round trip per element.
    static let frameKeys: Set<FBAXKeys> = [.frameDict, .type, .pid]

    /// One point read with no retry and no recovery, for describe-ui's probe, which must stay quick.
    static func probeAccessibilityJSONData(from target: FBSimulator, at point: AccessibilityPoint) async throws -> Data {
        try await SimulatorReads.turn(at: target.udid) { _ in
            let accessibilityElement = try await target.accessibilityElement(at: point.cgPoint)
            defer { accessibilityElement.close() }
            return try serializedAccessibilityData(from: accessibilityElement, keys: TraitsRequest.process.keys)
        }
    }

    /// Just the hit-test of a point read; the element stays open until it is serialised or closed.
    static func pointElement(from target: FBSimulator, at point: AccessibilityPoint) async throws -> FBAccessibilityElement {
        try await SimulatorReads.turn(at: target.udid) { _ in try await sampledElement(from: target, at: point) }
    }

    /// `pointElement` inside a turn its caller holds, so many can be made at once and alongside a tree read.
    nonisolated static func sampledElement(from target: FBSimulator, at point: AccessibilityPoint) async throws -> FBAccessibilityElement {
        try await target.accessibilityElement(at: point.cgPoint)
    }

    /// Serialising is one thread's work: the platform elements share state, so two at once crash.
    static func serialized(_ element: FBAccessibilityElement, keys: Set<FBAXKeys>) throws -> Data {
        try serializedAccessibilityData(from: element, keys: keys)
    }

    /// Enough of a point read to tell whether the tree already lists what answered, at about a third of the round trips.
    static let identityKeys: Set<FBAXKeys> = [.label, .frame, .frameDict, .uniqueID, .type, .role, .pid]

    /// Reads `point` again while it answers with an empty screen-sized group; one from a process outside `appPIDs` is that process's view, so it is the answer.
    static func retryingTransientPointFallback(
        at point: AccessibilityPoint,
        appPIDs: Set<Int> = [],
        maximumAttempts: Int = 5,
        onEmpty: @MainActor () -> Void = {},
        fetch: @MainActor () async throws -> Data,
        wait: @MainActor (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) async throws -> Data {
        precondition(maximumAttempts > 0)
        var latestData: Data?
        for attempt in 0..<maximumAttempts {
            let data = try await fetch()
            latestData = data
            if try !isTransientPointFallback(in: data, at: point, appPIDs: appPIDs) {
                return data
            }
            onEmpty()
            if attempt < maximumAttempts - 1 {
                try await wait(.milliseconds(50 * (1 << attempt)))
            }
        }
        guard let latestData else {
            throw CLIError(errorDescription: "Accessibility element at the requested point could not be serialized.", reason: .treeReadFailed)
        }
        return latestData
    }

    private static func fetchFrontmostAccessibilityInfoJSONData(from target: FBSimulator) async throws -> Data {
        let data = try await readingFrontmostTree(onEmpty: { AccessibilityHold.readCameBackEmpty(udid: target.udid) }) { keys in
            // IDB's former `accessibilityElements(withNestedFormat:)` API also serialized the
            // frontmost application internally. This explicit handle API preserves that scope.
            let accessibilityElement = try await target.accessibilityElementForFrontmostApplication()
            defer { accessibilityElement.close() }
            return try serializedAccessibilityData(from: accessibilityElement, keys: keys)
        }
        guard warnsWhenEmpty else { return data }
        if try containsAccessibilityDescendant(in: data) {
            SimulatorRebootHint().treeRead(udid: target.udid)
        } else if let listing = await DoctorProbes.runningAppListing(udid: target.udid), let app = SimLaunchctl.likelyForeground(listing) {
            Console.current.notice(emptyTreeNotice(app, udid: target.udid, advice: SimulatorRebootHint().advice(udid: target.udid, kind: .emptyTree)))
        }
        return data
    }

    /// An agent reads the doctor's detail and hint as one `Warning:` line; a person the cause in a few words and the relaunch to try.
    nonisolated static func emptyTreeNotice(_ app: SimLaunchctl.App, udid: String, advice: RebootAdvice = .rebootOnce) -> Notice {
        let hint = DoctorRules.emptyTreeHint(app, udid: udid, advice: advice)
        let relaunch = DoctorRules.relaunchCommand(app, udid: udid)
        let person = switch advice {
        case .rebootOnce: "\(app.bundleID) is running but its accessibility tree is empty; relaunch it, or reboot the simulator once if that fails"
        case .rebootDidNotHelp: "\(app.bundleID) is running but its accessibility tree is empty, as before the last reboot; relaunch it, then run \(RebootAdvice.doctorCommand(udid))"
        }
        return .warning(person, agent: "\(DoctorRules.emptyTreeDetail(app)). \(hint)", try: relaunch)
    }

    /// Reads until the tree has a descendant, `attempts` times at most; when all asked for traits and came back empty, one read without them decides, once per process.
    static func readingFrontmostTree(
        attempts: Int = 5,
        traits request: TraitsRequest? = nil,
        onEmpty: @MainActor () -> Void = {},
        fetch: @MainActor (_ keys: Set<FBAXKeys>) async throws -> Data,
        wait: @MainActor (Duration) async throws -> Void = { duration in try await Task.sleep(for: duration) }
    ) async throws -> Data {
        let traits = request ?? .process
        var latestData: Data?
        for attempt in 0..<attempts {
            let keys = traits.keys
            let data = try await fetch(keys)
            latestData = data
            if try containsAccessibilityDescendant(in: data) {
                traits.readFull(with: keys)
                return data
            }
            onEmpty()
            if attempt < attempts - 1 {
                try await wait(.milliseconds(50 * (1 << attempt)))
            }
        }
        guard let latestData else {
            throw CLIError(errorDescription: "Accessibility hierarchy could not be serialized.", reason: .treeReadFailed)
        }
        guard traits.triesWithoutTraits else { return latestData }
        let started = ProcessInfo.processInfo.systemUptime
        let plain = try await fetch(accessibilityOutputKeys.subtracting([.traits]))
        let full = try containsAccessibilityDescendant(in: plain)
        traits.triedWithoutTraits(full: full)
        Timings.record("accessibility-without-traits", seconds: ProcessInfo.processInfo.systemUptime - started)
        return full ? plain : latestData
    }

    /// How long a starting simulator gets to answer, measured from the first try, however fast a try fails.
    static let startupWindow: TimeInterval = 2

    /// A simulator can take over 5 s to open the session a read starts with, or have no screen to answer just after a boot, and a later try works.
    /// It is tried again 1 s after each failure while `startupWindow` has not passed, at least twice and at most three times; then it fails, naming the fix.
    static func retryingStartupFailure<T>(
        simulatorUDID: String,
        frontmost: Bool,
        logger: OffsiderLogger,
        sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        operation: @MainActor () async throws -> T
    ) async throws -> T {
        let started = now()
        var tries = 0
        while true {
            tries += 1
            if tries > 1 { SimulatorReads.triesAgain(at: simulatorUDID) }
            do {
                return try await operation()
            } catch where isStartupFailure(error, frontmost: frontmost) {
                guard tries < 3, tries < 2 || now() - started < startupWindow else { throw AccessibilityStartupFailure(simulatorUDID: simulatorUDID) }
                // The next try sets up its own session, as one that trusted a held session may have missed the start.
                await AccessibilityHold.readCameBackEmpty(udid: simulatorUDID)
                logger.info().log("The simulator's accessibility service did not answer; retrying")
                try await sleep(.seconds(1))
            }
        }
    }

    /// idb's bootstrap errors for a session not created, or an accessibility load never answered, in time; for a whole-screen read, also no answer at all, which a point read gets for a bad point.
    static func isStartupFailure(_ error: Error, frontmost: Bool) -> Bool {
        if frontmost, case FBAccessibilityError.noTranslationObject = error { return true }
        return errorChain(from: error).contains { $0.domain == "com.facebook.FBSimulatorControl.AccessibilityBootstrap" && [4, 8].contains($0.code) }
    }

    static func retryingAfterTestManagerRecovery<T>(
        simulatorUDID: String,
        logger: OffsiderLogger,
        dependencies: AccessibilityRecoveryDependencies,
        operation: @MainActor () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch {
            guard shouldRecoverTestManagerDaemon(from: error) else {
                throw error
            }
            logger.info().log("Accessibility transport failed; restarting testmanagerd and retrying once")
            SimulatorReads.triesAgain(at: simulatorUDID)
            try await recoverTestManagerDaemon(
                simulatorUDID: simulatorUDID,
                dependencies: dependencies
            )
            SimulatorReads.triesAgain(at: simulatorUDID)
            return try await operation()
        }
    }

    static func shouldRecoverTestManagerDaemon(from error: Error) -> Bool {
        let errors = errorChain(from: error)
        let details = errors.flatMap { error in
            [
                error.domain,
                error.localizedDescription,
                error.localizedFailureReason,
                error.localizedRecoverySuggestion,
                error.userInfo[NSDebugDescriptionErrorKey] as? String,
            ].compactMap { $0?.lowercased() }
        }
        if details.contains(where: { normalizedErrorText($0) == "channel disconnected" }) {
            return true
        }
        let identifiesDTX = details.contains(where: { $0.contains("dtx") })
        let identifiesFileDescriptorExhaustion = errors.contains { error in
            error.code == 24
                || error.localizedDescription.localizedCaseInsensitiveContains("errno 24")
                || error.localizedDescription.localizedCaseInsensitiveContains("too many open files")
        }
        return identifiesDTX && identifiesFileDescriptorExhaustion
    }

    private static func normalizedErrorText(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func recoverTestManagerDaemon(
        simulatorUDID: String,
        dependencies: AccessibilityRecoveryDependencies
    ) async throws {
        let arguments = [
            "simctl",
            "spawn",
            simulatorUDID,
            "launchctl",
            "kickstart",
            "-k",
            "user/foreground/com.apple.testmanagerd",
        ]
        let status = try await dependencies.runProcess(
            URL(fileURLWithPath: "/usr/bin/xcrun"),
            arguments,
            3
        )
        guard status == 0 else {
            throw dependencies.rebootHint.error(
                "Offsider could not restore accessibility automation for simulator \(simulatorUDID).",
                udid: simulatorUDID, reason: .treeReadFailed
            )
        }
        try await dependencies.wait(.milliseconds(250))
    }

    private static func errorChain(from error: Error) -> [NSError] {
        var errors: [NSError] = []
        var current: NSError? = error as NSError
        var visited: Set<ObjectIdentifier> = []
        while let next = current, visited.insert(ObjectIdentifier(next)).inserted {
            errors.append(next)
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return errors
    }

    /// Through `ProcessCapture`, so the child gets the Apple tool allow-list of this environment, never all of it.
    static func runProcess(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval
    ) async throws -> Int32 {
        do {
            return try await ProcessCapture.run(executable: executableURL.path, arguments: arguments, timeout: timeout).status
        } catch is ProcessCaptureTimeoutError {
            throw CLIError(errorDescription: "Offsider timed out while restoring accessibility automation.", reason: .treeReadFailed)
        }
    }

    private static func serializedAccessibilityData(from accessibilityElement: FBAccessibilityElement, keys: Set<FBAXKeys>) throws -> Data {
        let response = try accessibilityElement.serialize(
            with: FBAccessibilityRequestOptions(
                nestedFormat: true,
                keys: keys
            )
        )
        return try serializeAccessibilityInfo(response.elements)
    }

    static func containsAccessibilityDescendant(in data: Data) throws -> Bool {
        let object = try JSONSerialization.jsonObject(with: data)
        let roots: [[String: Any]]
        if let array = object as? [[String: Any]] {
            roots = array
        } else if let root = object as? [String: Any] {
            roots = [root]
        } else {
            return false
        }
        return roots.contains { root in
            guard let children = root["children"] as? [Any] else { return false }
            return !children.isEmpty
        }
    }

    static func isTransientPointFallback(in data: Data, at point: AccessibilityPoint, appPIDs: Set<Int> = []) throws -> Bool {
        let object = try JSONSerialization.jsonObject(with: data)
        let root: [String: Any]?
        if let dictionary = object as? [String: Any] {
            root = dictionary
        } else if let dictionaries = object as? [[String: Any]], dictionaries.count == 1 {
            root = dictionaries.first
        } else {
            root = nil
        }
        let meaningfulKeys = [
            "AXLabel",
            "AXUniqueId",
            "AXIdentifier",
            "AXValue",
            "title",
            "help",
            "custom_actions",
            "children",
        ]
        guard let root,
              !meaningfulKeys.contains(where: { hasMeaningfulValue(root[$0]) }) else {
            return false
        }
        if !appPIDs.isEmpty, let pid = (root["pid"] as? NSNumber)?.intValue, !appPIDs.contains(pid) {
            return false
        }

        let decoder = JSONDecoder()
        let element: AccessibilityElement
        if let decoded = try? decoder.decode(AccessibilityElement.self, from: data) {
            element = decoded
        } else if let decoded = try? decoder.decode([AccessibilityElement].self, from: data),
                  let first = decoded.first,
                  decoded.count == 1 {
            element = first
        } else {
            return false
        }

        guard element.type == "Group",
              element.role == "AXGroup",
              element.normalizedLabel == nil,
              element.normalizedUniqueId == nil,
              element.normalizedValue == nil,
              element.children?.isEmpty != false,
              let frame = element.frame else {
            return false
        }
        return isScreenSized(x: frame.x, y: frame.y, width: frame.width, height: frame.height, holding: point)
    }

    /// `isTransientPointFallback` for a point answer already read into a node.
    nonisolated static func isTransientPointFallback(_ hit: UINode, at point: AccessibilityPoint) -> Bool {
        guard hit.role == .group || hit.role == .other, hit.normalizedLabel == nil, hit.normalizedID == nil, hit.normalizedValue == nil, hit.children.isEmpty,
              let frame = hit.frame else { return false }
        return isScreenSized(x: frame.x, y: frame.y, width: frame.width, height: frame.height, holding: point)
    }

    /// A frame from the screen's corner, as big as a screen, around `point`.
    nonisolated private static func isScreenSized(x: Double, y: Double, width: Double, height: Double, holding point: AccessibilityPoint) -> Bool {
        abs(x) < 1 && abs(y) < 1
            && point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
            && min(width, height) >= 300
            && max(width, height) >= 600
    }

    private static func hasMeaningfulValue(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull:
            return false
        case let string as String:
            return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let array as [Any]:
            return !array.isEmpty
        case let dictionary as [String: Any]:
            return !dictionary.isEmpty
        default:
            return true
        }
    }

    static func serializeAccessibilityInfo(_ accessibilityInfo: Any) throws -> Data {
        guard accessibilityInfo is [String: Any] || accessibilityInfo is [[String: Any]] else {
            throw CLIError(errorDescription: "Offsider received an unsupported accessibility response from the simulator.", reason: .treeReadFailed)
        }
        return try JSONSerialization.data(withJSONObject: accessibilityInfo, options: [.prettyPrinted])
    }

    // This key set preserves the legacy public JSON schema; update it only with explicit schema coverage.
    static let accessibilityOutputKeys: Set<FBAXKeys> = [
        .label,
        .frame,
        .value,
        .uniqueID,
        .type,
        .title,
        .frameDict,
        .help,
        .enabled,
        .customActions,
        .role,
        .roleDescription,
        .subrole,
        .contentRequired,
        .pid,
        .traits,
        .focused,
    ]
}

/// Whether simulator reads ask for traits (which carry Selected): some Xcode versions empty the tree for them, so a full read without them turns them off.
@MainActor
final class TraitsRequest {
    static let process = TraitsRequest()

    private(set) var skipsTraits = false
    /// Set by a full read with traits, which proves them safe, or by the one read without them.
    private var settled = false

    var keys: Set<FBAXKeys> {
        skipsTraits ? AccessibilityFetcher.accessibilityOutputKeys.subtracting([.traits]) : AccessibilityFetcher.accessibilityOutputKeys
    }

    var triesWithoutTraits: Bool { !settled }

    func readFull(with keys: Set<FBAXKeys>) {
        if keys.contains(.traits) { settled = true }
    }

    func triedWithoutTraits(full: Bool) {
        settled = true
        skipsTraits = full
    }
}
