import ArgumentParser
import Darwin
import Foundation
import OffsiderCore
import OffsiderIOSDevice

/// The detached broker `offsider` starts for a physical device; an internal entry point, not a supported command.
struct DeviceSessionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-session",
        shouldDisplay: false,
        subcommands: [DeviceSessionServe.self]
    )
}

struct DeviceSessionServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "serve", shouldDisplay: false)

    @Option(name: .customLong("device"), help: ArgumentHelp("The iPhone or iPad to serve.", valueName: "id"))
    var device: String

    @MainActor
    func run() async throws {
        BrokerLimits.apply()
        let udid = device.trimmingCharacters(in: .whitespaces)
        // Gated again here, before CoreDevice opens, since anything can start this entry point directly.
        guard case .iosDevice(let canonical) = DeviceIDClassifier.classify(udid) else {
            throw CLIError(errorDescription: "\(udid) is not a physical iPhone or iPad UDID.", reason: .invalidDeviceID)
        }
        let key = canonical.uppercased()
        let allowance = try DeviceRouter.requireAllowed(platform: .ios, key: key, rawID: udid, gate: DevicePolicyGate.current)
        let policy = DevicePolicyGate.current.policy()
        let idleSeconds = Self.idleSeconds(for: allowance, policy: policy, environment: ProcessInfo.processInfo.environment)
        let audit = CommandScope.current.audit
        let store = DeviceSessionStore(root: OffsiderPrivateDirectory.root)
        let socket = try store.socketPath(udid: udid)
        let log: IOSDeviceLog = { level, message in
            guard level != .debug else { return }
            let stamp = ISO8601DateFormatter().string(from: Date())
            FileHandle.standardOutput.write(Data("\(stamp) \(message)\n".utf8))
        }
        var host = IOSDeviceHost.live()
        if Timings.isEnabled {
            host.timing = .printing { line in FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
        }
        let usbmux = host.usbmux
        let recheck: DeviceSessionRecheck = {
            if let refusal = Self.allowanceRefusal(key: key, gate: Self.freshGate) {
                SessionAudit.noteLapse(platform: .ios, key: key, gate: Self.freshGate, audit: audit)
                return refusal
            }
            guard let refusal = DeviceSessionServer.usbRefusal(udid: udid, usbmux: usbmux) else { return nil }
            audit.noteRefusal(platform: .ios, key: key, code: SessionAudit.notWired, managed: false)
            return refusal
        }
        let server = DeviceSessionServer(
            udid: udid,
            socketPath: socket,
            hardware: CoreDeviceSessionHardware(udid: udid, host: host, log: log),
            store: store,
            idleTimeout: .seconds(idleSeconds),
            recheck: recheck,
            idleSleep: { await Self.sleepTestDevice(udid: udid, key: key, store: store, gate: Self.freshGate) },
            log: log
        )
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { server.requestStop() } }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        SessionAudit.noteBroker(allowance, policy: policy, audit: audit)
        let idleWatch = Task { @MainActor in
            await SessionIdleWatch.run(platform: .ios, key: key, idleSeconds: idleSeconds, gate: Self.freshGate) {
                log(.info, "Stopping: \(udid) is no longer a test device, so its next session is shorter")
                server.requestStop()
            }
        }
        defer { idleWatch.cancel() }
        try await server.run()
    }

    /// How long the broker stays idle: what the environment asks for, held to the limit on a phone in personal use.
    @MainActor
    static func idleSeconds(for allowance: DeviceAllowance, policy: PhysicalDevicePolicy, environment: [String: String]) -> Int {
        min(DeviceSessionServer.idleSeconds(environment), SessionIdleOption.limit(.ios, testDevice: policy.drivesWhole(allowance)))
    }

    /// Reads the allow-list, its seal and managed policy afresh on every call, unlike the once-per-process gate a command uses.
    static let freshGate = DevicePolicyGate(policy: {
        DevicePolicyGate.read(store: DevicePolicySources.store(), seal: KeychainDeviceAllowListSeal(), managed: LiveManagedPreferences())
    })

    /// A test device whose screen Offsider has not already put to sleep; read afresh, since the allowance may have changed.
    static func sleepsWhenIdle(udid: String, key: String, store: DeviceSessionStore, gate: DevicePolicyGate) -> Bool {
        guard case .allowed(let allowance) = gate.decision(platform: .ios, key: key), gate.policy().drivesWhole(allowance) else { return false }
        return !store.isMarkedAsleep(udid: udid)
    }

    /// Through the runner, which reads the screen first, as a blind press would light one already dark; a failure is noted, since the session is ending anyway.
    @MainActor
    static func sleepTestDevice(udid: String, key: String, store: DeviceSessionStore, gate: DevicePolicyGate) async {
        guard sleepsWhenIdle(udid: udid, key: key, store: store, gate: gate), case .allowed(let allowance) = gate.decision(platform: .ios, key: key) else { return }
        let backend = IOSDeviceBackend.make(logger: OffsiderLogger())
        IOSDevicePinning.configure(backend, allowance: allowance, policy: gate.policy(), profileBundleID: { nil })
        backend.runnerAllowance = allowance
        do {
            _ = try await backend.sleepScreen(DeviceID(rawValue: udid, platform: .ios))
        } catch {
            Console.current.data("Note: could not turn off the screen of \(udid): \(DeviceAccessAllow.reason(error)). Run `offsider sleep --device \(udid)`.\n", to: .err)
        }
        await backend.close()
    }

    /// The refusal a command would get now, through the same gate; nil while the device is still allowed.
    static func allowanceRefusal(key: String, gate: DevicePolicyGate) -> IOSDeviceError? {
        do {
            try gate.require(platform: .ios, key: key)
            return nil
        } catch let error as CLIError {
            let keychain = [.keychainLocked, .personRequired].contains(error.reason)
            return IOSDeviceError(.notAllowed, error.userFacingDescription, hint: keychain ? error.hint : error.hint ?? "offsider devices add")
        } catch {
            return IOSDeviceError(.notAllowed, "\(key) could not be checked against the allow-list (\(error)), so its device session stopped.", hint: "offsider devices add")
        }
    }
}
