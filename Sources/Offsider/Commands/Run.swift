import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Number this session's screenshots and logs into one folder with a manifest, for a report",
        discussion: """
        After `run start <dir>`, every screenshot, logs and batch screenshot step from this session (the agent or \
        terminal that ran `run start`, found through the process's parents) is also written to <dir> as \
        NNNN-<command>-<HH.MM.SS>.<ext>, and manifest.ndjson gets one line per capture, failures included. \
        `run stop --summary` ends the run and prints its counts and latest 20 entries (`--all` for every one). A run masks password fields and email addresses in \
        every capture unless started with --no-mask-secure or --no-mask-emails; its masks apply on top of the capture's own, \
        and a capture's --no-mask-secure never drops the run's. `run start` again on the active folder adds the masks its \
        flags name and never removes one. A run ends on its own after --expires (7 days by default; `run status` shows when), and \
        its folder is never deleted. A folder `run start` creates gets a .gitignore of `*` and a .metadata_never_index, so Spotlight \
        leaves its captures out of its index. The one exception: `screenshot --mask-skip-beneath` leaves the run's email and id matches unpainted on a \
        screen beneath a page; password fields always stay masked. OFFSIDER_RUN=off records nothing, and says so once beside a run; OFFSIDER_RUN=<dir> \
        records into <dir> whatever the session, with the default masks unless `run start` set others there, so `run start <dir> \
        --mask-id <id>` under that variable prepares a folder alone. `run start <dir> --device <id>` \
        (repeatable) binds the run to those devices: their captures go to it, and other devices' to the session's run with no \
        --device, if one is live. A device is in at most one live run of the session. A run device that drops off adds \
        `device_left` to the manifest, and its next working command `device_back`. `run status --morning` is the screen to \
        read after a night: steps waiting for a person in full, devices that left, failures by reason, idle devices.
        """,
        subcommands: [RunStart.self, RunStop.self, RunStatus.self]
    )
}

/// `--device` as a run binds it: the id commands route to, with an AVD name resolved to its emulator's serial.
enum RunDeviceArgument {
    @MainActor
    static func resolve(_ raw: String, name resolveName: (String) async throws -> String = liveName) async throws -> RunDevice {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch DeviceIDClassifier.classify(id) {
        case .iosSimulator(let udid), .iosDevice(let udid):
            return RunDevice(platform: .ios, id: udid)
        case .androidSerial(let port):
            return RunDevice(platform: .android, id: "emulator-\(port)")
        case .androidName(let name):
            return RunDevice(platform: .android, id: try await resolveName(name))
        case .androidNetworkSerial(let serial):
            throw AndroidError.networkDevice(serial)
        case .empty, .unrecognised:
            throw CLIError(errorDescription: "Device \(id) is not a device ID Offsider recognises. Run `offsider devices` to find device IDs.", reason: .invalidDeviceID, hint: "offsider devices")
        }
    }

    /// The device a command named, read from its id alone with nothing resolved, for a failure that came before routing; a USB serial stays as it is, which is what a run records for a phone.
    nonisolated static func parsed(_ raw: String) -> RunDevice? {
        switch DeviceIDClassifier.classify(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .iosSimulator(let udid), .iosDevice(let udid): return RunDevice(platform: .ios, id: udid)
        case .androidSerial(let port): return RunDevice(platform: .android, id: "emulator-\(port)")
        case .androidName(let name): return RunDevice(platform: .android, id: name)
        case .androidNetworkSerial, .empty, .unrecognised: return nil
        }
    }

    /// adb's host-side device list, as routing reads it; nothing reaches a device.
    @MainActor
    static func liveName(_ name: String) async throws -> String {
        try await CommandScope.current.adopt(AndroidBackend.make(logger: OffsiderLogger())).resolveAndroidName(name)
    }

    @MainActor
    static func resolve(_ raw: [String]) async throws -> [RunDevice] {
        var devices: [RunDevice] = []
        for id in raw { devices.append(try await resolve(id)) }
        return devices
    }
}

/// The environment `main.swift` bound for this command; a run command without one cannot work.
@MainActor
private func runEnvironment() throws -> EvidenceRunEnvironment {
    guard let environment = EvidenceRecorder.current.environment else {
        throw RunRegistry.unavailable("Evidence runs are not available to this command.")
    }
    return environment
}

