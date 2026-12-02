import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

@Suite("Android app process and front state")
@MainActor
struct AndroidAppProcessTests {
    static let package = AndroidAppLifecycleTests.package
    static let device = AndroidAppLifecycleTests.device
    static let ours = "topResumedActivity=ActivityRecord{1f2e3d u0 com.mpalmes.offsider.playground.rn/.MainActivity t31}"

    static func reply(_ tail: String) -> String {
        AndroidAppLifecycleTests.infoReply(AndroidAppLifecycleTests.android16Dump, zone: "Etc/UTC", sdk: 36) + tail
    }

    static func info(_ tail: String) throws -> AppInfo {
        try #require(AndroidAppPackage.info(reply(tail), package: package))
    }

    @Test("one process with the app's resumed activity on top is running, in front, and names that activity")
    func runningInFront() throws {
        let info = try Self.info("offsider: processes 0 4242\noffsider: top \(Self.ours)\n")
        #expect(info.running == true && info.pid == 4242)
        #expect(info.front == true)
        #expect(info.activity == "com.mpalmes.offsider.playground.rn.MainActivity")
        #expect(info.version == "1.0.0 (beta)")
    }

    @Test("another app on top is front false, and its activity is never named")
    func anotherAppInFront() throws {
        let info = try Self.info("offsider: processes 0 4242\noffsider: top topResumedActivity=ActivityRecord{9a u0 com.example.launcher/.Home t2}\n")
        #expect(info.running == true && info.pid == 4242)
        #expect(info.front == false)
        #expect(info.activity == nil)
    }

    @Test("several processes with the app's name are running with no one pid")
    func severalProcesses() throws {
        let info = try Self.info("offsider: processes 0 4242 4250\noffsider: top \(Self.ours)\n")
        #expect(info.running == true)
        #expect(info.pid == nil)
        #expect(info.front == true)
    }

    @Test("a pidof that failed, or is missing, leaves running null rather than reading as not running", arguments: ["127 ", "2 "])
    func failedPidof(_ status: String) throws {
        let info = try Self.info("offsider: processes \(status)\n")
        #expect(info.running == nil && info.front == nil)
    }

    @Test("a pidof reply over adb counts by its exit status, so a failed one is unknown, not gone")
    func pidofStatus() {
        #expect(AndroidAppPackage.processIDs(status: 0, "4242\n") == [4242])
        #expect(AndroidAppPackage.processIDs(status: 1, "") == [])
        #expect(AndroidAppPackage.processIDs(status: 127, "") == nil)
        #expect(AndroidAppPackage.processIDs(status: 0, "") == nil)
    }

    @Test("no process is not running and not in front, with no activity read")
    func notRunning() throws {
        let info = try Self.info("offsider: processes 1 \n")
        #expect(info.running == false && info.pid == nil)
        #expect(info.front == false && info.activity == nil)
    }

    @Test("no resumed activity at all, as under the lock screen, is front false")
    func nothingResumed() throws {
        let info = try Self.info("offsider: processes 0 4242\noffsider: top \n")
        #expect(info.running == true && info.front == false)
    }

    @Test("an unreadable process list or top line leaves the fields null rather than guessed", arguments: [
        ("offsider: processes 0 42x\noffsider: top \(ours)\n", nil as Bool?, nil as Bool?),
        ("offsider: processes 0 4242\noffsider: top mResumedActivity: something odd\n", true, nil),
        ("", nil, nil),
    ])
    func malformed(tail: String, running: Bool?, front: Bool?) throws {
        let info = try Self.info(tail)
        #expect(info.running == running)
        #expect(info.front == front)
        #expect(info.pid == nil || running == true)
        #expect(info.activity == nil)
    }

    @Test("marker lines inside the package dump never stand in for the script's own last lines")
    func injectedMarkersIgnored() throws {
        let dump = AndroidAppLifecycleTests.android16Dump.replacingOccurrences(
            of: "versionName=1.0.0 (beta)",
            with: "versionName=1.0.0\noffsider: processes 0 999\noffsider: top \(Self.ours)"
        )
        let output = AndroidAppLifecycleTests.infoReply(dump, zone: "Etc/UTC", sdk: 36) + "offsider: processes 1 \n"
        let info = try #require(AndroidAppPackage.info(output, package: Self.package))
        #expect(info.running == false && info.pid == nil && info.front == false)
    }

