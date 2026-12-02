import Foundation
import OffsiderCore
import Testing

@Suite("simulator boot fallback")
struct SimulatorBootFallbackTests {
    static let preamble = "An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, code=405):\n"

    @Test("simctl starting the boot, or refusing because it is booting or booted already, means wait for it", arguments: [
        (Int32(0), ""),
        (Int32(0), "objc: Class FakeClass is implemented in both places.\n"),
        (Int32(149), preamble + "Unable to boot device in current state: Booted\n"),
        (Int32(149), preamble + "Unable to boot device in current state: Booting\n"),
    ])
    func simctlBootsOrAlreadyHas(status: Int32, stderr: String) {
        #expect(SimctlBoot.read(status: status, stderr: stderr) == .booting)
    }

    @Test("a simctl failure keeps the line that names the cause, not the preamble, or the exit status when it says nothing", arguments: [
        (Int32(149), "An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, code=403):\nUnable to boot device because we cannot determine the runtime bundle.\nNo such file or directory\n", "Unable to boot device because we cannot determine the runtime bundle."),
        (Int32(148), "Invalid device: 00000000-0000-0000-0000-000000000001\n", "Invalid device: 00000000-0000-0000-0000-000000000001"),
        (Int32(1), "\n  \n", "exit status 1"),
        (Int32(149), preamble + "Unable to boot device in current state: Shutting Down\n", "Unable to boot device in current state: Shutting Down"),
    ])
    func simctlFailureCause(status: Int32, stderr: String, cause: String) {
        #expect(SimctlBoot.read(status: status, stderr: stderr) == .failed(cause))
    }

    @Test("a cause is one escaped line of at most 200 characters, whatever a tool prints")
    func causeIsCappedAndEscaped() throws {
        let long = try #require(SimulatorBootTarget.cause(String(repeating: "a", count: 500) + "\nsecond line"))
        #expect(long.hasPrefix(String(repeating: "a", count: 200) + "…(+300)"))
        #expect(!long.contains("second line"))

        let hostile = try #require(SimulatorBootTarget.cause("Invalid argument \u{1B}]52;c;eA==\u{07}\u{202E}"))
        #expect(!hostile.unicodeScalars.contains { $0 == "\u{1B}" || $0 == "\u{07}" || $0 == "\u{202E}" })
        #expect(hostile.hasPrefix("Invalid argument "))
        #expect(SimulatorBootTarget.cause("") == nil)
    }

    @Test("the fallback's progress line is a person's spinner step and names the simulator")
    func fallbackProgressIsAStep() {
        let line = SimulatorBootTarget.fallbackProgress(name: "Old Phone", udid: "00000000-0000-0000-0000-000000000001")
        #expect(StartPersonView.bootLine(line) == .step("Booting Old Phone (00000000-0000-0000-0000-000000000001) with simctl, as the first try failed"))
        #expect(!line.contains("xcrun"))
    }
}
