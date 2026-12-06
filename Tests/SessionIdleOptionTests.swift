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
        options.apply()
        let environment = ProcessInfo.processInfo.environment
        #expect(SimulatorSessionSettings.idleSeconds(environment) == 900)
        #expect(HelperBrokerSettings.idleSeconds(environment) == 900)
        #expect(DeviceSessionServer.idleSeconds(environment) == 900)
        #expect(ChildEnvironment.make(.offsiderBroker, from: environment)[SimulatorSessionSettings.idleVariable] == "900")
        #expect(ChildEnvironment.make(.androidBroker, from: environment)[HelperBrokerSettings.idleVariable] == "900")

        for name in SessionIdleOption.variables { setenv(name, "45", 1) }
        try GlobalOptions.parse([]).apply()
        #expect(SimulatorSessionSettings.idleSeconds(ProcessInfo.processInfo.environment) == 45)
    }
}
