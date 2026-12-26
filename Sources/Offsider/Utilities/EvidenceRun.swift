import Darwin
import Foundation
import OffsiderCore

/// Where run records live, which processes exist and what time it is; a test binds its own.
struct EvidenceRunEnvironment: Sendable {
    static let variable = "OFFSIDER_RUN"

    enum Override: Equatable {
        case none
        case off
        case folder(String)
    }

    var variables: [String: String]
    var runsDirectory: @Sendable () throws -> String
    var processes: ProcessTable
    var selfPID: Int32
    var parentPID: Int32
    var now: @Sendable () -> Date
    var timeZone: TimeZone
    /// The tree cache's folder, whose per-device files every command that reads or drives a device rewrites; `run status` reads only their times.
    var activityDirectory: @Sendable () -> String? = { nil }
    /// The run records' folder when it is there, creating nothing, so a command that worked looks for a device's drop marker and nothing more.
    var existingRunsDirectory: @Sendable () -> String? = { nil }

    static func live() -> EvidenceRunEnvironment {
        EvidenceRunEnvironment(
            variables: ProcessInfo.processInfo.environment,
            runsDirectory: { try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.runsDirectoryName) },
            processes: .live,
            selfPID: getpid(),
            parentPID: getppid(),
            now: { Date() },
            timeZone: .current,
            activityDirectory: { (OffsiderPrivateDirectory.root as NSString).appendingPathComponent(OffsiderPrivateDirectory.treesDirectoryName) },
            existingRunsDirectory: { try? OffsiderPrivateDirectory.existingSubdirectory(OffsiderPrivateDirectory.runsDirectoryName) }
        )
    }

    /// `OFFSIDER_RUN=off` records nothing; `OFFSIDER_RUN=<dir>` records into that folder whatever the session.
    var override: Override {
        guard let value = variables[Self.variable]?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return .none }
        if value.lowercased() == "off" { return .off }
        return .folder(RunRegistry.absolute(value))
    }
}

/// The run a command records into: its folder and the masks it applies by default.
struct ActiveRun: Equatable {
    let folder: RunFolder
    let masks: RunMasks
    /// Nil when `OFFSIDER_RUN=<dir>` named the folder.
    let record: RunRecord?
}

/// `runs/<record stem>.ended`: a run whose session went away, kept a day so a later capture can still say it is not recorded.
struct EndedRunMarker: Codable, Equatable {
    static let keptFor: TimeInterval = 86_400
    static let suffix = ".ended"

    var version = 1
    var dir: String
    var startedAt: Date
    var endedAt: Date
    /// `expired` for a run that ended at its expiry; nil when its session exited.
    var endedBy: String?
    var devices: [RunDevice]?
    /// What a new session's `run start` keeps when it takes the run over; nil in a marker an older Offsider wrote, which cannot be taken over.
    var masks: RunMasks?
    var expires: Date?
    var label: String?
    /// The folder's device and inode when the run ended, so a takeover knows it is still the same folder; nil when it could not be trusted then.
    var folder: String?

    static func fileName(stem: String) -> String {
        stem + suffix
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    var deviceList: [RunDevice] { devices ?? [] }

    init(
        dir: String, startedAt: Date, endedAt: Date, endedBy: String? = nil, devices: [RunDevice] = [], masks: RunMasks? = nil, expires: Date? = nil, label: String? = nil,
        folder: String? = nil
    ) {
        self.dir = dir
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.endedBy = endedBy
        self.devices = devices.isEmpty ? nil : devices
        self.masks = masks
        self.expires = expires
        self.label = label
        self.folder = folder
    }

    /// Ended because its session exited, with what a takeover needs, and not yet past its expiry.
    func canBeTakenOver(at now: Date) -> Bool {
        endedBy == nil && masks != nil && folder != nil && !(expires.map { $0 <= now } ?? false)
    }

    init?(data: Data) {
        guard let marker = try? JSONDecoder().decode(EndedRunMarker.self, from: data), marker.version == 1 else { return nil }
        self = marker
    }
}

/// Starting, finding, stopping and listing runs. A command belongs to the run whose owner (pid and start time) is in its own ancestry.
enum RunRegistry {
    /// The folder as recorded: absolute, with the links above it resolved, so it reads the same before `run start` creates it and after.
    static func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let joined = expanded.hasPrefix("/") ? expanded : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
        return RunFolder.resolvingParents(joined)
    }

    static func unavailable(_ message: String) -> CLIError {
        CLIError(errorDescription: message, reason: .runUnavailable)
    }

    /// Whether the caller's captures are recorded now, read without creating a folder or ending an expired run, for `doctor`.
    static func isRecording(in environment: EvidenceRunEnvironment) -> Bool {
        switch environment.override {
        case .off: return false
        case .folder: return true
        case .none:
            let records = (try? sessionRecords(of: environment)) ?? []
            return records.contains { !$0.isExpired(at: environment.now()) }
        }
    }

