import Foundation
import OffsiderCore

/// Records one command's captures into the caller's evidence run: numbered files and one manifest line each.
/// Bound per command in `main.swift`; the default records nothing, so in-process tests never touch a developer's run.
@MainActor
final class EvidenceRecorder {
    @TaskLocal static var current = EvidenceRecorder(environment: nil, command: "", arguments: [])

    struct Token: Hashable {
        fileprivate let id: Int
    }

    /// What a capture has done so far, for its manifest line.
    struct Entry {
        let start: Date
        /// When the file was reserved, which its name carries; the manifest's `time` then uses it too.
        var reservedAt: Date?
        let device: String?
        let platform: String?
        let deviceID: DeviceID?
        let kind: String
        var number: Int?
        var file: String?
        var output: String?
        var diff: String?
        var masked: Int?
        var skippedBeneath: Int?
        var maskUnproven: String?
        var changed: Bool?
        var expect: String?
        var entries: Int?
        var redacted: Int?
        var prompt: String?
        var button: String?
        var fields: [RunFieldOutcome]?
        var enrolled: Bool?
        var recovered: String?
    }

    /// Nil records nothing.
    private(set) var environment: EvidenceRunEnvironment?
    private let failureEnvironment: EvidenceRunEnvironment?
    /// The command path, such as `screenshot` or `batch`.
    let command: String
    /// The arguments after the command path, before redaction.
    let arguments: [String]

    private var lookups: [RunDevice?: Result<ActiveRun?, any Error>] = [:]
    private var notedEndedRun = false
    private var pending: [Int: Entry] = [:]
    private var nextID = 0

    nonisolated init(environment: EvidenceRunEnvironment?, failureEnvironment: EvidenceRunEnvironment? = nil, command: String, arguments: [String]) {
        self.environment = environment
        self.failureEnvironment = failureEnvironment
        self.command = command
        self.arguments = arguments
    }

    /// Commands that record into a run when one is active (video only reads its masks; `login` only `--fill`; `alert` and `biometric` write no file).
    static let recordingCommands = ["screenshot", "logs", "batch", "record-video", "stream-video", "swipe", "drag", "app prefs", "alert", "login", "biometric"]

    static func records(_ command: String) -> Bool {
        recordingCommands.contains(command) || command.hasPrefix("run ")
    }

    static func bound(to command: String, arguments: [String], environment: EvidenceRunEnvironment) -> EvidenceRecorder {
        EvidenceRecorder(environment: records(command) ? environment : nil, failureEnvironment: environment, command: command, arguments: arguments)
    }

    func recordFailureScreenshot() {
        environment = environment ?? failureEnvironment
    }

    nonisolated static func recordedArguments(_ arguments: [String], of command: String) -> [String]? {
        Unattended.typedTextCommands.contains(command) ? nil : SelectorRedaction.redacted(arguments, of: command).map { LogRedactor.redact($0).text }
    }

    /// The run `device`'s captures record into, found once per device; a run that cannot be read is an error, never no run, so no capture drops its masks.
    func run(for device: DeviceID?) throws -> ActiveRun? {
        guard let environment else { return nil }
        if lookups.isEmpty, case .off = environment.override { noteRunOff(in: environment) }
        let key = device.map(RunDevice.init)
        let result = lookups[key] ?? Result { try RunRegistry.active(in: environment, device: key) }
        lookups[key] = result
        return try result.get()
    }

    /// Every live run's masks for a command that has not chosen its device yet, such as a video before routing; throws when a run cannot be read.
    func sessionMasks() throws -> RunMasks? {
        guard let environment else { return nil }
        return try RunRegistry.sessionMasks(in: environment)
    }

    /// Once per process, so `OFFSIDER_RUN=off` never drops a capture from a run without a word; reads the records only when there are any.
    static var notedRunOff = false

    private func noteRunOff(in environment: EvidenceRunEnvironment) {
        guard !Self.notedRunOff, !["record-video", "stream-video"].contains(command) else { return }
        Self.notedRunOff = true
        guard let directory = try? environment.runsDirectory(), let names = try? FileManager.default.contentsOfDirectory(atPath: directory), !names.isEmpty,
              let record = (try? RunRegistry.sessionRecords(of: environment))?.first else { return }
        Console.current.notice(Self.runOffNotice(dir: record.dir))
    }

    nonisolated static func runOffNotice(dir: String) -> Notice {
        .note(
            "OFFSIDER_RUN=off: not recording into \(TerminalText.homePath(dir)), nor applying its masks",
            agent: "OFFSIDER_RUN=off: not recording into \(dir), nor applying its masks"
        )
    }

