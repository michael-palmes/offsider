import ArgumentParser
import Foundation
import OffsiderCore

/// After a failure that an off or locked Android screen explains, says so with `offsider wake` as the hint.
/// The failure keeps its reason and exit code, except a front-app refusal: there the screen is the cause, and what Android keeps in front of it says nothing.
enum ScreenStateHint {
    static let reasons: Set<FailureReason> = [.selectorNotFound, .selectorFilteredByType, .targetOffScreen, .noWindow, .notVerified, .conditionNotMet]

    /// One state read, only after these failures on a command that drove one Android device; a probe failure leaves `error` as it was.
    /// On a usable screen, `no_window` with an app in front (one foreground read) is `app_not_responding`.
    /// `wait`, `assert` and `screenshot --compare` have printed their own failure, so they get a `Note:` line on stderr instead.
    @MainActor
    static func annotate(
        _ error: any Error,
        routes: [DeviceRouter.Route],
        store: any UnlockCodeStoring = KeychainUnlockCodeStore(),
        ledger: UnlockAttemptLedger = UnlockAttemptLedger(),
        note: (String) -> Void = { writeNote($0) }
    ) async -> any Error {
        if let reported = error as? ReportedFailure {
            let inner = await annotate(reported.underlying, routes: routes, store: store, ledger: ledger, note: note)
            return inner is ScreenStateFailure ? ReportedFailure(underlying: inner, exitCode: reported.exitCode) : error
        }
        if let exit = error as? ExitCode, exit.rawValue == OffsiderExitCode.unverified.rawValue {
            if let state = await screenState(routes, store: store, ledger: ledger), !state.reading.isUsable {
                note("Note: " + state.sentence)
            }
            return error
        }
        guard let failure = error as? any OffsiderFailure, reasons.contains(failure.reason) || error.isOtherAppInFront,
              let state = await screenState(routes, store: store, ledger: ledger) else {
            return error
        }
        guard state.reading.isUsable else {
            return ScreenStateFailure(underlying: failure, sentence: state.sentence, hint: state.fix.hint, screenIsCause: error.isOtherAppInFront)
        }
        guard failure.reason == .noWindow, let package = await AppNotResponding.frontApp(on: state.route, awake: state.reading) else { return error }
        return AppNotResponding.failure(package: package, route: state.route)
    }

    struct State {
        let route: DeviceRouter.Route
        let name: String
        let reading: AwakeReading
        let fix: Fix

        var sentence: String { ScreenStateHint.sentence(name: name, reading: reading, fix: fix) }

        /// A PIN, pattern or password with no saved code Offsider may type; a dark screen, a swipe and a screen saver are an agent's own `wake`.
        var needsPerson: Bool { fix.needsPerson(reading) }
    }

    /// After a command has sent an app's start to an Android device: `device_locked` when a lock screen, a screen saver or a dark screen is in front of it.
    /// `ready` is what the start's own round trip read; anything but true reads the state once more, so a screen still clearing passes and the failure names what is there now.
    /// `sent` opens the message, as in `Launched com.example.app`, and `app` is what was started: another app in front over a lock screen still up, such as an alarm, fails too.
    @MainActor
    static func requireUsable(
        after sent: String, app: String, ready: Bool?, on route: DeviceRouter.Route, records: UnlockRecords = .current, note: (String) -> Void = { writeNote($0) },
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        guard route.device.platform == .android, ready != true else { return }
        let serial = route.device.rawValue
        var state = await screenState([route], store: records.store, ledger: records.ledger)
        if let seen = state, seen.reading.isUsable {
            guard seen.reading.coveredLock != .hidden else { return }
            if let front = await appOverLock(seen, started: app) {
                await DeviceActivityLedger.current.recordInput(on: route.device)
                throw await overLock(front, after: sent, on: route, reading: seen.reading, records: records)
            }
            guard let back = try await lockComingBack(from: seen, records: records, sleep: sleep) else { return }
            state = back
        }
        guard state != nil || ready == false else {
            return note("Note: \(sent), but Offsider could not read whether the screen of \(serial) is on and unlocked. Run `offsider doctor --device \(serial)`.")
        }
        await DeviceActivityLedger.current.recordInput(on: route.device)
        guard let state else {
            let wake = "offsider wake --device \(serial)"
            throw CLIError(
                errorDescription: "\(sent), but the screen of \(serial) is off or locked, so input and screen reads do not reach the app. Run `\(wake)`, then retry.",
                reason: .deviceLocked, hint: wake, asksPerson: false
            )
        }
        ErrorReporter.noteDeviceName(state.name)
        throw CLIError(
            errorDescription: "\(sent), but \(sentence(name: state.name, reading: state.reading, fix: state.fix, opening: false))",
            reason: .deviceLocked, hint: state.fix.hint, asksPerson: state.needsPerson
        )
    }

    /// The same for an app or link start, which fails as the timeout it was when `am start` gave up behind a screen that has cleared since.
    @MainActor
    static func requireUsable(
        after sent: String, launch: AppLaunch, on route: DeviceRouter.Route, records: UnlockRecords = .current, note: (String) -> Void = { writeNote($0) }
    ) async throws {
        try await requireUsable(after: sent, app: launch.app, ready: launch.screenReady, on: route, records: records, note: note)
        if let unfinished = launch.unfinished { throw unfinished }
    }