    /// The caller's run for `device`: the `OFFSIDER_RUN` folder, else the device's own run, else the session's run with no device.
    static func active(in environment: EvidenceRunEnvironment, device: RunDevice? = nil) throws -> ActiveRun? {
        switch environment.override {
        case .off:
            return nil
        case .folder(let path):
            let folder: RunFolder
            do {
                folder = try RunFolder.prepare(path).folder
            } catch {
                throw unavailable("OFFSIDER_RUN names \(path), which cannot be used as a run folder: \(OffsiderCommand.message(for: error)).")
            }
            guard let state = try folderState(folder) else { return ActiveRun(folder: folder, masks: .defaults, record: nil) }
            return state.stoppedAt == nil ? ActiveRun(folder: folder, masks: state.masks, record: nil) : nil
        case .none:
            for _ in 0..<3 {
                let found: RunRecord?
                do {
                    found = try record(of: environment, device: device)
                } catch {
                    throw unavailable("Could not check for this session's evidence run: \(OffsiderCommand.message(for: error)) Make that folder yours alone (`chmod 700`), or remove it so Offsider makes it again.")
                }
                guard let found else { return nil }
                guard found.isExpired(at: environment.now()) else { return ActiveRun(folder: try trusted(found), masks: found.masks, record: found) }
                expire(found, in: environment)
            }
            return nil
        }
    }

    /// An `OFFSIDER_RUN` folder's state; `run_unavailable` with the fix when its `run.json` cannot be trusted.
    static func folderState(_ folder: RunFolder) throws -> RunState? {
        do {
            return try folder.readState()
        } catch {
            throw unavailable("Not recording into \(folder.path): \(OffsiderCommand.message(for: error)).")
        }
    }

    /// The masks of every live run of the caller's session, for a command that has not chosen its device yet, so none is dropped.
    static func sessionMasks(in environment: EvidenceRunEnvironment) throws -> RunMasks? {
        switch environment.override {
        case .off:
            return nil
        case .folder:
            return try active(in: environment)?.masks
        case .none:
            let records: [RunRecord]
            do {
                records = try ancestorRecords(of: environment)
            } catch {
                throw unavailable("Could not check for this session's evidence run: \(OffsiderCommand.message(for: error)) Make that folder yours alone (`chmod 700`), or remove it so Offsider makes it again.")
            }
            let live = records.filter { !$0.isExpired(at: environment.now()) }
            guard !live.isEmpty else { return nil }
            for record in live { _ = try trusted(record) }
            return live.reduce(RunMasks()) { $0.union($1.masks) }
        }
    }

    /// The record's folder once `validateRecorded` passes; else `run_unavailable` naming the fix.
    static func trusted(_ record: RunRecord) throws -> RunFolder {
        do {
            return try RunFolder.validateRecorded(record)
        } catch {
            throw unavailable("This session's run folder cannot be trusted: \(OffsiderCommand.message(for: error)). Run `offsider run stop`, then start a new run.")
        }
    }

    /// The run `device`'s captures record into, nearest ancestor first: at each, the run naming the device, else the one naming none.
    static func record(of environment: EvidenceRunEnvironment, device: RunDevice? = nil) throws -> RunRecord? {
        let directory = try environment.runsDirectory()
        let names = listing(directory)
        guard !names.isEmpty else { return nil }
        for ancestor in ProcessAncestry.ancestors(of: environment.selfPID, in: environment.processes) {
            let records = records(of: ancestor, names: names, in: directory)
            if let device, let own = records.first(where: { $0.deviceList.contains(device) }) { return own }
            if let every = records.first(where: { $0.deviceList.isEmpty }) { return every }
        }
        return nil
    }

    /// Every run of the nearest ancestor that has any, the one naming no device first; one directory listing.
    static func sessionRecords(of environment: EvidenceRunEnvironment) throws -> [RunRecord] {
        let directory = try environment.runsDirectory()
        let names = listing(directory)
        guard !names.isEmpty else { return [] }
        for ancestor in ProcessAncestry.ancestors(of: environment.selfPID, in: environment.processes) {
            let records = records(of: ancestor, names: names, in: directory)
            if !records.isEmpty { return records }
        }
        return []
    }

    /// Every ancestor's runs, nearest first, for masks that must cover any run a capture could reach.
    static func ancestorRecords(of environment: EvidenceRunEnvironment) throws -> [RunRecord] {
        let directory = try environment.runsDirectory()
        let names = listing(directory)
        guard !names.isEmpty else { return [] }
        return ProcessAncestry.ancestors(of: environment.selfPID, in: environment.processes).flatMap { records(of: $0, names: names, in: directory) }
    }

    private static func listing(_ directory: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
    }

    /// `owner`'s records among `names`: `<stem>.json` and `<stem>-<folderKey>.json`, each only when its content names that file.
    private static func records(of owner: ProcessIdentity, names: Set<String>, in directory: String) -> [RunRecord] {
        let stem = RunRecord.stem(for: owner)
        return names.filter { $0 == stem + ".json" || ($0.hasPrefix(stem + "-") && $0.hasSuffix(".json")) }.sorted()
            .compactMap { readRecord(named: $0, in: directory) }
            .filter { $0.owner == owner }
            .sorted { ($0.deviceList.isEmpty ? 0 : 1, $0.dir) < ($1.deviceList.isEmpty ? 0 : 1, $1.dir) }
    }

