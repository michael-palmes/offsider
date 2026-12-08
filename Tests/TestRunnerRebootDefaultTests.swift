import Foundation
import Testing

@Suite("test-runner.sh reboot default")
struct TestRunnerRebootDefaultTests {
    private static let runner = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("test-runner.sh")

    @Test("a simulator is never rebooted on a timer unless OFFSIDER_E2E_REBOOT_MINUTES is set")
    func timedRebootIsOffUnlessSet() throws {
        let source = try String(contentsOf: Self.runner, encoding: .utf8)
        let defaults = source.matches(of: #/E2E_REBOOT_MINUTES="\$\{OFFSIDER_E2E_REBOOT_MINUTES:-([^}]*)\}"/#).map { String($0.1) }
        #expect(defaults.count == 1, "test-runner.sh should read OFFSIDER_E2E_REBOOT_MINUTES once, with a default")
        for value in defaults {
            #expect(value.isEmpty || Int(value) == 0, "the timed reboot must stay off by default; the default is \(value)")
        }
        let assignments = source.matches(of: #/(?m)^\s*(?:(?:export|declare|local|readonly|typeset)(?:\s+-\w+)*\s+)?E2E_REBOOT_MINUTES=(.*)$/#).map { String($0.1) }
        #expect(!assignments.isEmpty, "found no assignment of E2E_REBOOT_MINUTES in test-runner.sh")
        #expect(assignments.allSatisfy { $0.contains("OFFSIDER_E2E_REBOOT_MINUTES") || $0.contains("10#$E2E_REBOOT_MINUTES") }, "only the person's value may set the reboot minutes: \(assignments)")
    }

    @Test("--help-env says the timed reboot is off by default")
    func helpSaysOffByDefault() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.runner.path, "--help-env"]
        process.currentDirectoryURL = Self.runner.deletingLastPathComponent()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let entry = try #require(output.range(of: "OFFSIDER_E2E_REBOOT_MINUTES"), "--help-env lists no OFFSIDER_E2E_REBOOT_MINUTES")
        #expect(output[entry.lowerBound...].prefix(300).contains("default off"))
    }
}