    /// Android goes on calling the lock screen covered for a moment after an alarm over it gives way to the started app, which then looks like an app shown over the lock. Watches that settle: the lock screen once it is back, nil when it has gone or stays covered.
    @MainActor
    private static func lockComingBack(from covered: State, records: UnlockRecords, sleep: (Duration) async throws -> Void) async throws -> State? {
        var latest = covered
        let settled = try await LockScreenWatch.settle(covered.reading, sleep: sleep) {
            guard let state = await screenState([covered.route], store: records.store, ledger: records.ledger) else { return nil }
            latest = state
            return state.reading
        }
        return settled.isUsable ? nil : latest
    }

    /// The app in front over a lock screen that is still up; nil when the lock screen has gone, the started app is in front, or the app in front cannot be read. A permission dialog is the started app's own question, so it is never put down to the lock.
    @MainActor
    private static func appOverLock(_ state: State, started app: String) async -> String? {
        guard state.reading.coveredLock != .hidden, let front = await frontPackage(on: state.route.device, backend: state.route.backend) else { return nil }
        return front == app || SystemAppDenyList.isPermissionDialog(front, platform: .android) ? nil : front
    }

    @MainActor
    static func frontPackage(on device: DeviceID, backend: any DeviceBackend) async -> String? {
        guard let foreground = backend as? any ForegroundReading, let top = (try? await foreground.foreground(on: device))?.top else { return nil }
        return AppNotResponding.package(of: top)
    }

    /// `wake` sends nothing while an app covers the lock screen, so closing that app is the first step: an agent's on an emulator or a test device, else a person's.
    @MainActor
    private static func overLock(_ front: String, after sent: String, on route: DeviceRouter.Route, reading covered: AwakeReading, records: UnlockRecords) async -> CLIError {
        let reading = covered.uncovered
        guard let backend = route.backend as? any AwakeControlling else { return CLIError(errorDescription: "\(sent), but \(front) is in front of it.", reason: .deviceLocked) }
        let state = await state(of: route, reading: reading, backend: backend, store: records.store, ledger: records.ledger)
        ErrorReporter.noteDeviceName(state.name)
        return closeFirst(
            front, cause: "\(sent), but \(front) is in front of it, over the \(reading.lockScreenName) of \(state.name), so input and screen reads do not reach the app.",
            serial: route.device.rawValue, fix: state.fix, needsPerson: state.needsPerson || !route.isWhole
        )
    }

    static func closeFirst(_ front: String?, cause: String, serial: String, fix: Fix, needsPerson: Bool) -> CLIError {
        CLIError(
            errorDescription: "\(cause) Close \(front ?? "that app") first. \(fix.text)",
            reason: .deviceLocked, hint: needsPerson ? fix.hint : "offsider describe-ui --device \(serial)",
            ask: "Can you close the app over the lock screen on \(PersonAsk.devicePlaceholder) and unlock it?", asksPerson: needsPerson
        )
    }

    /// Runs `start`, and says so when a lock is why Android found nothing to open: until a phone's first unlock since it started up, Android hides almost every app's screens, so the app and the link are not at fault.
    /// `doing` completes `Could not`, as in `launch com.example.app`. Any other failure, a phone unlocked since, and a state that cannot be read keep the start's own error.
    @MainActor
    static func starting<T>(_ doing: String, on route: DeviceRouter.Route, records: UnlockRecords = .current, _ start: () async throws -> T) async throws -> T {
        do {
            return try await start()
        } catch where foundNothing(error) {
            guard route.device.platform == .android, let backend = route.backend as? any AwakeControlling & FirstUnlockReading,
                  var reading = try? await backend.firstUnlockState(on: route.device) else { throw error }
            let waiting = reading.userUnlocked == false && reading.credential != "none"
            guard waiting || reading.userUnlocked == nil && reading.lockScreen == .secure else { throw error }
            // An alarm over the lock screen, or a dark panel, changes nothing here: only an unlock helps.
            reading.screen = .on
            reading.lockScreen = .secure
            let state = await state(of: route, reading: reading, backend: backend, store: records.store, ledger: records.ledger)
            ErrorReporter.noteDeviceName(state.name)
            let cause = waiting
                ? "\(state.name) has not been unlocked since it started up, so Android cannot open its apps yet"
                : "\(state.name) is showing its \(reading.credentialName) lock screen, and Android opens few apps until the first unlock after it starts up"
            throw CLIError(errorDescription: "Could not \(doing): \(cause). \(state.fix.text)", reason: .deviceLocked, hint: state.fix.hint, asksPerson: state.needsPerson)
        }
    }

    /// No launcher, no screen for a link, or no scheme that opens a dev client.
    private static func foundNothing(_ error: any Error) -> Bool {
        if let error = error as? AppLifecycleError { return error.kind == .noLauncher || error.kind == .linkNotHandled }
        if let error = error as? ExpoDevClientError { return error.kind == .noScheme || error.kind == .writeFailed }
        return false
    }

