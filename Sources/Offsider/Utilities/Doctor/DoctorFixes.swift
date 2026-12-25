import AppKit
import Darwin
import FBSimulatorControl
import Foundation
import OffsiderCore

/// The only changes `doctor --fix` makes; each one is safe to repeat.
@MainActor
enum DoctorFixes {
    static func apply(after run: DoctorRun, udid: String?) async -> [DoctorFixResult] {
        let deviceHub = await openDeviceHub(run.context)
        return [
            deviceHub,
            removeStaleBrokerDirectory(run.context),
            await unplugHardwareKeyboard(run.context, udid: udid, openedDeviceHub: deviceHub.outcome == .applied),
        ]
    }

    private static func openDeviceHub(_ context: DoctorContext) async -> DoctorFixResult {
        let action = "Open Device Hub"
        func result(_ outcome: DoctorFixResult.Outcome, _ detail: String) -> DoctorFixResult {
            DoctorFixResult(id: .deviceHub, action: action, outcome: outcome, detail: detail)
        }
        guard DoctorRules.isDeviceHubEra(xcodeMajor: context.xcodeMajor), let appPath = context.deviceHubAppPath else {
            return result(.skipped, "Only applies to Xcode 27 or later")
        }
        guard DoctorProbes.simulatorAppState() == .notRunning else {
            return result(.skipped, "Quit Simulator.app first")
        }
        switch DoctorProbes.deviceHubState(appPath: appPath).state {
        case .missing:
            return result(.skipped, "Device Hub is missing at \(appPath)")
        case .running:
            return result(.skipped, "Device Hub is already running")
        case .runningFromOtherXcode(let path):
            return result(.skipped, "Device Hub is running from another Xcode: \(path)")
        case .notRunning:
            break
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: configuration)
        } catch {
            return result(.failed, error.localizedDescription)
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if DoctorProbes.deviceHubState(appPath: appPath).state == .running {
                return result(.applied, "Opened Device Hub")
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return result(.failed, "Device Hub did not start within 5 s")
    }

    static func removeStaleBrokerDirectory(_ context: DoctorContext) -> DoctorFixResult {
        let path = context.brokerRootPath
        func result(_ outcome: DoctorFixResult.Outcome, _ detail: String) -> DoctorFixResult {
            DoctorFixResult(id: .brokerDirectory, action: "Remove the stale broker directory", outcome: outcome, detail: detail)
        }
        let state = DoctorProbes.brokerDirectoryState(path: path)
        guard DoctorRules.isBrokerDirectoryFixable(state) else {
            switch state {
            case .absent:
                return result(.skipped, "Nothing to remove")
            case .unsafe(let reason, _) where reason == BrokerDirectoryState.notADirectoryReason:
                return result(.skipped, "Not a directory; Offsider did not create it")
            case .unsafe:
                return result(.skipped, "Owned by another user; remove it as that user")
            case .healthy(let live, _, let unexpected) where !unexpected.isEmpty || live > 0:
                return result(.skipped, unexpected.isEmpty ? "A live broker is using it" : "Contains entries Offsider did not create")
            case .healthy:
                return result(.skipped, "Nothing stale to remove")
            }
        }
        if let blocker = removalBlocker(path: path) {
            return result(.skipped, blocker)
        }
        do {
            try FileManager.default.removeItem(atPath: path)
            return result(.applied, "Removed \(path); the next input command recreates it")
        } catch {
            return result(.failed, error.localizedDescription)
        }
    }

    /// Re-checks right before removal: only an owned directory holding broker files may go.
    private static func removalBlocker(path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return "Nothing to remove" }
        guard info.st_uid == getuid() else { return "Owned by another user; remove it as that user" }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return "Not a directory; Offsider did not create it" }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return "Cannot list its entries"
        }
        if entries.contains(where: { !BrokerEndpointNaming.isBrokerOwnedEntry($0) }) {
            return "Contains entries Offsider did not create"
        }
        let sockets = entries.filter { $0.hasSuffix(".\(BrokerEndpointNaming.socketExtension)") }
        if sockets.contains(where: { HIDBroker.liveness(endpoint: (path as NSString).appendingPathComponent($0)) == .alive }) {
            return "A live broker is using it"
        }
        return nil
    }

    struct HardwareKeyboard {
        var attached: () async -> Int?
        var unplug: () async throws -> Void
        var pause: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

        static func live(udid: String) -> HardwareKeyboard {
            HardwareKeyboard(attached: { await DoctorProbes.hardwareKeyboardFlag(udid: udid) }, unplug: {
                try await DoctorProbes.withTimeout(10, operation: "Unplugging the hardware keyboard") {
                    guard let simulator = try await cachedSimulator(udid: udid, logger: OffsiderLogger()) else { throw CLIError.deviceNotFound(id: udid) }
                    try await simulator.setSetting(.hardwareKeyboard, enabled: false)
                }
            })
        }
    }

    static let keyboardPoll: Duration = .milliseconds(200)
    static let keyboardPolls = 10

    /// Reads the keyboard again rather than trusting the first pass, as opening Device Hub may have just plugged one in.
    static func unplugHardwareKeyboard(
        _ context: DoctorContext, udid: String?, openedDeviceHub: Bool,
        claims: DeviceClaims = .current, keyboard: (String) -> HardwareKeyboard = HardwareKeyboard.live
    ) async -> DoctorFixResult {
        func result(_ outcome: DoctorFixResult.Outcome, _ detail: String) -> DoctorFixResult {
            DoctorFixResult(id: .simulatorKeyboard, action: "Unplug the hardware keyboard", outcome: outcome, detail: detail)
        }
        guard let udid else {
            return result(.skipped, "Requires --device")
        }
        guard DoctorRules.isDeviceHubEra(xcodeMajor: context.xcodeMajor) else {
            return result(.skipped, "Only applies to Xcode 27 or later")
        }
        guard context.simulatorBooted else {
            return result(.skipped, "Requires a booted simulator")
        }
        let keyboard = keyboard(udid)
        func reads(_ wanted: Bool, polls: Int) async -> Int? {
            var attached = await keyboard.attached()
            for _ in 1..<max(polls, 1) where attached.map({ ($0 != 0) != wanted }) ?? true {
                await keyboard.pause(keyboardPoll)
                attached = await keyboard.attached()
            }
            return attached
        }
        guard let attached = await reads(true, polls: openedDeviceHub ? keyboardPolls : 1) else {
            return result(.skipped, "Could not read whether a hardware keyboard is plugged in")
        }
        guard attached != 0 else {
            return result(.skipped, "No hardware keyboard is plugged in")
        }
        let key = DeviceLockKey(platform: .ios, id: udid)
        do {
            try await claims.claim(key)
        } catch {
            return result(.skipped, error.localizedDescription)
        }
        defer { claims.release(key) }
        do {
            try await keyboard.unplug()
        } catch {
            return result(.failed, error.localizedDescription)
        }
        guard await reads(false, polls: keyboardPolls) == 0 else {
            return result(.failed, "iOS still has a hardware keyboard plugged in")
        }
        return result(.applied, "Unplugged the hardware keyboard, so the on-screen one can show. \(DoctorRules.deviceWindowReplugs)")
    }
}