    /// The run masks `device`'s capture adds to its own (nil: every live run's), throwing when a run cannot be read.
    func defaultMasks(device: DeviceID? = nil) throws -> MaskPlan? {
        let masks = try device.map { try run(for: $0)?.masks } ?? sessionMasks()
        guard let masks, !masks.isEmpty else { return nil }
        return masks.plan
    }

    /// Every run's masks a non-recording command's trees and the tree cache honour; one directory listing when no run is recorded.
    nonisolated static func ambientMasks(environment: EvidenceRunEnvironment = .live()) throws -> RunMasks? {
        switch environment.override {
        case .off:
            return nil
        case .folder(let path):
            guard let state = try RunRegistry.folderState(RunFolder(path: path)) else { return .defaults }
            return state.stoppedAt == nil ? state.masks : nil
        case .none:
            let records: [RunRecord]
            do {
                records = try RunRegistry.ancestorRecords(of: environment)
            } catch {
                throw RunRegistry.unavailable("Could not check for this session's evidence run: \(OffsiderCommand.message(for: error)).")
            }
            return records.isEmpty ? nil : records.reduce(RunMasks()) { $0.union($1.masks) }
        }
    }

    /// Starts an entry; nil when there is no run, after noting once a run whose session has exited.
    func begin(device: DeviceID?, kind: String) throws -> Token? {
        guard let environment else { return nil }
        guard try run(for: device) != nil else {
            if let device { try refuseEndedRun(device, in: environment) }
            noteEndedRun(in: environment, device: device)
            return nil
        }
        nextID += 1
        pending[nextID] = Entry(start: environment.now(), device: device?.rawValue, platform: device?.platform.rawValue, deviceID: device, kind: kind)
        return Token(id: nextID)
    }

    /// A capture would otherwise land outside the run its session meant it for (stopped, ended with an earlier session, or bound to other devices), with no word of it.
    private func noteEndedRun(in environment: EvidenceRunEnvironment, device: DeviceID?) {
        guard !notedEndedRun else { return }
        notedEndedRun = true
        if case .folder(let path) = environment.override {
            Console.current.notice(Self.stoppedRunNotice(dir: path))
            return
        }
        if let device, let others = try? RunRegistry.sessionRecords(of: environment), let run = others.first {
            Console.current.notice(Self.otherDevicesNotice(dir: run.dir, devices: others.flatMap(\.deviceList), device: RunDevice(device)))
            return
        }
        guard let ended = RunRegistry.endedRun(in: environment) else { return }
        Console.current.notice(Self.endedRunNotice(dir: ended.dir, expired: ended.expired, devices: ended.devices, resumable: ended.resumable))
    }

    /// Under `OFFSIDER_RUN`, a folder whose run was stopped records nothing until `run start` there again.
    nonisolated static func stoppedRunNotice(dir: String) -> Notice {
        let start = RunRegistry.startCommand(dir)
        return .note(
            "Not recorded: the run in \(TerminalText.homePath(dir)) is stopped",
            agent: "The run in \(dir) is stopped, so this capture is not in it; `\(start)` carries on its numbering.",
            see: start, label: "Try"
        )
    }

    /// The session's runs name other devices, so this one's capture records nowhere.
    nonisolated static func otherDevicesNotice(dir: String, devices: [RunDevice], device: RunDevice) -> Notice {
        let add = RunRegistry.startCommand(dir, devices: [device])
        return .note(
            "Not recorded: this session's runs are for \(RunDevice.names(devices))",
            agent: "This session's runs record \(RunDevice.names(devices)), not \(device.id), so this capture is not in one; `\(add)` adds it to the run in \(dir).",
            see: add, label: "Try"
        )
    }

    /// A video never joins a run, yet refuses where a capture would: on a device whose run ended with its session and no live run covers.
    func refuseEndedRun(_ device: DeviceID) throws {
        guard let environment, try run(for: device) == nil else { return }
        try refuseEndedRun(device, in: environment)
    }

    private func refuseEndedRun(_ device: DeviceID, in environment: EvidenceRunEnvironment) throws {
        guard let ended = RunRegistry.endedRun(naming: RunDevice(device), in: environment) else { return }
        throw Self.runEnded(dir: ended.dir, devices: ended.deviceList, device: RunDevice(device), resumable: ended.resumable)
    }

