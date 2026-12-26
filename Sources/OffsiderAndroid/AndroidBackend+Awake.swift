import Foundation
import OffsiderCore

extension AndroidBackend: ScreenSleeping {
    /// Sends nothing to a dark screen, then waits until it reads dark.
    public func sleepScreen(on id: DeviceID) async throws -> ScreenSleepOutcome {
        let before = try await awakeState(on: id)
        guard before.screen == .on else { return ScreenSleepOutcome(wasOn: false, sent: false) }
        _ = try await settingsShell(AndroidAwakeState.sleepKey, on: id.rawValue)
        for _ in 1...Self.wakePolls {
            try await host.sleep(Self.awakePollInterval)
            if try await awakeState(on: id).screen != .on { return ScreenSleepOutcome(wasOn: true, sent: true) }
        }
        throw AndroidError(.inputFailed, "The screen of \(id.rawValue) stayed on after the sleep key. Check the device, then retry.")
    }
}

extension AndroidBackend: AwakeControlling {
    static let awakePollInterval: Duration = .milliseconds(200)
    /// About 6 s on a phone, where each read takes about 0.2 s; some phones take over 3 s to turn their screen on.
    static let wakePolls = 16
    /// A screen still dark after this many polls gets the wake key once more.
    static let wakeResendPoll = 8
    /// A PIN, pattern or password lock screen stays up, so `wake` stops waiting once the screen has been on this many polls.
    static let securePolls = 3
    /// How long the lock screen may stay up after the last key before the code counts as wrong: a slow phone's first unlock since boot takes seconds, and only a wrong code waits it out.
    static let codeCheckWindow: Duration = .seconds(15)

    public func awakeState(on id: DeviceID) async throws -> AwakeReading {
        let output = try await settingsShell(AndroidAwakeState.readScript, on: id.rawValue)
        guard let reading = AndroidAwakeState.parse(output) else {
            throw AndroidError.awakeStateUnreadable(id.rawValue, output: output)
        }
        return reading
    }

    /// One round trip: the reading, the setting written, then read back.
    public func setStayAwake(_ on: Bool, on id: DeviceID) async throws -> (previous: AwakeReading, current: AwakeReading) {
        let output = try await settingsShell(AndroidAwakeState.setScript(on), on: id.rawValue, timeout: .seconds(15))
        guard let (before, after) = AndroidAwakeState.parseSet(output) else {
            throw AndroidError.awakeStateUnreadable(id.rawValue, output: output)
        }
        var current = before
        current.stayAwake = after
        return (before, current)
    }

    /// About 2 s for System UI's shade to give up focus after the collapse.
    static let shadePolls = 10

    /// Wakes and unlocks as `wakeScreen` does; then, on an unlocked screen, closes System UI's notification shade or quick settings on an emulator or a test device.
    public func wake(on id: DeviceID) async throws -> WakeOutcome {
        let outcome = try await wakeScreen(on: id)
        // A lock screen beneath an alarm keeps the focus in the shade's own window, with no shade open.
        guard outcome.current.isUsable, outcome.current.coveredLock == .hidden, try await closeShade(on: id.rawValue, settling: !outcome.sent.isEmpty) else { return outcome }
        return WakeOutcome(previous: outcome.previous, current: outcome.current, sent: outcome.sent + [WakeOutcome.shadeCollapse])
    }

    /// True once an open shade has closed; false when none was open. A phone in personal use is sent nothing: its refusal asks a person.
    func closeShade(on serial: String, settling: Bool = false) async throws -> Bool {
        guard try await windowFocus(serial)?.isShade == true else { return false }
        if settling {
            // The lock screen leaves through the same window, so focus just after an unlock is read once more.
            try await host.sleep(Self.awakePollInterval * 2)
            guard try await windowFocus(serial)?.isShade == true else { return false }
        }
        guard closesShade(serial) else { throw AndroidError.shadeOpen(serial, wakeCloses: false) }
        _ = try await settingsShell(AndroidWindowFocus.collapseShade, on: serial)
        for _ in 1...Self.shadePolls {
            try await host.sleep(Self.awakePollInterval)
            if try await windowFocus(serial)?.isShade != true { return true }
        }
        throw AndroidError.shadeStayedOpen(serial)
    }

