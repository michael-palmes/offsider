import ArgumentParser
import Darwin
import Foundation
import OffsiderAndroid
import OffsiderCore

/// The detached broker that keeps an Android device's UiAutomation helper warm between commands; an internal entry point, not a supported command.
struct AndroidSessionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "android-session",
        shouldDisplay: false,
        subcommands: [AndroidSessionServe.self]
    )
}

struct AndroidSessionServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "serve", shouldDisplay: false)

    @Option(name: .customLong("device"), help: ArgumentHelp("The emulator or USB phone to serve.", valueName: "serial"))
    var device: String

    @MainActor
    func run() async throws {
        BrokerLimits.apply()
        // Read before anything else, while the executable on disk is still the one running.
        let requirement = try PeerCodeIdentity.ownRequirement()
        let serial = device.trimmingCharacters(in: .whitespaces)
        var allowance: DeviceAllowance?
        // Gated again here, before anything reaches the device, since anything can start this entry point directly.
        switch DeviceIDClassifier.classify(serial) {
        case .androidSerial:
            break
        case .androidName:
            guard ProcessInfo.processInfo.environment["OFFSIDER_ANDROID_SESSION"]?.lowercased() == "on" else {
                throw CLIError(errorDescription: "A USB phone keeps its helper warm only with OFFSIDER_ANDROID_SESSION=on.", reason: .usage)
            }
            allowance = try DeviceRouter.requireAllowed(platform: .android, key: serial, rawID: serial, gate: DevicePolicyGate.current)
        default:
            throw CLIError(errorDescription: "\(serial) is not an Android emulator or USB phone serial.", reason: .invalidDeviceID)
        }
        var host = AndroidHost.cli()
        // The broker outlives every command, so it never holds a command's device lock.
        host.claimDevice = { _ in }
        let log: AndroidLog = { level, message in
            guard level != .debug else { return }
            let stamp = ISO8601DateFormatter().string(from: Date())
            FileHandle.standardOutput.write(Data("\(stamp) \(message)\n".utf8))
        }
        let backend = AndroidBackend(host: host, log: log)
        if let allowance {
            backend.appScopes[serial] = DeviceRouter.appScope(for: allowance, policy: DevicePolicyGate.current.policy(), profilePackage: { nil })
        }
        // Only a binary that satisfies this broker's own designated requirement gets a byte; a refusal is one line in its log.
        let broker = try await backend.warmHelperBroker(for: serial, admits: { client in
            let verdict = PeerCodeIdentity.check(peer: client, requirement: requirement)
            if !verdict.accepted {
                log(.info, "Refused pid \(verdict.pid): it is not this Offsider build (\(verdict.detail ?? "no reason given"))")
            }
            return verdict.accepted
        })
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { broker.requestStop() } }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        var watch: Task<Void, Never>?
        var idleWatch: Task<Void, Never>?
        if let allowance {
            let audit = CommandScope.current.audit
            SessionAudit.noteBroker(allowance, policy: DevicePolicyGate.current.policy(), audit: audit)
            watch = Task { @MainActor in
                await Self.watchAllowance(serial: serial, gate: DeviceSessionServe.freshGate, audit: audit) { code in
                    log(.info, "Stopping: \(serial) is no longer allowed (\(code))")
                    broker.requestStop()
                }
            }
            idleWatch = Task { @MainActor in
                await SessionIdleWatch.run(platform: .android, key: serial, idleSeconds: broker.idleSeconds, gate: DeviceSessionServe.freshGate) {
                    log(.info, "Stopping: \(serial) is no longer a test device, so its next session is shorter")
                    broker.requestStop()
                }
            }
        }
        defer {
            watch?.cancel()
            idleWatch?.cancel()
        }
        try await broker.run()
        await backend.close()
    }

    /// How often a phone's warm helper asks whether the phone is still allowed, as the iPhone broker does.
    static let recheckInterval: Duration = .seconds(30)

    /// Reads the allow-list, its seal and managed policy afresh every `interval`; the first refusal is noted for the audit trail and stops the helper.
    @MainActor
    static func watchAllowance(
        serial: String, gate: DevicePolicyGate, interval: Duration = recheckInterval, audit: CommandAudit,
        sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }, stop: @MainActor (String) -> Void
    ) async {
        while !Task.isCancelled {
            await sleep(interval)
            guard !Task.isCancelled else { return }
            let refusal = await Task.detached { SessionAudit.noteLapse(platform: .android, key: serial, gate: gate, audit: audit) }.value
            if let refusal {
                stop(refusal.code)
                return
            }
        }
    }
}