    /// A device's run ended with its session; until a session takes it over, its captures would miss the run's masks, so none is written.
    nonisolated static func runEnded(dir: String, devices: [RunDevice], device: RunDevice, resumable: Bool = true) -> CLIError {
        let start = RunRegistry.startCommand(dir, devices: devices)
        let how = resumable
            ? "Run `\(start)` to take the run over, keeping its masks and numbering, then capture again"
            : "It cannot be taken over, as its masks or folder were not recorded: run `\(start)` to start a new run there, naming its masks again, then capture again"
        return CLIError(
            errorDescription: "The run in \(dir) for \(device.id) ended with the session that started it, so this capture would miss its masks. Nothing was captured. "
                + "\(how); or set OFFSIDER_RUN=off to capture outside any run.",
            reason: .runEnded, hint: start
        )
    }

    nonisolated static func endedRunNotice(dir: String, expired: Bool = false, devices: [RunDevice] = [], resumable: Bool = false) -> Notice {
        let start = RunRegistry.startCommand(dir, devices: devices)
        let how = expired ? "expired" : "ended with its session"
        let next = resumable ? "takes it over, keeping its masks and numbering" : "carries on its numbering"
        return .note(
            "Not recorded: the run in \(TerminalText.homePath(dir)) \(how)",
            agent: "The run in \(dir) \(how), so this capture is not in it; `\(start)` \(next).",
            see: start, label: "Try"
        )
    }

    /// Takes the entry's number and returns the path of its file in the run folder, such as `/run/0004-screenshot-14.03.22.png`.
    func reserveFile(_ token: Token, extension pathExtension: String) throws -> String {
        guard let environment, var entry = pending[token.id], let run = try run(for: entry.deviceID) else {
            throw RunRegistry.unavailable("No run is active for this capture.")
        }
        let now = environment.now()
        let number = try run.folder.reserveNumber(now: now)
        let name = RunFolder.fileName(number: number, kind: entry.kind, at: now, extension: pathExtension, timeZone: environment.timeZone)
        entry.number = number
        entry.file = name
        entry.reservedAt = now
        pending[token.id] = entry
        return run.folder.file(name)
    }

    /// The diff beside the entry's file: `0004-screenshot-14.03.22-diff.png`.
    func diffPath(_ token: Token) throws -> String? {
        guard var entry = pending[token.id], let file = entry.file, let run = try run(for: entry.deviceID) else { return nil }
        let name = (file as NSString).deletingPathExtension + "-diff.png"
        entry.diff = name
        pending[token.id] = entry
        return run.folder.file(name)
    }

    func update(_ token: Token?, _ change: (inout Entry) -> Void) {
        guard let token, var entry = pending[token.id] else { return }
        change(&entry)
        pending[token.id] = entry
    }

    /// Writes the entry's manifest line; a manifest that cannot be written is a warning, since the capture itself succeeded or failed already.
    @discardableResult
    func finish(_ token: Token, exit: Int32, reason: String?, step: Int? = nil, line: String? = nil, ask: String? = nil) -> Bool {
        guard let environment, let entry = pending.removeValue(forKey: token.id), let run = try? run(for: entry.deviceID) else { return false }
        let now = environment.now()
        let manifestLine = RunManifestLine(
            n: entry.number, file: entry.file, command: command, step: step, line: line, device: entry.device, platform: entry.platform,
            time: entry.reservedAt ?? entry.start, ms: Int((now.timeIntervalSince(entry.start) * 1000).rounded()), exit: Int(exit), reason: reason,
            args: step == nil ? Self.recordedArguments(arguments, of: command) : nil,
            output: entry.output, diff: entry.diff, masked: entry.masked, skippedBeneath: entry.skippedBeneath, maskUnproven: entry.maskUnproven, changed: entry.changed, expect: entry.expect, entries: entry.entries, redacted: entry.redacted,
            prompt: entry.prompt, button: entry.button, fields: entry.fields, ask: ask, enrolled: entry.enrolled, recovered: entry.recovered
        )
        do {
            try run.folder.append(manifestLine)
            return true
        } catch {
            let message = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
            Console.current.line(
                "Warning: could not add to \(run.folder.file(RunFolder.manifestName)): \(message)",
                person: .warning("This capture is missing from the run's manifest: \(message)")
            )
            return false
        }
    }

    /// A batch step's captures, with its number and redacted line.
    func finishPending(step: Int, line: String, exit: Int32, reason: String?) {
        for id in pending.keys.sorted() {
            finish(Token(id: id), exit: exit, reason: reason, step: step, line: line)
        }
    }

    /// Every entry still open when the command ends; true when a line was written, and the first carries `ask`.
    @discardableResult
    func finishAll(exit: Int32, reason: String?, ask: String? = nil) -> Bool {
        var wrote = false
        for id in pending.keys.sorted() {
            if finish(Token(id: id), exit: exit, reason: reason, ask: wrote ? nil : ask) { wrote = true }
        }
        return wrote
    }
}