    /// Sends nothing when the screen is on and unlocked; otherwise wakes it, dismisses the lock screen and waits for the result.
    private func wakeScreen(on id: DeviceID) async throws -> WakeOutcome {
        let before = try await awakeState(on: id)
        var current = before
        var sent: [String] = []
        if let (script, firstSent) = AndroidAwakeState.wakeScript(screenOn: before.screen == .on, lockScreen: before.lockScreen) {
            sent = firstSent
            _ = try await settingsShell(script, on: id.rawValue)
            current = try await waitUntilUsable(from: before, dismissed: sent.contains("dismiss-keyguard"), sent: &sent, on: id)
        }
        if current.isUsable, current.coveredLock != .hidden || !sent.isEmpty && current.hasCredential {
            current = try await LockScreenWatch.settle(current, sleep: host.sleep) { try await self.awakeState(on: id) }
            if !current.isUsable {
                current = try await waitUntilUsable(from: current, dismissed: false, sent: &sent, on: id)
            }
        }
        return WakeOutcome(previous: before, current: current, sent: sent)
    }

    private func waitUntilUsable(from reading: AwakeReading, dismissed: Bool, sent: inout [String], on id: DeviceID) async throws -> AwakeReading {
        let serial = id.rawValue
        var current = reading
        var dismissed = dismissed
        var securePolls = 0
        for poll in 1...Self.wakePolls {
            try await host.sleep(Self.awakePollInterval)
            current = try await awakeState(on: id)
            if current.isUsable { break }
            guard current.screen == .on else {
                if poll == Self.wakeResendPoll {
                    _ = try await settingsShell(AndroidAwakeState.wakeKey, on: serial)
                    sent.append("KEYCODE_WAKEUP")
                }
                continue
            }
            // A lock screen can appear only once the screen is on.
            if current.lockScreen != .hidden, !dismissed {
                _ = try await settingsShell("wm dismiss-keyguard", on: serial)
                sent.append("dismiss-keyguard")
                dismissed = true
            }
            if current.lockScreen == .secure {
                securePolls += 1
                if securePolls >= Self.securePolls { break }
            }
        }
        return current
    }

    /// Types nothing unless the helper runs and the lock screen is up with its PIN or password field focused, read again just before typing.
    /// The code goes as key events through the helper's socket (digits or characters, then Enter), never as a shell argument.
    public func enterUnlockCode(_ code: UnlockCode, on id: DeviceID, beforeTyping: @MainActor () throws -> Void) async throws -> UnlockAttempt {
        let serial = id.rawValue
        let helper = HelperInputDriver(session: try await helperForSecret(serial), uptime: host.uptime)
        guard try await codeFieldShowing(id) else { throw AndroidError.codeFieldMissing(serial) }
        let state = try await awakeState(on: id)
        guard state.screen == .on, state.lockScreen == .secure else { return UnlockAttempt(typed: false, reading: state) }
        try beforeTyping()
        try await helper.type([.text(code.text), .key(usage: AndroidAwakeState.enterUsage)])
        let deadline = host.uptime() + Self.codeCheckWindow
        var current = state
        repeat {
            try await host.sleep(Self.awakePollInterval)
            current = try await awakeState(on: id)
        } while (current.lockScreen == .secure || current.coveredLock == .secure) && host.uptime() < deadline
        return UnlockAttempt(typed: true, reading: current)
    }

    /// Up to three tree reads, asking for the code field between them: a fingerprint bouncer shows none.
    private func codeFieldShowing(_ id: DeviceID) async throws -> Bool {
        for attempt in 0..<3 {
            if attempt > 0 {
                _ = try await settingsShell("wm dismiss-keyguard", on: id.rawValue)
                try await host.sleep(.milliseconds(600))
            }
            do {
                let roots = try await readTree(id, point: nil).roots
                if AndroidAwakeState.lockScreenCodeField(in: roots) != nil { return true }
            } catch let error as AndroidError where error.kind == .noWindow {
                continue
            }
        }
        return false
    }
}