struct RunStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Start recording this session's screenshots and logs into a folder (a new one is created 0700)"
    )

    @Argument(help: ArgumentHelp("The run's folder; created when missing. A stopped run's folder continues its numbering.", valueName: "dir"))
    var dir: String

    @Option(help: ArgumentHelp("A name for the run, shown in the summary.", valueName: "text"))
    var label: String?

    @Flag(name: .customLong("mask-secure"), inversion: .prefixedNo, help: "Mask password fields in every capture of the run, on top of its own masks (the default).")
    var maskSecure: Bool?

    @Flag(name: .customLong("mask-emails"), inversion: .prefixedNo, help: "Mask email addresses in every capture of the run, on top of its own masks (the default).")
    var maskEmails: Bool?

    @Option(name: .customLong("mask-id"), parsing: .upToNextOption, help: ArgumentHelp("Mask elements with this id in every capture of the run, on top of its own masks. Repeatable.", valueName: "id"))
    var maskIDs: [String] = []

    @Option(name: .customLong("mask-file"), help: ArgumentHelp(
        "Apply this mask file (offsider.mask.json format) to every capture of the run, whatever the working folder, on top of an offsider.mask.json found there. Repeatable.",
        valueName: "path"
    ))
    var maskFiles: [String] = []

    @Option(help: ArgumentHelp("How long the run records before it ends on its own: <n>d, 1 to 30 days (default 7d). Its folder is kept.", valueName: "days"))
    var expires: String?

    @Option(name: .customLong("device"), help: ArgumentHelp("Record only this device's captures into the run. Repeatable; a device is in one live run of the session at most.", valueName: "id"))
    var devices: [String] = []

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    func validate() throws {
        guard expires.map({ RunExpiry.seconds($0) != nil }) ?? true else { throw ValidationError("--expires takes <n>d, 1 to \(RunExpiry.maximumDays) days, such as 7d.") }
    }

    @MainActor
    func run() async throws {
        let environment = try runEnvironment()
        let lasting = expires.flatMap(RunExpiry.seconds) ?? TimeInterval(RunExpiry.defaultDays) * 86_400
        let files = try Self.maskFilePaths(maskFiles)
        let masks = RunMasks(secure: maskSecure ?? true, emails: maskEmails ?? true, ids: maskIDs, files: files)
        let explicit = RunMasks(secure: maskSecure == true, emails: maskEmails == true, ids: maskIDs, files: files)
        let bound = try await RunDeviceArgument.resolve(devices)
        let started = try RunRegistry.start(dir, label: label, masks: masks, explicit: explicit, lasting: lasting, devices: bound, in: environment)
        let path = started.folder.path
        let console = Console.current
        if !started.state.masks.secure {
            console.hold(
                "Warning: this run does not mask password fields, so a capture with --no-mask-secure or OFFSIDER_MASK_SECURE=0 shows them.",
                person: .warning("This run does not mask password fields; a capture with --no-mask-secure shows them")
            )
        }
        if started.writableByOthers {
            console.hold("Warning: other users can write to \(path), so they could add or change files in the run.", person: .warning("Other users can write to this run's folder"))
        }
        let start: StartPersonView.RunStart
        if started.unchanged || started.tookOver, expires != nil {
            let until = started.state.expires.map { " (it ends \(RunClock.iso($0, timeZone: environment.timeZone)))" } ?? ""
            console.hold(
                "Warning: --expires does not change a run that is already active\(until); run `offsider run stop`, then start it again with --expires.",
                person: .warning("--expires does not change an active run; stop it and start again")
            )
        }
        if started.unchanged {
            start = .active(added: started.addedMasks || !started.addedDevices.isEmpty)
            console.hold(Self.activeRunLine(path: path, masks: started.state.masks, added: started.addedMasks, devices: started.addedDevices), person: nil)
        } else if started.tookOver {
            start = .continued(next: started.state.next)
            console.hold(Self.tookOverLine(path: path, state: started.state), person: nil)
        } else if started.continued {
            start = .continued(next: started.state.next)
            console.hold("Continuing the run in \(path) from \(RunFolder.numberText(started.state.next)).", person: nil)
        } else {
            start = .started
            let from = bound.isEmpty ? "this session" : RunDevice.names(bound)
            console.hold("Started a run in \(path); screenshots and logs from \(from) are numbered into it. Run `offsider run stop --summary` when done.", person: nil)
        }
        if json {
            return console.data(started.state.startJSONLine(dir: path, continued: started.continued, tookOver: started.tookOver, timeZone: environment.timeZone) + "\n")
        }
        console.show(StartPersonView.runStarted(path: path, state: started.state, start: start))
    }

    /// Each `--mask-file` as the run records it (absolute, links above it resolved), once it reads and checks as a found `offsider.mask.json` does.
    static func maskFilePaths(_ raw: [String]) throws -> [String] {
        var paths: [String] = []
        for file in raw {
            let path = RunRegistry.absolute(file)
            _ = try MaskConfigs.load(file: path)
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    /// What `run start` says when it took over a run whose session exited.
    static func tookOverLine(path: String, state: RunState) -> String {
        "Took over the run in \(path)\(RunDevice.phrase(state.devices)) from the session that started it; numbering carries on from \(String(format: "%03d", state.next)), masks in force: \(state.masks.summary)."
    }

    /// What `run start` says when this session's run already writes to the folder.
    static func activeRunLine(path: String, masks: RunMasks, added: Bool, devices: [RunDevice] = []) -> String {
        let joined = devices.isEmpty ? "" : "Added \(RunDevice.names(devices)) to the active run in \(path). "
        let line = joined + (added
            ? "Added masks to the active run in \(path); masks now in force: \(masks.summary)."
            : "A run is already active in \(path) for this session; masks in force: \(masks.summary).")
        return masks.isEmpty ? line : line + " To remove one, run `offsider run stop`, then start the run again."
    }
}

struct RunStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "End this session's runs, or only the one in <dir> or the one recording --device; --summary prints each timeline"
    )

    @Argument(help: ArgumentHelp("Stop only the run in this folder.", valueName: "dir"))
    var dir: String?

    @Option(help: ArgumentHelp("Stop only the run this device records into, with every device it names.", valueName: "id"))
    var device: String?

    @Flag(help: "Print the run's timeline: counts of entries, files, failures and unrecorded files, then the latest 20 entries.")
    var summary = false

    @Flag(help: "With --summary or --json, list every entry, not only the latest 20.")
    var all = false

    @Flag(name: .customLong("json"), help: "Print each stopped run's timeline as one JSON line to stdout, its latest 20 entries unless --all; human text goes to stderr.")
    var json = false

    func validate() throws {
        if all, !summary, !json { throw ValidationError("--all goes with --summary or --json.") }
    }

    @MainActor
    func run() async throws {
        let environment = try runEnvironment()
        let console = Console.current
        let bound = try await RunDeviceArgument.resolve(device.map { [$0] } ?? []).first
        let timelines = try RunRegistry.stop(dir: dir, device: bound, in: environment)
        guard !timelines.isEmpty else {
            return json ? console.data(RunState.noneJSONLine + "\n") : console.show(StartPersonView.noRun)
        }
        if timelines.count > 1, dir == nil, bound == nil {
            console.notice(.note("Stopped all \(timelines.count) runs of this session", agent: "Stopped all \(timelines.count) runs of this session; `offsider run stop <dir>` stops one."))
        }
        for var timeline in timelines {
            timeline.recent = all ? nil : RunTimeline.recentDefault
            if json {
                if let note = timeline.unreadNote { console.line("Warning: " + note, person: .warning(note)) }
                console.data(timeline.jsonLine(timeZone: environment.timeZone) + "\n")
            } else {
                console.show(StartPersonView.runStopped(timeline, summary: summary, now: environment.now(), timeZone: environment.timeZone))
            }
        }
    }
}

