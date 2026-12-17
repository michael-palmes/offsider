import Foundation
import OffsiderCore
import OffsiderIOSDevice
import Testing
@testable import Offsider
@testable import OffsiderAndroid

@Suite("--session-idle", .serialized)
@MainActor
struct SessionIdleOptionTests {
    @Test("it sets exactly the idle variables the three brokers read")
    func namesEveryBrokerVariable() {
        #expect(Set(SessionIdleOption.variables) == [
            SimulatorSessionSettings.idleVariable, HelperBrokerSettings.idleVariable, DeviceSessionManager.idleVariable,
        ])
    }

    @Test("a whole number from 1 to 3600 is taken, anything else refused", arguments: [
        ("1", 1), ("600", 600), (" 3600 ", 3600), ("0", nil), ("3601", nil), ("-5", nil), ("1.5", nil), ("soon", nil), ("", nil),
    ] as [(String, Int?)])
    func range(value: String, seconds: Int?) {
        #expect(SessionIdleOption.seconds(value) == seconds)
    }

    @Test("a phone in personal use is held to its broker's own default, so there the option only shortens")
    func personalLimitsAreTheDefaults() {
        #expect(SessionIdleOption.personalPhoneLimits[.ios] == DeviceSessionServer.defaultIdleSeconds)
        #expect(SessionIdleOption.personalPhoneLimits[.android] == HelperBrokerSettings.defaultIdleSeconds)
    }

    static func allowance(_ platform: DevicePlatform, testDevice: Bool) -> DeviceAllowance {
        let key = platform == .ios ? "00008130-0000000000000ABC" : AuditHookTests.phone().key
        return DeviceAllowance(platform: platform, key: key, name: "Test Phone", added: PolicyFixtures.added, expires: nil, apps: [AuditHookTests.pin], testDevice: testDevice)
    }

    /// Gates `allowance` as routing does, with `--session-idle seconds`; returns the refusal, if any, and the audit lines it left.
    static func gate(_ allowance: DeviceAllowance, seconds: Int?) async throws -> (refusal: CLIError?, lines: [[String: Any]]) {
        var refusal: CLIError?
        let gate = AuditHookTests.gate([allowance])
        let lines = try await AuditHookTests.recorded(gate: gate) { scope, _ in
            do {
                _ = try DeviceRouter.$sessionIdle.withValue({ seconds }) {
                    try DeviceRouter.requireAllowed(platform: allowance.platform, key: allowance.key, rawID: allowance.key, gate: gate, scope: scope)
                }
            } catch let error as CLIError {
                refusal = error
                await #expect(throws: CLIError.self) { try await scope.run { throw error } }
            }
        }
        return (refusal, lines)
    }

    @Test("past its default on a phone in personal use is refused before anything is sent, naming the limit", arguments: [
        (DevicePlatform.ios, 301, 300), (.ios, 3600, 300), (.android, 61, 60), (.android, 3600, 60),
    ] as [(DevicePlatform, Int, Int)])
    func personalPhoneRefused(platform: DevicePlatform, seconds: Int, limit: Int) async throws {
        let (refusal, lines) = try await Self.gate(Self.allowance(platform, testDevice: false), seconds: seconds)
        #expect(refusal?.reason == .usage)
        #expect(refusal?.reason.exitCode.rawValue == 64)
        #expect(refusal?.errorDescription?.contains("--session-idle may be at most \(limit) seconds on it") == true)
        #expect(refusal?.errorDescription?.hasSuffix("Nothing was sent.") == true)
        #expect(refusal?.hint == "--session-idle \(limit)")
        #expect(lines.count == 1 && lines[0]["outcome"] as? String == "refused" && lines[0]["refusal"] as? String == "personal_phone")
    }

    @Test("a phone in personal use takes the option up to its default, and with no option is not checked", arguments: [
        (DevicePlatform.ios, 300), (.ios, 30), (.android, 60), (.android, 1),
    ] as [(DevicePlatform, Int)])
    func personalPhoneShorter(platform: DevicePlatform, seconds: Int) async throws {
        #expect(try await Self.gate(Self.allowance(platform, testDevice: false), seconds: seconds).refusal == nil)
        #expect(try await Self.gate(Self.allowance(platform, testDevice: false), seconds: nil).refusal == nil)
    }

    @Test("an added test device takes up to an hour", arguments: [DevicePlatform.ios, .android])
    func testDeviceTakesAnHour(platform: DevicePlatform) async throws {
        #expect(try await Self.gate(Self.allowance(platform, testDevice: true), seconds: 3600).refusal == nil)
    }

    @Test("a simulator takes up to an hour, as does a command with no device")
    func virtualDevicesTakeAnHour() async throws {
        let route = try await DeviceRouter.$sessionIdle.withValue({ 3600 }) {
            try await DeviceRouter.route("00000000-0000-0000-0000-000000000001", logger: OffsiderLogger(), scope: CommandScope())
        }
        #expect(route.allowance == nil)
        let result = try await TestHelpers.runOffsiderCommandSeparated("--session-idle 3600 guide")
        #expect(result.exitCode == 0)
    }

    @Test("the option wins over each variable, and every broker reads the option's value")
    func winsOverTheVariables() throws {
        let saved = SessionIdleOption.variables.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        defer {
            for (name, value) in saved {
                if let value { setenv(name, value, 1) } else { unsetenv(name) }
            }
        }
        for name in SessionIdleOption.variables { setenv(name, "45", 1) }
        let options = try GlobalOptions.parse(["--session-idle", "900"])
        var chosen: Int?
        options.apply(choosing: { chosen = $0 })
        #expect(chosen == 900)
        let environment = ProcessInfo.processInfo.environment
        #expect(SimulatorSessionSettings.idleSeconds(environment) == 900)
        #expect(HelperBrokerSettings.idleSeconds(environment) == 900)
        #expect(DeviceSessionServer.idleSeconds(environment) == 900)
        #expect(ChildEnvironment.make(.offsiderBroker, from: environment)[SimulatorSessionSettings.idleVariable] == "900")
        #expect(ChildEnvironment.make(.androidBroker, from: environment)[HelperBrokerSettings.idleVariable] == "900")

        for name in SessionIdleOption.variables { setenv(name, "45", 1) }
        try GlobalOptions.parse([]).apply(choosing: { chosen = $0 })
        #expect(chosen == nil)
        #expect(SimulatorSessionSettings.idleSeconds(ProcessInfo.processInfo.environment) == 45)
    }
}
