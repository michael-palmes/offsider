import ArgumentParser
import Foundation
import OffsiderCore

/// `--wait-for` on `app launch` and `app open`: after the start, wait for an element as `wait --id` does, so the next command finds a usable screen.
struct LaunchReadyOption: ParsableArguments {
    @Option(name: .customLong("wait-for"), help: ArgumentHelp("Then wait until the element with this accessibility id is on screen and holds still, as `wait --id` does; exit 5 at --timeout.", valueName: "id"))
    var waitFor: String?

    @Option(name: .customLong("timeout"), help: ArgumentHelp("With --wait-for, give up after this many seconds, from 0 to \(Wait.maximumSeconds) (default 10).", valueName: "seconds"))
    var timeout: Double?

    func validate() throws {
        if let waitFor, waitFor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ValidationError("--wait-for needs the element's accessibility id.")
        }
        guard let timeout else { return }
        guard waitFor != nil else { throw ValidationError("--timeout applies to --wait-for only.") }
        guard (0...Double(Wait.maximumSeconds)).contains(timeout) else {
            throw ValidationError("--timeout must be from 0 to \(Wait.maximumSeconds) seconds; got \(timeout).")
        }
    }

    /// The `wait` that `--wait-for` runs on `device` for `app`; nil without `--wait-for`.
    func wait(device: DeviceID, app: String) throws -> Wait? {
        guard let waitFor else { return nil }
        return try Wait.parse(["--id", waitFor, "--timeout", String(timeout ?? 10), "--app", app, "--device", device.rawValue])
    }

    struct Ready {
        let wait: Wait
        let outcome: WaitOutcome
        let id: String
        /// The redacted `✗` line and nearest element when the wait was not met.
        var failure: String? = nil
        var hint: String? = nil

        var report: AppReport.Ready {
            AppReport.Ready(id: id, met: outcome.met, milliseconds: Int((outcome.elapsed * 1000).rounded()), failure: failure, hint: hint)
        }

        /// `Ready: --id 'home' on screen after 1.2 s`, for the launch's own output; nil when it was not met.
        var line: String? {
            guard outcome.met else { return nil }
            return "Ready: --id '\(id)' on screen after \(WaitLoop.seconds(outcome.elapsed))"
        }
    }

    /// Waits on `route` once the app has started; nil without `--wait-for`.
    @MainActor
    func waitUntilReady(on route: DeviceRouter.Route, app: String) async throws -> Ready? {
        guard let waitFor, let wait = try wait(device: route.device, app: app) else { return nil }
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        let outcome = try await Console.current.progress("Waiting for --id '\(waitFor)'") {
            try await watchdog.guardingTreeStart(on: route)
            return try await watchdog.guarding(setupThen: wait.watchdogBound, of: route.device) { ready in
                try await wait.evaluate(on: route, logger: logger, probesOnMiss: true, notesOtherApp: true, onPrepared: ready)
            }
        }
        guard !outcome.met else { return Ready(wait: wait, outcome: outcome, id: waitFor) }
        let mask = try await AmbientMasks.shownMask(on: route)
        let shown = Wait.shown(outcome, mask: mask)
        let failure = mask.redactedText(wait.failureLine(shown, phone: route.device.isPhysicalAndroidDevice))
        return Ready(wait: wait, outcome: outcome, id: waitFor, failure: failure, hint: shown.nearMiss?.summary)
    }

    /// After the launch's output: a wait that timed out prints why on stderr and exits 5.
    @MainActor
    static func finish(_ ready: Ready?) throws {
        guard let ready, !ready.outcome.met else { return }
        Console.current.data((ready.failure ?? "") + "\n", to: .err)
        throw ExitCode(OffsiderExitCode.unverified.rawValue)
    }
}
