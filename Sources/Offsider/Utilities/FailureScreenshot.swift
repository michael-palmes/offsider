import ArgumentParser
import Foundation
import OffsiderCore

/// `--screenshot-on-fail`: one capture when a check fails, masked as `screenshot` masks it and recorded into any run; never on success, never unmasked.
@MainActor
enum FailureScreenshot {
    nonisolated static let help = "On failure, save one masked screenshot (password fields and every mask painted, into the run when one is recording) and put its path in the JSON error."

    static var taken = false

    /// Captures once on `route`, else the command's last device; nil, with a warning, when no masked image can be written.
    static func take(on route: DeviceRouter.Route? = nil, scope: CommandScope = .current) async -> String? {
        guard !taken, let route = route ?? scope.routes.last else { return nil }
        taken = true
        EvidenceRecorder.current.recordFailureScreenshot()
        do {
            let shot = try Screenshot.parse(["--device", route.device.rawValue, "--mask-secure"])
            let masks = try shot.masksWithRunDefaults(try shot.maskPlan(), device: route.device)
            let request = try shot.request()
            let watchdog = DeviceWatchdog()
            let standing = try MaskConfigs.current()?.config.plan
            if (standing.map(masks.union) ?? masks).needsTree { try await watchdog.guardingTreeStart(on: route) }
            let report = try await watchdog.guardingRead(of: route.device, extra: DeviceClaims.current.longestWait) {
                try await shot.take(request, on: route, masks: masks)
            }
            ErrorReporter.failureScreenshot = report.path
            scope.audit.noteFailureScreenshot()
            return report.path
        } catch {
            let reason = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
            Console.current.notice(.warning("No failure screenshot: \(reason)", agent: "No failure screenshot was saved: \(reason)"))
            return nil
        }
    }

    /// Runs `work`; when it throws anything but an exit already reported, takes the screenshot first.
    static func onThrow<T>(_ enabled: Bool, on route: DeviceRouter.Route, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            if enabled, !(error is ExitCode), !(error is MaskUnprovable) { _ = await take(on: route) }
            throw error
        }
    }
}
