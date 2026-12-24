import Foundation
import OffsiderCore

/// Ends a warm session that may stay longer than a phone in personal use allows, once its device stops being a test device.
enum SessionIdleWatch {
    static let interval: Duration = .seconds(30)

    /// Returns at once for a session already within the limit; else asks a fresh policy every `interval` until it stops the session or is cancelled.
    @MainActor
    static func run(
        platform: DevicePlatform, key: String, idleSeconds: Int, gate: DevicePolicyGate, interval: Duration = interval,
        sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }, stop: @MainActor () -> Void
    ) async {
        guard idleSeconds > SessionIdleOption.limit(platform, testDevice: false) else { return }
        while !Task.isCancelled {
            await sleep(interval)
            guard !Task.isCancelled else { return }
            if await Task.detached(operation: { inPersonalUse(platform: platform, key: key, gate: gate) }).value { return stop() }
        }
    }

    /// Still allowed, but no longer as a test device; a device no longer allowed is the allowance check's to stop.
    static func inPersonalUse(platform: DevicePlatform, key: String, gate: DevicePolicyGate) -> Bool {
        let policy = gate.policy()
        guard case .allowed(let allowance) = policy.decision(platform: platform, key: key, now: gate.now()) else { return false }
        return !policy.drivesWhole(allowance)
    }
}
