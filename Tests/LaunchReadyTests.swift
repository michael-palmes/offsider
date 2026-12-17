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

    @Test("--json reads ok false with a condition_not_met error when the element did not show in time, and ok true with a null error when it did")
    func failedReadyCarriesTheError() throws {
        let launch = AppLaunch(app: "com.example.app", start: .warm, restarted: false)
        let missed = AppReport.Ready(id: "home", met: false, milliseconds: 10_000, failure: "✗ Timed out after 10 s waiting for --id 'home' (last: on screen but still moving).", hint: "--id 'home' at (0, 900)")
        let failed = try Self.stamped(AppReport.launch(launch, action: "open", url: "myapp://home", ready: missed, on: Self.device))
        let error = try #require(failed["error"] as? [String: Any])
        #expect(failed["ok"] as? Bool == false)
        #expect(error["reason"] as? String == "condition_not_met")
        #expect((error["message"] as? String)?.contains("still moving") == true)
        #expect(error["hint"] as? String == "--id 'home' at (0, 900)")
        #expect((failed["untrusted"] as? [String])?.contains("error.message") == true)
        #expect((failed["untrusted"] as? [String])?.contains("error.hint") == true, "the hint names the nearest element on screen")

        let passed = try Self.stamped(AppReport.launch(launch, action: "launch", ready: .init(id: "home", met: true, milliseconds: 1200), on: Self.device))
        #expect(passed["ok"] as? Bool == true)
        #expect(passed["error"] is NSNull)
    }

    static func stamped(_ json: String) throws -> [String: Any] {
        let text = JSONEnvelope.stamp(json).text
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