struct RunStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show this session's runs and their devices, the one --device records into, or with --all every live run of this user; runs whose session has exited are ended"
    )

    @Flag(help: "List every live run of this user, not only this session's.")
    var all = false

    @Option(help: ArgumentHelp("Show only the run this device's captures record into.", valueName: "id"))
    var device: String?

    @Flag(help: "One short screen per run for the person who comes back to it: steps waiting for them in full, devices that left and came back, failures by reason, idle devices.")
    var morning = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    @MainActor
    func run() async throws {
        let environment = try runEnvironment()
        let bound = try await RunDeviceArgument.resolve(device.map { [$0] } ?? []).first
        let console = Console.current
        if morning {
            let digest = try RunRegistry.morning(all: all, device: bound, in: environment)
            if json { return console.data(RunMorning.jsonLine(runs: digest.runs, ended: digest.ended, timeZone: environment.timeZone) + "\n") }
            return console.show(RunMorning.page(runs: digest.runs, ended: digest.ended, none: "No run is active, and none ended in the last day.", now: environment.now(), timeZone: environment.timeZone))
        }
        let status = try RunRegistry.status(all: all, device: bound, in: environment)
        if json {
            return console.data(RunStatusEntry.jsonLine(runs: status.runs, ended: status.ended, timeZone: environment.timeZone) + "\n")
        }
        let lastEnded = status.runs.isEmpty && status.ended.isEmpty ? RunRegistry.endedRun(in: environment).map { (dir: $0.dir, expired: $0.expired, start: RunRegistry.startCommand($0.dir, devices: $0.devices), takesOver: $0.resumable) } : nil
        console.show(StartPersonView.runStatus(runs: status.runs, ended: status.ended, lastEnded: lastEnded, now: environment.now(), timeZone: environment.timeZone))
    }
}