    @Test("the process reads are in the script only when asked, and the activity read only while a process runs")
    func scriptShape() {
        let quick = AndroidAppPackage.infoScript(package: Self.package, process: false)
        #expect(!quick.contains("pidof") && !quick.contains("dumpsys activity"))
        let full = AndroidAppPackage.infoScript(package: Self.package, process: true)
        #expect(full.contains("o=$(pidof '\(Self.package)' 2>/dev/null)"))
        #expect(full.contains(#"if [ -n "$o" ]; then echo "offsider: top $(dumpsys activity activities"#))
        #expect(full.hasPrefix(quick))
    }

    @Test("app info reads the process and front state in the same round trip as the package")
    func infoOneRoundTrip() async throws {
        let output = Self.reply("offsider: processes 0 4242\noffsider: top \(Self.ours)\n")
        let (backend, server) = try AndroidAppLifecycleTests.setUp { _ in FakeAdbServer.shell(stdout: output) }
        let info = try await backend.appInfo(Self.package, process: true, on: Self.device)
        #expect(info.running == true && info.front == true && info.pid == 4242)
        #expect(AndroidAppLifecycleTests.shellCommands(server).count == 1)
    }

    @Test("stop reads what is left in its own round trip, so a stop that ended the process needs no second read")
    func stopConfirmedInOneTrip() async throws {
        let (backend, server) = try AndroidAppLifecycleTests.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\noffsider: after 1 \n") }
        #expect(try await backend.terminateApp(Self.package, on: Self.device) == AppStop(app: Self.package, wasRunning: true, stopped: true))
        let scripts = AndroidAppLifecycleTests.shellCommands(server)
        #expect(scripts.count == 1)
        let stop = try #require(scripts.first?.range(of: "am force-stop \"$p\""))
        let after = try #require(scripts.first?.range(of: "o=$(pidof \"$p\" 2>/dev/null); echo \"offsider: after $? $o\""))
        #expect(stop.lowerBound < after.lowerBound)
    }

    @Test("a process still there right after the stop is read again until it goes")
    func stopWaitsForProcess() async throws {
        let (backend, server) = try AndroidAppLifecycleTests.setUp { command in
            command.hasPrefix("pidof ") ? FakeAdbServer.shell(status: 1) : FakeAdbServer.shell(stdout: "offsider: running\noffsider: after 0 4242\n")
        }
        #expect(try await backend.terminateApp(Self.package, on: Self.device).stopped == true)
        #expect(AndroidAppLifecycleTests.shellCommands(server).last == "pidof '\(Self.package)'")
    }

    @Test("a read after the stop that fails, or a pidof that failed, reports the stop with stopped unknown rather than failing it", arguments: [true, false])
    func stopReadFails(adbRefuses: Bool) async throws {
        let (backend, _) = try AndroidAppLifecycleTests.setUp { command in
            guard command.hasPrefix("pidof ") else { return FakeAdbServer.shell(stdout: "offsider: running\noffsider: after 0 4242\n") }
            return adbRefuses ? FakeAdbServer.fail("device offline") : FakeAdbServer.shell(status: 127)
        }
        #expect(try await backend.terminateApp(Self.package, on: Self.device) == AppStop(app: Self.package, wasRunning: true, stopped: nil))
    }

    @Test("the stop script's after line reads as left running, gone or unknown, and a failed pidof is never gone", arguments: [
        ("offsider: after 0 4242\n", true as Bool?),
        ("offsider: after 1 \n", false),
        ("offsider: after 127 \n", nil),
        ("offsider: after 0 \n", nil),
        ("offsider: after 1 4242\n", nil),
        ("offsider: after 0 oops\n", nil),
        ("offsider: stopped\n", nil),
    ])
    func afterLine(output: String, left: Bool?) {
        #expect(AndroidAppPackage.leftRunning(output) == left)
    }
}