    @MainActor
    private static func screenState(_ routes: [DeviceRouter.Route], store: any UnlockCodeStoring, ledger: UnlockAttemptLedger) async -> State? {
        guard routes.count == 1, let route = routes.first, route.device.platform == .android,
              let backend = route.backend as? any AwakeControlling,
              let reading = try? await backend.awakeState(on: route.device) else {
            return nil
        }
        return await state(of: route, reading: reading, backend: backend, store: store, ledger: ledger)
    }

    /// The reading, the device named as `wake` names it (one listing when the command read none) and the step that clears the screen.
    @MainActor
    private static func state(
        of route: DeviceRouter.Route, reading: AwakeReading, backend: any AwakeControlling, store: any UnlockCodeStoring, ledger: UnlockAttemptLedger
    ) async -> State {
        let serial = route.device.rawValue
        var listed = backend.listedName(of: route.device)
        if !reading.isUsable, listed == nil, let booted = try? await route.backend.requireBootedDevice(route.device) {
            listed = booted.name
        }
        // An emulator's code is kept under its AVD name, a phone's under its serial.
        var key: String? = serial
        if case .androidSerial = DeviceIDClassifier.classify(serial) { key = listed == serial ? nil : listed }
        let name = DeviceName.android(serial: serial, listed: listed, maker: reading.maker)
        let step = fix(serial: serial, reading: reading, codeKey: key, store: store, ledger: ledger)
        return State(route: route, name: name, reading: reading, fix: step)
    }

    /// What clears the screen, and the command a hint names.
    struct Fix: Equatable {
        let text: String
        let hint: String?
        /// The step is `wake --unlock` typing a saved code, which an agent runs itself.
        var typesSavedCode = false

        func needsPerson(_ reading: AwakeReading) -> Bool {
            reading.screen == .on && reading.lockScreen == .secure && (!typesSavedCode || ManagedGate.refusal(.allowUnlockCodes) != nil)
        }
    }

    /// `wake` lights a dark screen and clears a swipe; a PIN or password needs its saved code typed, or a person, so `wake` alone would only loop.
    static func fix(serial: String, reading: AwakeReading, codeKey: String?, store: any UnlockCodeStoring, ledger: UnlockAttemptLedger) -> Fix {
        let wake = "offsider wake --device \(serial)"
        guard reading.screen == .on, reading.lockScreen == .secure else { return Fix(text: "Run `\(wake)`, then retry.", hint: wake) }
        let key = codeKey ?? serial
        // Attributes only, so the code itself is never read.
        let saved = (try? store.hasCode(for: key)) ?? false
        let report = LockReport(reading, savedCode: saved, lastAttempt: ledger.lastAttempt(key))
        let unlock = "offsider wake --unlock --device \(serial)"
        let hint = reading.credential == "pattern" ? nil : saved && report.blockingAttempt == nil ? unlock : UnlockCodeScreen.setCommand(key)
        return Fix(text: report.unlockHint(deviceID: serial, codeKey: key), hint: hint, typesSavedCode: report.typesSavedCode)
    }

    /// `opening` is false where the sentence carries on from another clause.
    static func sentence(name: String, reading: AwakeReading, fix: Fix, opening: Bool = true) -> String {
        let state: String
        switch (reading.screen, reading.lockScreen) {
        case (.on, .secure): state = "\(name) is showing its \(reading.credentialName) lock screen"
        case (.on, _): state = "\(name) is showing its lock screen"
        case (.dreaming, _): state = "\(name) is showing a screen saver"
        case (.off, _), (.dozing, _): state = "\(opening ? "The" : "the") screen of \(name) is off"
        }
        return "\(state), so input and screen reads do not reach the app. \(fix.text)"
    }

    static func writeNote(_ line: String) {
        Console.current.notice(notice(line))
    }

    /// The note `annotate` wrote, unchanged for an agent; a person reads its first sentence and the command as a `Try` line.
    static func notice(_ line: String) -> Notice {
        let prefix = "Note: "
        let sentence = line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : line
        let (cause, _) = TerminalText.firstSentence(sentence)
        // The command is the sentence's own last span, so a device name holding backticks never stands in for it.
        let run = "Run `"
        let command = sentence.range(of: run, options: .backwards).flatMap { start in
            sentence[start.upperBound...].firstIndex(of: "`").map { String(sentence[start.upperBound..<$0]) }
        }
        return .note(command == nil ? sentence : cause, agent: sentence, mark: .lock, see: command, label: "Try")
    }
}

struct ScreenStateFailure: LocalizedError, UserFacingError, OffsiderFailure {
    let underlying: any OffsiderFailure
    let sentence: String
    let hint: String?
    var screenIsCause = false

    var reason: FailureReason { screenIsCause ? .screenOff : underlying.reason }
    var failureMessage: String { screenIsCause ? sentence : "\(underlying.failureMessage) \(sentence)" }
    var ask: String? { underlying.ask }
    var candidates: [FailureCandidate] { underlying.candidates }
    var userFacingDescription: String { failureMessage }
    var errorDescription: String? { failureMessage }
}
