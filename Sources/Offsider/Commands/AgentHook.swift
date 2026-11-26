import ArgumentParser
import Darwin
import Foundation
import OffsiderCore

/// The PreToolUse hook `offsider init` installs for Claude Code; Claude Code runs it, never a person or an agent.
struct AgentHookCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent-hook",
        abstract: "Answer an agent's permission check for one shell command (run by the agent, installed by init).",
        shouldDisplay: false,
        subcommands: [AgentHookClaude.self]
    )
}

struct AgentHookClaude: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "claude",
        abstract: "Read Claude Code's PreToolUse input on stdin and print its decision.",
        shouldDisplay: false
    )

    static let maximumInputBytes = 1 << 20

    func run() throws {
        let input = FileHandle.standardInput.readData(ofLength: Self.maximumInputBytes + 1)
        let home = Init.homeDirectoryPath()
        guard let answer = Self.answer(input, home: home, resolve: Self.liveResolve) else { return }
        Console.current.data(answer.json + "\n")
        Self.record(answer.verdict)
    }

    struct Answer: Equatable {
        let verdict: AgentHookPolicy.Verdict
        let json: String
    }

    /// Nil when the hook has nothing to say: not a Bash call, no watched tool in it, or a line Claude Code's own rules should decide.
    static func answer(_ input: Data?, home: String, managed: String = ManagedHarness.claudeDirectory, resolve: @escaping @Sendable (String) -> AgentHookPolicy.Target) -> Answer? {
        guard let input, input.count <= maximumInputBytes, let call = AgentHookInput.parse(input), call.tool == "Bash", AgentHookPolicy.mentionsWatchedTool(call.command) else {
            return nil
        }
        let unattended = call.permissionMode == "dontAsk"
            || AgentHookInput.deniesInsteadOfPrompting(home: home, managed: managed, read: { UntrustedRead.contents(atPath: $0, maxBytes: AgentPermissionRules.maxFileBytes) })
        let context = AgentHookPolicy.Context(unattended: unattended, knownPaths: Set(CommandEffect.table.keys), resolve: resolve)
        let verdict = AgentHookPolicy.evaluate(call.command, context: context)
        guard verdict.decision != .none else { return nil }
        return Answer(verdict: verdict, json: AgentHookInput.output(verdict))
    }

    /// Simulators and emulators by their id's shape or the AVD folder; phones by the sealed allow-list and managed policy, read only when one is named.
    @Sendable static func liveResolve(_ raw: String) -> AgentHookPolicy.Target {
        switch DeviceIDClassifier.classify(raw) {
        case .iosSimulator, .androidSerial:
            return .virtual
        case .iosDevice(let udid):
            return phone(platform: .ios, key: udid)
        case .androidName(let name):
            let target = phone(platform: .android, key: name)
            if target != .unplaced { return target }
            return AgentHookInput.isAVD(name, environment: ProcessInfo.processInfo.environment, home: Init.homeDirectoryPath()) ? .virtual : .unplaced
        default:
            return .unplaced
        }
    }

    static func phone(platform: DevicePlatform, key: String) -> AgentHookPolicy.Target {
        let policy = DevicePolicyGate.read(store: DevicePolicySources.store(), seal: KeychainDeviceAllowListSeal(), managed: LiveManagedPreferences())
        guard case .allowed(let allowance) = policy.decision(platform: platform, key: key) else { return .unplaced }
        return policy.drivesWhole(allowance) ? .testDevice(platform: platform, key: allowance.key) : .phone(platform: platform, key: allowance.key)
    }

    /// Each decision about a phone goes into the audit trail; each refusal into the caller's evidence run, as a line with no argument in it.
    static func record(_ verdict: AgentHookPolicy.Verdict) {
        for judged in verdict.judged {
            let device: (DevicePlatform, String, Bool)? = switch judged.target {
            case .testDevice(let platform, let key): (platform, key, true)
            case .phone(let platform, let key): (platform, key, false)
            default: nil
            }
            guard let device, let outcome = AgentHookInput.auditOutcome(judged.decision) else { continue }
            var trail = AuditTrail.live
            let command = judged.path
            trail.stamp = { AuditTrail.liveStamp(command: command) }
            trail.record([AuditEvent(outcome, platform: device.0, key: device.1, refusal: judged.code, testDevice: device.2)])
        }
        guard verdict.decision == .deny, let reason = verdict.reason else { return }
        let code = verdict.judged.first { $0.decision == .deny }?.code ?? "raw_tool"
        let command = verdict.judged.first { $0.decision == .deny }?.path ?? ""
        guard let run = try? RunRegistry.active(in: .live()) else { return }
        try? run.folder.append(RunManifestLine(
            command: "agent-hook", line: command.isEmpty ? nil : command, time: Date(), ms: 0, exit: Int(FailureReason.personRequired.exitCode.rawValue),
            reason: code, output: AgentHookInput.firstSentence(reason)
        ))
    }
}

/// Claude Code's hook input and output, and the settings the hook reads to know whether anyone will see a prompt.
enum AgentHookInput {
    struct Call: Equatable {
        let tool: String
        let command: String
        let permissionMode: String?
    }

    static func parse(_ data: Data) -> Call? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tool = object["tool_name"] as? String,
              let input = object["tool_input"] as? [String: Any], let command = input["command"] as? String else { return nil }
        return Call(tool: tool, command: command, permissionMode: object["permission_mode"] as? String)
    }

    static func output(_ verdict: AgentHookPolicy.Verdict) -> String {
        AgentHookPolicy.claudeOutput(verdict)
    }

    /// `permissions.denyInsteadOfPrompting` in the user's settings or in managed settings: a person said no one is there to answer a prompt.
    static func deniesInsteadOfPrompting(home: String, managed: String, read: (String) -> Data?) -> Bool {
        let folder = managed + "/managed-settings.d"
        let dropIns = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { folder + "/" + $0 }
        let files = [home + "/.claude/settings.json", managed + "/managed-settings.json"] + dropIns
        return files.contains { path in
            read(URL(fileURLWithPath: path).resolvingSymlinksInPath().path).map(AgentHookPolicy.deniesInsteadOfPrompting) ?? false
        }
    }

    /// The AVD folder the emulator reads, from the same variables; exact and case-sensitive.
    static func isAVD(_ name: String, environment: [String: String], home: String) -> Bool {
        let folder: String
        if let path = environment["ANDROID_AVD_HOME"], !path.isEmpty {
            folder = path
        } else if let path = environment["ANDROID_USER_HOME"] ?? environment["ANDROID_EMULATOR_HOME"], !path.isEmpty {
            folder = path + "/avd"
        } else {
            folder = home + "/.android/avd"
        }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).contains(name + ".ini")
    }

    static func auditOutcome(_ decision: AgentHookPolicy.Decision) -> AuditRecord.Outcome? {
        switch decision {
        case .allow: return .hookAllowed
        case .ask: return .hookAsked
        case .deny: return .hookDenied
        case .none: return nil
        }
    }

    static func firstSentence(_ text: String) -> String {
        guard let end = text.range(of: ". ") else { return text }
        return String(text[..<end.lowerBound]) + "."
    }
}
