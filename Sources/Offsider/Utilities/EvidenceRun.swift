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

    static func live() -> EvidenceRunEnvironment {
        EvidenceRunEnvironment(
            variables: ProcessInfo.processInfo.environment,
            runsDirectory: { try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.runsDirectoryName) },
            processes: .live,
            selfPID: getpid(),
            parentPID: getppid(),
            now: { Date() },
            timeZone: .current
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

    static func fileName(stem: String) -> String {
        stem + suffix
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    init(dir: String, startedAt: Date, endedAt: Date, endedBy: String? = nil, devices: [RunDevice] = []) {
        self.dir = dir
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.endedBy = endedBy
        self.devices = devices.isEmpty ? nil : devices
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
    }

    /// `explicit` (default `masks`) is all a restart of the active run adds; under one lock, so two starts never bind one device twice.
    static func start(
        _ path: String, label: String?, masks: RunMasks, explicit: RunMasks? = nil, lasting: TimeInterval = TimeInterval(RunExpiry.defaultDays) * 86_400,
        devices: [RunDevice] = [], in environment: EvidenceRunEnvironment
    ) throws -> Started {
        guard case .none = environment.override else {
            return try startLocked(path, label: label, masks: masks, explicit: explicit, lasting: lasting, devices: devices, in: environment)
        }
        let lock = Darwin.open(try environment.runsDirectory(), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard lock >= 0 else { throw unavailable("Could not lock this user's run records (open failed, errno \(errno)).") }
        defer { Darwin.close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            guard errno == EINTR else { throw unavailable("Could not lock this user's run records (flock failed).") }
        }
        defer { flock(lock, LOCK_UN) }
        return try startLocked(path, label: label, masks: masks, explicit: explicit, lasting: lasting, devices: devices, in: environment)
    }

    private static func startLocked(
        _ path: String, label: String?, masks: RunMasks, explicit: RunMasks?, lasting: TimeInterval, devices: [RunDevice], in environment: EvidenceRunEnvironment
    ) throws -> Started {
        let dir = absolute(path)
        let explicit = explicit ?? masks
        let devices = unique(devices)
        var owner: ProcessIdentity?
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
        let expires = owner == nil ? nil : now.addingTimeInterval(lasting)
        var addedMasks = false
        let (state, continued, unchanged) = try folder.locked { () throws -> (RunState, Bool, Bool) in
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
        if let owner {
            let record = RunRecord(dir: dir, label: state.label, startedAt: now, masks: masks, owner: owner, expires: expires, devices: devices)
            try OffsiderPrivateDirectory.writeAtomically(try record.encoded(), named: record.fileName, in: try environment.runsDirectory())
        }
        return Started(folder: folder, state: state, continued: continued, unchanged: unchanged, writableByOthers: prepared.writableByOthers, addedMasks: addedMasks)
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
            return [try timeline(ending: folder, at: environment.now())]
        case .none:
            let records = try sessionRecords(of: environment).filter { record in
                (dir.map { record.dir == $0 } ?? true) && (device.map { record.deviceList.contains($0) } ?? true)
            }
            return try records.map { record in
                OffsiderPrivateDirectory.removeFile(named: record.fileName, in: try environment.runsDirectory())
                // An untrusted folder is left untouched: stopping only forgets the run, so a new `run start` can begin.
                guard let trusted = try? trusted(record) else {
                    let state = RunState(label: record.label, startedAt: record.startedAt, stoppedAt: environment.now(), endedBy: "run-stop", masks: record.masks, devices: record.deviceList)
                    return RunTimeline(dir: record.dir, state: state, entries: [], unrecorded: [])
                }
                return try timeline(ending: trusted, at: environment.now())
            }
        }
    }

    private static func timeline(ending folder: RunFolder, at now: Date) throws -> RunTimeline {
        let state = try end(folder, by: "run-stop", at: now)
        let read = folder.manifestRead()
        return RunTimeline(dir: folder.path, state: state, entries: read.lines, unrecorded: read.truncated ? [] : folder.unrecorded(given: read.lines), manifestTruncated: read.truncated)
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
        let marker = EndedRunMarker(dir: record.dir, startedAt: record.startedAt, endedAt: environment.now(), endedBy: reason == "expired" ? reason : nil, devices: record.deviceList)
        if let data = marker.encoded() {
            try? OffsiderPrivateDirectory.writeAtomically(data, named: EndedRunMarker.fileName(stem: record.stem), in: directory)
        }
        OffsiderPrivateDirectory.removeFile(named: record.fileName, in: directory)
        if (try? trusted(record)) != nil { try? end(RunFolder(path: record.dir), by: reason, at: environment.now()) }
    }

    /// The folder of the latest run whose session has exited, until a `run start` there or a day after it was ended; nil under `OFFSIDER_RUN`.
    static func endedWithSession(in environment: EvidenceRunEnvironment) -> String? {
        endedRun(in: environment)?.dir
    }

    /// The latest ended run's folder and devices, and whether it ended at its expiry rather than with its session.
    static func endedRun(in environment: EvidenceRunEnvironment) -> (dir: String, expired: Bool, devices: [RunDevice])? {
        guard case .none = environment.override else { return nil }
        let waiting = ((try? allRecords(in: environment)) ?? []).filter { !environment.processes.isAlive($0.owner) }
            .map { (dir: $0.dir, startedAt: $0.startedAt, expired: false, devices: $0.deviceList) }
        let ended = endedMarkers(in: environment).map { (dir: $0.marker.dir, startedAt: $0.marker.startedAt, expired: $0.marker.endedBy == "expired", devices: $0.marker.devices ?? []) }
        return (waiting + ended).max { $0.startedAt < $1.startedAt }.map { ($0.dir, $0.expired, $0.devices) }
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
        if case .off = environment.override { return ([], []) }
        let ended = try endStale(in: environment)
        var runs: [RunStatusEntry] = []
        if case .folder(let path) = environment.override, let state = try folderState(RunFolder(path: path)), state.stoppedAt == nil {
            let counts = counts(in: RunFolder(path: path))
            runs.append(RunStatusEntry(dir: path, label: state.label, startedAt: state.startedAt, owner: nil, files: counts.files, expires: state.expires, personSteps: counts.personSteps))
        }
        let records = try all ? allRecords(in: environment) : device.map { try record(of: environment, device: $0).map { [$0] } ?? [] } ?? sessionRecords(of: environment)
        runs += records.map { record in
            let counts = counts(in: RunFolder(path: record.dir))
            return RunStatusEntry(
                dir: record.dir, label: record.label, startedAt: record.startedAt, owner: record.owner, files: counts.files, expires: record.expires,
                personSteps: counts.personSteps, devices: record.deviceList
            )
        }
        return (runs, ended)
    }

    static func files(in folder: RunFolder) -> Int {
        folder.manifest().filter { $0.file != nil }.count
    }

    /// The numbered files and the steps waiting for a person, from one read of the manifest.
    static func counts(in folder: RunFolder) -> (files: Int, personSteps: Int) {
        let lines = folder.manifest()
        return (lines.filter { $0.file != nil }.count, lines.filter { $0.ask != nil }.count)
    }
}
