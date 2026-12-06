import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// `app launch --wait-for` and `app open --wait-for`: what they accept, the wait they run and what they report.
@Suite("Launch ready")
struct LaunchReadyTests {
    static let device = DeviceID(rawValue: "emulator-5554", platform: .android)

    @Test("--wait-for runs a selector wait for that id on the launched app, held still, within --timeout or 10 s")
    func buildsTheWait() throws {
        let option = try LaunchReadyOption.parse(["--wait-for", "home", "--timeout", "3"])
        let wait = try #require(try option.wait(device: Self.device, app: "com.example.app"))
        guard case .element(_, let gone, _, _, let holdsStill) = wait.condition else {
            Issue.record("not an element wait")
            return
        }
        #expect(!gone && holdsStill)
        #expect(wait.timeout == 3)

        let defaulted = try #require(try LaunchReadyOption.parse(["--wait-for", "home"]).wait(device: Self.device, app: "com.example.app"))
        #expect(defaulted.timeout == 10)
        #expect(try LaunchReadyOption.parse([]).wait(device: Self.device, app: "com.example.app") == nil)
    }

    @Test("a blank id, --timeout alone and a timeout out of range are refused before anything starts")
    func refusesBadInput() {
        #expect(throws: (any Error).self) { try LaunchReadyOption.parse(["--wait-for", " "]) }
        #expect(throws: (any Error).self) { try LaunchReadyOption.parse(["--timeout", "5"]) }
        #expect(throws: (any Error).self) { try LaunchReadyOption.parse(["--wait-for", "home", "--timeout", "901"]) }
        #expect(throws: (any Error).self) { try AppLaunchCommand.parse(["--app", "com.example.app", "--timeout", "5", "--device", "emulator-5554"]) }
    }

    @Test("--json carries ready with the id, whether it showed and how long it took, and leaves it out without --wait-for")
    func reportsReady() throws {
        let launch = AppLaunch(app: "com.example.app", start: .warm, restarted: false)
        let ready = AppReport.launch(launch, action: "launch", ready: .init(id: "home", met: true, milliseconds: 1200), on: Self.device)
        #expect(ready.contains(#""ready":{"id":"home","met":true,"milliseconds":1200}"#), "\(ready)")
        #expect(!AppReport.launch(launch, action: "launch", on: Self.device).contains(#""ready""#))
    }
}
