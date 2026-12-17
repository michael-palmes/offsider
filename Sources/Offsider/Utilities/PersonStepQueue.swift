import Foundation
import OffsiderCore

/// Writes a refusal only a person can clear, and a run device leaving and coming back, into the caller's evidence run, so the morning's steps sit beside the captures.
/// Bound per command in `main.swift`; the default records nothing, so in-process tests never touch a developer's run.
@MainActor
final class PersonStepQueue {
    @TaskLocal static var current = PersonStepQueue(environment: nil, command: "", arguments: [])

    let environment: EvidenceRunEnvironment?
    let command: String
    let arguments: [String]
    private let start: Date

    nonisolated init(environment: EvidenceRunEnvironment?, command: String, arguments: [String]) {
        self.environment = environment
        self.command = command
        self.arguments = arguments
        start = environment?.now() ?? Date()
    }

    /// One manifest line with the failure's `ask`, when a run is active. Its arguments are redacted as a capture's are, and the ask too.
    func record(ask: String, exit: Int32, reason: String?, device: DeviceID?) {
        guard let environment, let run = try? RunRegistry.active(in: environment, device: device.map(RunDevice.init)) else { return }
        let now = environment.now()
        let args = Unattended.typedTextCommands.contains(command) ? nil : SelectorRedaction.redacted(arguments).map { LogRedactor.redact($0).text }
        let line = RunManifestLine(
            command: command, device: device?.rawValue, platform: device?.platform.rawValue, time: start, ms: Int((now.timeIntervalSince(start) * 1000).rounded()),
            exit: Int(exit), reason: reason, args: args, ask: LogRedactor.redact(ask).text
        )
        do {
            try run.folder.append(line)
        } catch {
            let message = TerminalText.line(OffsiderCommand.message(for: error), cap: TerminalText.maxErrorCharacters)
            Console.current.line(
                "Warning: could not add this step to \(run.folder.file(RunFolder.manifestName)): \(message)",
                person: .warning("This step is missing from the run's manifest: \(message)")
            )
        }
    }

    /// The command failed because `device` has gone: its run gets one `device_left` line per drop.
    func recordDeviceLeft(_ device: RunDevice, reason: String?) {
        guard let environment else { return }
        RunRegistry.noteDeviceLeft(device, command: command, reason: reason, in: environment)
    }

    /// The command worked: each of `devices` that had left gets one `device_back` line; one that had not costs one `open`.
    func recordDevicesBack(_ devices: [RunDevice]) {
        guard let environment else { return }
        RunRegistry.noteDevicesBack(devices, command: command, in: environment)
    }
}