    /// The record in `name`, only when its owner, devices and folder name that file, so a copied record never answers for another run.
    static func readRecord(named name: String, in directory: String) -> RunRecord? {
        guard let data = try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: RunRecord.maximumBytes),
              let record = try? RunRecord(data: data), record.fileName == name else { return nil }
        return record
    }

    struct Started: Equatable {
        let folder: RunFolder
        let state: RunState
        /// True when the folder held a stopped run whose numbering continues.
        let continued: Bool
        /// True when this caller's run already writes to the folder, so only new masks and devices were added.
        let unchanged: Bool
        /// True when the existing folder's group or others can write to it.
        var writableByOthers = false
        /// True when `unchanged` and this start added masks the run did not have.
        var addedMasks = false
        /// The devices this start added to a run already writing to the folder.
        var addedDevices: [RunDevice] = []
        /// True when this start took over a run whose session exited, keeping its masks, devices, expiry and numbering.
        var tookOver = false
    }

    /// `explicit` (default `masks`) is all a restart of the active run adds; under one lock, so two starts never bind one device twice.
    static func start(
        _ path: String, label: String?, masks: RunMasks, explicit: RunMasks? = nil, lasting: TimeInterval = TimeInterval(RunExpiry.defaultDays) * 86_400,
        devices: [RunDevice] = [], in environment: EvidenceRunEnvironment
    ) throws -> Started {
        guard case .none = environment.override else {
            return try startLocked(path, label: label, masks: masks, explicit: explicit, lasting: lasting, devices: devices, in: environment)
        }
        return try withRecordsLocked(try environment.runsDirectory()) {
            try startLocked(path, label: label, masks: masks, explicit: explicit, lasting: lasting, devices: devices, in: environment)
        }
    }

    /// Holds the lock on this user's run records in `directory` for `body`; not reentrant.
    private static func withRecordsLocked<T>(_ directory: String, _ body: () throws -> T) throws -> T {
        let lock = Darwin.open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard lock >= 0 else { throw unavailable("Could not lock this user's run records (open failed, errno \(errno)).") }
        defer { Darwin.close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            guard errno == EINTR else { throw unavailable("Could not lock this user's run records (flock failed).") }
        }
        defer { flock(lock, LOCK_UN) }
        return try body()
    }

    private static func startLocked(
        _ path: String, label: String?, masks: RunMasks, explicit: RunMasks?, lasting: TimeInterval, devices: [RunDevice], in environment: EvidenceRunEnvironment
    ) throws -> Started {
        let dir = absolute(path)
        let label = label.map(HomeFolder.current.shortened)
        let explicit = explicit ?? masks
        var devices = unique(devices)
        var owner: ProcessIdentity?
        var takeover: EndedRunMarker?
        switch environment.override {
        case .off:
            throw unavailable("OFFSIDER_RUN=off turns evidence runs off in this shell. Unset it to start a run.")
        case .folder(let named):
            try refuseDevices(devices, under: named)
            guard named == dir else {
                throw CLIError(errorDescription: "OFFSIDER_RUN names \(named), so this shell records there. Start the run in that folder, or unset OFFSIDER_RUN.", reason: .runActive)
            }
        case .none:
            _ = try endStale(in: environment)
            let live = try sessionRecords(of: environment).filter { !$0.isExpired(at: environment.now()) }
            if let existing = live.first(where: { $0.dir == dir }) {
                if existing.deviceList.isEmpty, !devices.isEmpty {
                    throw CLIError(
                        errorDescription: "The run in \(dir) already records every device of this session. Leave out --device, or run `\(stopCommand(dir))` and start it again with --device.",
                        reason: .runActive, hint: stopCommand(dir)
                    )
                }
                let added = devices.filter { !existing.deviceList.contains($0) }
                try refuseTaken(added, in: live, by: dir)
                return try addMasks(explicit, devices: added, to: existing, in: environment)
            }
            takeover = takeoverCandidate(of: dir, in: environment)
            if let takeover, !takeover.deviceList.isEmpty { devices = unique(takeover.deviceList + devices) }
            if devices.isEmpty, let every = live.first(where: { $0.deviceList.isEmpty }) {
                throw CLIError(
                    errorDescription: "A run is already active in \(every.dir) for this session. Run `\(stopCommand(every.dir))` first, then start the new one, or name its devices with --device.",
                    reason: .runActive, hint: stopCommand(every.dir)
                )
            }
            try refuseTaken(devices, in: live, by: dir)
            guard let found = ProcessAncestry.owner(from: environment.parentPID, in: environment.processes) else {
                throw unavailable("Could not find the session that runs this command, so a run cannot be tied to it. Set OFFSIDER_RUN=<dir> instead.")
            }
            owner = found
        }

        if let takeover, takeover.folder != RunFolder.identity(dir) { try checkTakeover(takeover, folder: RunFolder(path: dir), state: nil) }
        let prepared: RunFolder.Prepared
        do {
            prepared = try RunFolder.prepare(dir)
        } catch {
            throw unavailable("Could not use \(dir) as a run folder: \(OffsiderCommand.message(for: error)).")
        }
        // Every capture checks the folder as `validateRecorded` does, so a session's run refuses here what its captures would refuse.
        if owner != nil, prepared.writableByOthers {
            throw unavailable("Other users can write to \(dir), so its captures could not be trusted. Run `chmod go-w \(VerifyOutput.shellWord(dir))`, or choose another folder.")
        }
        let folder = prepared.folder
        let now = environment.now()
        let expires = owner == nil ? nil : takeover?.expires ?? now.addingTimeInterval(lasting)
        var addedMasks = false
        let (state, continued, unchanged) = try folder.locked { () throws -> (RunState, Bool, Bool) in
            if let takeover {
                let found = try folderState(folder)
                try checkTakeover(takeover, folder: folder, state: found)
                guard var state = found else { throw unavailable("The run in \(dir) has no \(RunFolder.stateName).") }
                state.stoppedAt = nil
                state.endedBy = nil
                state.label = label ?? state.label
                state.masks = (takeover.masks ?? RunMasks()).union(state.masks).union(explicit)
                state.expires = expires
                state.devices = devices.isEmpty ? nil : devices
                try folder.writeState(state)
                return (state, true, false)
            }
            if var state = try folderState(folder) {
                if state.stoppedAt == nil, owner == nil {
                    let merged = state.masks.union(explicit)
                    if merged != state.masks {
                        state.masks = merged
                        try folder.writeState(state)
                        addedMasks = true
                    }
                    return (state, false, true)
                }
                state.stoppedAt = nil
                state.endedBy = nil
                state.label = label ?? state.label
                state.masks = masks
                state.expires = expires
                state.devices = devices.isEmpty ? nil : devices
                try folder.writeState(state)
                return (state, true, false)
            }
            let state = RunState(label: label, startedAt: now, masks: masks, expires: expires, devices: devices)
            try folder.writeState(state)
            return (state, false, false)
        }
        forgetEnded(dir, in: environment)
        if takeover == nil, !unchanged { forgetDrops(in: folder.path, environment: environment) }
        if let owner {
            let record = RunRecord(dir: dir, label: state.label, startedAt: now, masks: takeover == nil ? masks : state.masks, owner: owner, expires: expires, devices: devices)
            try OffsiderPrivateDirectory.writeAtomically(try record.encoded(), named: record.fileName, in: try environment.runsDirectory())
        }
        if takeover != nil {
            do {
                try folder.append(takeoverLine(at: now))
            } catch {
                let message = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
                Console.current.line("Warning: could not note the takeover in \(folder.file(RunFolder.manifestName)): \(message)", person: .warning("The takeover is missing from the run's manifest: \(message)"))
            }
        }
        var started = Started(folder: folder, state: state, continued: continued, unchanged: unchanged, writableByOthers: prepared.writableByOthers, addedMasks: addedMasks)
        started.tookOver = takeover != nil
        return started
    }

    /// A device in another live run of the session is `run_active`, naming that run, so no capture has two runs to choose from.
    private static func refuseTaken(_ devices: [RunDevice], in live: [RunRecord], by dir: String) throws {
        for device in devices {
            guard let other = live.first(where: { $0.dir != dir && $0.deviceList.contains(device) }) else { continue }
            let stop = stopCommand(other.dir)
            let also = other.deviceList.filter { $0 != device }
            let ends = also.isEmpty ? "" : ", which also ends it for \(RunDevice.names(also))"
            let newcomers = devices.filter { !other.deviceList.contains($0) }
            let instead = newcomers.isEmpty
                ? "Its captures already go there; to move it, run `\(stop)` first\(ends)."
                : "Add \(RunDevice.names(newcomers)) to that run with `\(startCommand(other.dir, devices: newcomers))`, or run `\(stop)` first\(ends)."
            throw CLIError(errorDescription: "\(device.id) already records into the run in \(other.dir). \(instead)", reason: .runActive, hint: stop)
        }
    }

    private static func unique(_ devices: [RunDevice]) -> [RunDevice] {
        devices.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// `run start` on the session's active folder adds new masks and devices to its record and `run.json` under the folder lock, and never removes one.
    static func addMasks(_ masks: RunMasks, devices: [RunDevice] = [], to existing: RunRecord, in environment: EvidenceRunEnvironment) throws -> Started {
        let folder = try trusted(existing)
        guard existing.masks.union(masks) != existing.masks || !devices.isEmpty else {
            var state = try folder.readState() ?? RunState(label: existing.label, startedAt: existing.startedAt, masks: existing.masks, devices: existing.deviceList)
            state.masks = existing.masks
            return Started(folder: folder, state: state, continued: false, unchanged: true)
        }
        let state: RunState
        do {
            state = try folder.locked {
                let current = try readRecord(named: existing.fileName, in: environment.runsDirectory()).flatMap { $0.dir == existing.dir ? $0 : nil } ?? existing
                var state = try folder.readState() ?? RunState(label: current.label, startedAt: current.startedAt, masks: current.masks)
                var updated = current
                updated.masks = current.masks.union(state.masks).union(masks)
                updated.devices = unique(current.deviceList + devices)
                state.masks = updated.masks
                state.devices = updated.devices
                try folder.writeState(state)
                try OffsiderPrivateDirectory.writeAtomically(try updated.encoded(), named: updated.fileName, in: try environment.runsDirectory())
                return state
            }
        } catch {
            throw unavailable("Could not add to the run in \(existing.dir): \(OffsiderCommand.message(for: error)).")
        }
        return Started(folder: folder, state: state, continued: false, unchanged: true, addedMasks: existing.masks.union(masks) != existing.masks, addedDevices: devices)
    }

    /// Ends the caller's runs, only the one in `dir` or the one recording `device` when given, and returns their timelines; empty when none is active.
    static func stop(dir: String? = nil, device: RunDevice? = nil, in environment: EvidenceRunEnvironment) throws -> [RunTimeline] {
        let dir = dir.map(absolute)
        switch environment.override {
        case .off:
            return []
        case .folder(let path):
            try refuseDevices(device.map { [$0] } ?? [], under: path)
            let folder = RunFolder(path: path)
            guard dir.map({ $0 == path }) ?? true, try folderState(folder) != nil else { return [] }
            defer { forgetDrops(in: path, environment: environment) }
            return [try timeline(ending: folder, at: environment.now(), again: "offsider run stop --summary")]
        case .none:
            let records = try sessionRecords(of: environment).filter { record in
                (dir.map { record.dir == $0 } ?? true) && (device.map { record.deviceList.contains($0) } ?? true)
            }
            return try records.map { record in
                OffsiderPrivateDirectory.removeFile(named: record.fileName, in: try environment.runsDirectory())
                forgetDrops(in: record.dir, environment: environment)
                // An untrusted folder is left untouched: stopping only forgets the run, so a new `run start` can begin.
                guard let trusted = try? trusted(record) else {
                    let state = RunState(label: record.label, startedAt: record.startedAt, stoppedAt: environment.now(), endedBy: "run-stop", masks: record.masks, devices: record.deviceList)
                    return RunTimeline(dir: record.dir, state: state, entries: [], unrecorded: [])
                }
                return try timeline(ending: trusted, at: environment.now())
            }
        }
    }

    /// Ends the run, then reads its manifest and files through the folder's own descriptor, only when the folder is this user's alone; `again` reads it once fixed.
    private static func timeline(ending folder: RunFolder, at now: Date, again: String? = nil) throws -> RunTimeline {
        let state = try end(folder, by: "run-stop", at: now)
        let read = folder.privateTimelineRead()
        return RunTimeline(
            dir: folder.path, state: state, entries: read.lines, unrecorded: read.unrecorded, manifestTruncated: read.truncated,
            unreadNote: unreadNote(read.refusal, dir: folder.path, then: again)
        )
    }

    /// `OFFSIDER_RUN` records every device into its folder, so no device can have a run of its own beside it.
    static func refuseDevices(_ devices: [RunDevice], under path: String) throws {
        guard !devices.isEmpty else { return }
        throw CLIError(
            errorDescription: "OFFSIDER_RUN names \(path), which records every device, so \(RunDevice.names(devices)) cannot have a run of its own. Unset OFFSIDER_RUN, or leave out --device.",
            reason: .runActive
        )
    }

    /// `offsider run stop <dir>`, the folder quoted when a shell would split it.
    static func stopCommand(_ dir: String) -> String {
        "offsider run stop " + VerifyOutput.shellWord(dir)
    }

    static func stopCommand(device: RunDevice) -> String {
        "offsider run stop --device " + VerifyOutput.shellWord(device.id)
    }

    /// Sets `stoppedAt` and `endedBy` unless the run already ended.
    @discardableResult
    static func end(_ folder: RunFolder, by reason: String, at now: Date) throws -> RunState {
        try folder.locked {
            guard var state = try folder.readState() else { return RunState(label: nil, startedAt: now, stoppedAt: now, endedBy: reason) }
            if state.stoppedAt == nil {
                state.stoppedAt = now
                state.endedBy = reason
                try folder.writeState(state)
            }
            return state
        }
    }

    /// Records whose session exited or that expired give way to a marker kept a day, their folders marked and never deleted.
    static func endStale(in environment: EvidenceRunEnvironment) throws -> [RunStatusEntry] {
        var ended: [RunStatusEntry] = []
        let now = environment.now()
        for record in try allRecords(in: environment) {
            let reason: String
            if !environment.processes.isAlive(record.owner) {
                reason = "owner-exited"
            } else if record.isExpired(at: now) {
                reason = "expired"
            } else {
                continue
            }
            end(record, by: reason, in: environment)
            let counts = counts(in: RunFolder(path: record.dir))
            ended.append(RunStatusEntry(
                dir: record.dir, label: record.label, startedAt: record.startedAt, owner: record.owner, files: counts.files, endedBy: reason, expires: record.expires,
                personSteps: counts.personSteps, devices: record.deviceList
            ))
        }
        return ended
    }

    /// A run past its expiry stops recording: its record goes, its folder is marked `expired` and kept.
    static func expire(_ record: RunRecord, in environment: EvidenceRunEnvironment) {
        end(record, by: "expired", in: environment)
    }

    private static func end(_ record: RunRecord, by reason: String, in environment: EvidenceRunEnvironment) {
        guard let directory = try? environment.runsDirectory() else { return }
        let trustedFolder = (try? trusted(record)) != nil
        let marker = EndedRunMarker(
            dir: record.dir, startedAt: record.startedAt, endedAt: environment.now(), endedBy: reason == "expired" ? reason : nil, devices: record.deviceList,
            masks: record.masks, expires: record.expires, label: record.label, folder: trustedFolder ? RunFolder.identity(record.dir) : nil
        )
        if let data = marker.encoded() {
            try? OffsiderPrivateDirectory.writeAtomically(data, named: EndedRunMarker.fileName(stem: record.stem), in: directory)
        }
        OffsiderPrivateDirectory.removeFile(named: record.fileName, in: directory)
        if trustedFolder { try? end(RunFolder(path: record.dir), by: reason, at: environment.now()) }
    }

    /// The run in `dir` whose session exited within the day and that a new session's `run start` may take over; the latest when there are several.
    static func takeoverCandidate(of dir: String, in environment: EvidenceRunEnvironment) -> EndedRunMarker? {
        let now = environment.now()
        return endedMarkers(in: environment).map(\.marker)
            .filter { RunFolder.resolvingParents($0.dir) == dir && $0.canBeTakenOver(at: now) }
            .max { $0.endedAt < $1.endedAt }
    }

    /// The ended run that named `device` when its session exited, so a new session's capture refuses rather than writing outside it with fewer masks.
    static func endedRun(naming device: RunDevice, in environment: EvidenceRunEnvironment) -> (dir: String, deviceList: [RunDevice], resumable: Bool)? {
        guard case .none = environment.override else { return nil }
        let now = environment.now()
        let waiting = ((try? allRecords(in: environment)) ?? [])
            .filter { $0.deviceList.contains(device) && !$0.isExpired(at: now) && !environment.processes.isAlive($0.owner) }
            .map { (dir: $0.dir, deviceList: $0.deviceList, resumable: (try? trusted($0)) != nil, at: $0.startedAt) }
        let ended = endedMarkers(in: environment).map(\.marker)
            .filter { $0.endedBy == nil && $0.deviceList.contains(device) && !($0.expires.map { $0 <= now } ?? false) }
            .map { (dir: $0.dir, deviceList: $0.deviceList, resumable: $0.canBeTakenOver(at: now), at: $0.endedAt) }
        return (waiting + ended).max { $0.at < $1.at }.map { ($0.dir, $0.deviceList, $0.resumable) }
    }

    /// Refuses a takeover unless the folder is the very one the run ended in: same device and inode, private, holding that run's `run.json`, ended with its session.
    static func checkTakeover(_ marker: EndedRunMarker, folder: RunFolder, state: RunState?) throws {
        let refuse = { (why: String) in
            unavailable(
                "The run in \(folder.path) ended with its session, but \(why), so a new session will not take it over. Nothing was changed. Start the new run in another folder."
            )
        }
        guard marker.folder == RunFolder.identity(folder.path) else { throw refuse("the folder has been replaced since") }
        guard let state else { throw refuse("its \(RunFolder.stateName) has gone") }
        guard state.stoppedAt != nil, state.endedBy == "owner-exited", state.label == marker.label, state.startedAt <= marker.startedAt else {
            throw refuse("its \(RunFolder.stateName) no longer records that run")
        }
    }

    /// The manifest line a takeover writes: when, and nothing of the folder or the devices.
    static func takeoverLine(at now: Date) -> RunManifestLine {
        RunManifestLine(command: "run start", time: now, ms: 0, exit: 0, event: RunManifestLine.resumedEvent)
    }

    /// The folder of the latest run whose session has exited, until a `run start` there or a day after it was ended; nil under `OFFSIDER_RUN`.
    static func endedWithSession(in environment: EvidenceRunEnvironment) -> String? {
        endedRun(in: environment)?.dir
    }

    /// The latest ended run's folder and devices, whether it ended at its expiry rather than with its session, and whether `run start` there takes it over.
    static func endedRun(in environment: EvidenceRunEnvironment) -> (dir: String, expired: Bool, devices: [RunDevice], resumable: Bool)? {
        guard case .none = environment.override else { return nil }
        let now = environment.now()
        let waiting = ((try? allRecords(in: environment)) ?? []).filter { !environment.processes.isAlive($0.owner) }
            .map { (dir: $0.dir, startedAt: $0.startedAt, expired: false, devices: $0.deviceList, resumable: !$0.isExpired(at: now) && (try? trusted($0)) != nil) }
        let ended = endedMarkers(in: environment).map {
            (dir: $0.marker.dir, startedAt: $0.marker.startedAt, expired: $0.marker.endedBy == "expired", devices: $0.marker.devices ?? [], resumable: $0.marker.canBeTakenOver(at: now))
        }
        return (waiting + ended).max { $0.startedAt < $1.startedAt }.map { ($0.dir, $0.expired, $0.devices, $0.resumable) }
    }

    /// The markers still inside their day; an older or unreadable one is removed.
    static func endedMarkers(in environment: EvidenceRunEnvironment) -> [(name: String, marker: EndedRunMarker)] {
        guard let directory = try? environment.runsDirectory() else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        let now = environment.now()
        return names.filter { $0.hasSuffix(EndedRunMarker.suffix) }.sorted().compactMap { name in
            let data = (try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: RunRecord.maximumBytes)).flatMap { $0 }
            guard let marker = data.flatMap(EndedRunMarker.init(data:)),
                  (0..<EndedRunMarker.keptFor).contains(now.timeIntervalSince(marker.endedAt)) else {
                OffsiderPrivateDirectory.removeFile(named: name, in: directory)
                return nil
            }
            return (name, marker)
        }
    }

    /// A run started again in `dir` is recording, so nothing there is left to resume.
    static func forgetEnded(_ dir: String, in environment: EvidenceRunEnvironment) {
        guard let directory = try? environment.runsDirectory() else { return }
        for ended in endedMarkers(in: environment) where RunFolder.resolvingParents(ended.marker.dir) == dir {
            OffsiderPrivateDirectory.removeFile(named: ended.name, in: directory)
        }
    }

    /// `offsider run start <dir>`, with `--device` for each device the run names, each quoted when a shell would split it.
    static func startCommand(_ dir: String, devices: [RunDevice] = []) -> String {
        "offsider run start " + VerifyOutput.shellWord(dir) + devices.map { " --device \(VerifyOutput.shellWord($0.id))" }.joined()
    }

    static func allRecords(in environment: EvidenceRunEnvironment) throws -> [RunRecord] {
        let directory = try environment.runsDirectory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted().compactMap { name in
            (try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: RunRecord.maximumBytes)).flatMap { $0 }.flatMap { try? RunRecord(data: $0) }
        }
    }

    /// The caller's runs, the one `device`'s captures record into, or with `all` every live run of this user, after ending stale ones.
    static func status(all: Bool, device: RunDevice? = nil, in environment: EvidenceRunEnvironment) throws -> (runs: [RunStatusEntry], ended: [RunStatusEntry]) {
        let found = try statusRuns(all: all, device: device, in: environment) { folder in
            let read = folder.manifestRead()
            return (read.lines, read.truncated, nil)
        }
        return (found.runs.map(\.entry), found.ended)
    }

    typealias ManifestRead = (lines: [RunManifestLine], truncated: Bool, refusal: RunFolder.ManifestRefusal?)

    /// `status`'s live runs, each with the one read of its manifest its entry came from.
    private static func statusRuns(
        all: Bool, device: RunDevice?, in environment: EvidenceRunEnvironment, read manifest: (RunFolder) -> ManifestRead
    ) throws -> (runs: [(entry: RunStatusEntry, read: ManifestRead)], ended: [RunStatusEntry]) {
        if case .off = environment.override { return ([], []) }
        let ended = try endStale(in: environment)
        var runs: [(entry: RunStatusEntry, read: ManifestRead)] = []
        if case .folder(let path) = environment.override, let state = try folderState(RunFolder(path: path)), state.stoppedAt == nil {
            let read = manifest(RunFolder(path: path))
            let counts = counts(of: read.lines)
            runs.append((RunStatusEntry(
                dir: path, label: state.label, startedAt: state.startedAt, owner: nil, files: counts.files, expires: state.expires, personSteps: counts.personSteps,
                activity: activity(of: state.devices ?? [], counts: counts, in: environment)
            ), read))
        }
        let records = try all ? allRecords(in: environment) : device.map { try record(of: environment, device: $0).map { [$0] } ?? [] } ?? sessionRecords(of: environment)
        runs += records.map { record in
            let read = manifest(RunFolder(path: record.dir))
            let counts = counts(of: read.lines)
            return (RunStatusEntry(
                dir: record.dir, label: record.label, startedAt: record.startedAt, owner: record.owner, files: counts.files, expires: record.expires,
                personSteps: counts.personSteps, devices: record.deviceList, activity: activity(of: record.deviceList, counts: counts, in: environment)
            ), read)
        }
        return (runs, ended)
    }

    /// `run status --morning`: the same runs `status` lists, each from the one read of its manifest, and the run that ended last when none is left.
    static func morning(all: Bool, device: RunDevice? = nil, in environment: EvidenceRunEnvironment) throws -> (runs: [RunMorning], ended: [RunMorning]) {
        let found = try statusRuns(all: all, device: device, in: environment) { $0.privateManifestRead() }
        let runs = found.runs.map { run in
            RunMorning(
                dir: run.entry.dir, label: run.entry.label, devices: run.entry.devices, startedAt: run.entry.startedAt, endedAt: nil, endedBy: nil, lines: run.read.lines,
                activity: run.entry.activity, more: stopCommand(run.entry.dir) + " --summary", manifestTruncated: run.read.truncated,
                unreadNote: unreadNote(run.read.refusal, dir: run.entry.dir)
            )
        }
        let ended = found.ended.compactMap { morning(ended: $0.dir, endedBy: $0.endedBy, in: environment) }
        guard runs.isEmpty, ended.isEmpty, device == nil, let last = endedRun(in: environment) else { return (runs, ended) }
        return ([], morning(ended: last.dir, endedBy: last.expired ? "expired" : "owner-exited", in: environment).map { [$0] } ?? [])
    }

    /// An ended run's digest from its folder, which `run stop` no longer reaches; nil when its `run.json` cannot be read.
    private static func morning(ended dir: String, endedBy: String?, in environment: EvidenceRunEnvironment) -> RunMorning? {
        let folder = RunFolder(path: dir)
        guard let state = try? folder.readState() else { return nil }
        let read = folder.privateManifestRead()
        return RunMorning(
            dir: dir, label: state.label, devices: state.devices ?? [], startedAt: state.startedAt, endedAt: state.stoppedAt ?? environment.now(), endedBy: state.endedBy ?? endedBy,
            lines: read.lines, activity: [], more: nil, manifestTruncated: read.truncated, unreadNote: unreadNote(read.refusal, dir: dir)
        )
    }

    /// Why `--morning` or `run stop` read none of a run's manifest, with the fix when there is one (and `then`, the command that reads it after), so no one else's file passes for this user's steps.
    static func unreadNote(_ refusal: RunFolder.ManifestRefusal?, dir: String, then: String? = nil) -> String? {
        switch refusal {
        case nil: return nil
        case .writableByOthers: return "Other users can write to this folder, so its manifest was not read: run `chmod go-w \(VerifyOutput.shellWord(dir))`\(then.map { ", then `\($0)`" } ?? "")."
        case .link: return "This folder or its manifest is a link, so its manifest was not read: use the real folder."
        case .notYours: return "This folder or its manifest is not yours alone, so its manifest was not read: use a folder of your own."
        }
    }

    /// After a command failed because `device` has gone: one `device_left` line per drop, through a marker in `runs/`, in a run that names the device or whose manifest does.
    static func noteDeviceLeft(_ device: RunDevice, command: String, reason: String?, in environment: EvidenceRunEnvironment) {
        guard let run = try? active(in: environment, device: device) else { return }
        guard run.record?.deviceList.contains(device) == true || counts(in: run.folder).seen.contains(where: { $0.device == device }) else { return }
        guard let directory = try? environment.runsDirectory() else { return }
        try? withRecordsLocked(directory) {
            if let marker = RunDeviceDropMarker.read(device, in: directory) {
                guard marker.dir != run.folder.path else { return }
                _ = RunDeviceDropMarker.release(device, in: directory)
            }
            let now = environment.now()
            guard (try? RunDeviceDropMarker(dir: run.folder.path, leftAt: now).claim(device, in: directory)) == true else { return }
            let line = RunManifestLine(command: command, device: device.id, platform: device.platform.rawValue, time: now, ms: 0, exit: 0, reason: reason, event: RunManifestLine.deviceLeftEvent)
            if !appendEvent(line, to: run.folder) { _ = RunDeviceDropMarker.release(device, in: directory) }
        }
    }

    /// After a command worked: one `device_back` line for each of `devices` whose marker names the run it records into; a device with no marker costs one `open`.
    /// The marker goes only once the line is written, or once its run can record no more.
    static func noteDevicesBack(_ devices: [RunDevice], command: String, in environment: EvidenceRunEnvironment) {
        guard !devices.isEmpty else { return }
        if case .off = environment.override { return }
        guard let directory = environment.existingRunsDirectory() else { return }
        for device in devices {
            guard let marker = RunDeviceDropMarker.read(device, in: directory) else { continue }
            let run: RunFolder?
            do { run = try active(in: environment, device: device)?.folder } catch { continue }
            let recording = run?.path == marker.dir ? run : nil
            guard recording != nil || isOver(marker.dir, in: environment) else { continue }
            try? withRecordsLocked(directory) {
                guard RunDeviceDropMarker.read(device, in: directory) == marker else { return }
                let line = RunManifestLine(command: command, device: device.id, platform: device.platform.rawValue, time: environment.now(), ms: 0, exit: 0, event: RunManifestLine.deviceBackEvent)
                if let recording, !appendEvent(line, to: recording) { return }
                _ = RunDeviceDropMarker.release(device, in: directory)
            }
        }
    }

    /// Whether the run in `dir` can record no more: its folder is gone, or it was stopped and no new session can take it over.
    private static func isOver(_ dir: String, in environment: EvidenceRunEnvironment) -> Bool {
        do {
            guard let state = try RunFolder(path: dir).readState() else { return !FileManager.default.fileExists(atPath: dir) }
            return state.stoppedAt != nil && takeoverCandidate(of: dir, in: environment) == nil
        } catch {
            return false
        }
    }

    /// Removes the drop markers a run in `dir` left, so a run started there afresh neither skips a drop nor notes a return it never saw.
    static func forgetDrops(in dir: String, environment: EvidenceRunEnvironment) {
        guard let directory = environment.existingRunsDirectory() else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        let folder = RunFolder.resolvingParents(dir)
        for name in names where name.hasSuffix(RunDeviceDrop.suffix) {
            guard let marker = RunDeviceDropMarker.read(named: name, in: directory), RunFolder.resolvingParents(marker.dir) == folder else { continue }
            OffsiderPrivateDirectory.removeFile(named: name, in: directory)
        }
    }

    private static func appendEvent(_ line: RunManifestLine, to folder: RunFolder) -> Bool {
        do {
            try folder.append(line)
            return true
        } catch {
            let message = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
            Console.current.line(
                "Warning: could not note that \(line.device ?? "the device") \(line.event == RunManifestLine.deviceBackEvent ? "came back" : "left") in \(folder.file(RunFolder.manifestName)): \(message)",
                person: .warning("The run's manifest is missing a device event: \(message)")
            )
            return false
        }
    }

    static func files(in folder: RunFolder) -> Int {
        folder.manifest().filter { $0.file != nil }.count
    }

    struct ManifestCounts {
        let files: Int
        let personSteps: Int
        /// Each device the manifest names, in first-seen order, with the end of its latest line.
        let seen: [(device: RunDevice, at: Date)]
    }

    /// The numbered files, the steps waiting for a person and each device's latest capture, from one read of the manifest.
    static func counts(in folder: RunFolder) -> ManifestCounts {
        counts(of: folder.manifest())
    }

    static func counts(of lines: [RunManifestLine]) -> ManifestCounts {
        var seen: [(device: RunDevice, at: Date)] = []
        for line in lines where line.event != RunManifestLine.deviceLeftEvent {
            guard let id = line.device, let platform = line.platform.flatMap(DevicePlatform.init(rawValue:)) else { continue }
            let device = RunDevice(platform: platform, id: id)
            let end = line.time.addingTimeInterval(TimeInterval(line.ms) / 1000)
            if let index = seen.firstIndex(where: { $0.device == device }) {
                seen[index].at = max(seen[index].at, end)
            } else {
                seen.append((device, end))
            }
        }
        return ManifestCounts(files: lines.filter { $0.file != nil }.count, personSteps: lines.filter { $0.ask != nil }.count, seen: seen)
    }

    /// Each of `devices` (none named: each the manifest names) with its latest capture or tree cache write, whichever is later; only file times are read.
    static func activity(of devices: [RunDevice], counts: ManifestCounts, in environment: EvidenceRunEnvironment) -> [RunDeviceActivity] {
        let listed = devices.isEmpty ? counts.seen.map(\.device) : devices
        guard !listed.isEmpty else { return [] }
        let directory = environment.activityDirectory()
        let now = environment.now()
        return listed.map { device in
            let captured = counts.seen.first { $0.device == device }?.at
            let touched = directory.flatMap { folder in
                [TreeCacheRecord.fileName(platform: device.platform, device: device.id), SecureFieldRecord.fileName(platform: device.platform, device: device.id)]
                    .compactMap { modified((folder as NSString).appendingPathComponent($0)) }.max()
            }
            return RunDeviceActivity(device: device, lastActiveAt: [captured, touched].compactMap { $0 }.max(), now: now)
        }
    }

    private static func modified(_ path: String) -> Date? {
        var info = stat()
        guard unsafe lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }
}
