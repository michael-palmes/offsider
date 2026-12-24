import Foundation
import Testing
@testable import OffsiderAndroid

/// The end script runs for real under `/bin/sh` against a made-up `/proc`, with `id` and `kill` stood in for, so a test fails when it would signal a pid that is not Offsider's helper.
@Suite("Ending a helper by pid")
struct HelperProcessTests {
    static let pid: Int32 = 4321
    static let shellUser = "2000"
    static let niceName = "offsider-helper\0\0\0\0"
    static let fullCommand = "app_process\0/data/local/tmp\0--nice-name=offsider-helper\0com.mpalmes.offsider.helper.OffsiderHelper\0serve\0--idle-timeout-ms\010000\0"

    struct Run {
        let outcome: HelperProcess.End
        /// The arguments of each `kill` the script ran.
        let kills: [String]
    }

    /// `commandLine` nil leaves the pid with no process; `dies` false keeps the process after the kill; `becomes` replaces its command line on the kill, as a reused pid would read.
    static func run(commandLine: String?, owner: String = shellUser, dies: Bool = true, becomes: String? = nil) throws -> Run {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hp-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let proc = root.appendingPathComponent("proc")
        let entry = proc.appendingPathComponent(String(pid))
        try FileManager.default.createDirectory(at: proc, withIntermediateDirectories: true)
        if let commandLine {
            try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
            try Data(commandLine.utf8).write(to: entry.appendingPathComponent("cmdline"))
            let status = "Name:\toffsider-helper\nUmask:\t0022\nState:\tT (stopped)\nTgid:\t\(pid)\nUid:\t\(owner)\t\(owner)\t\(owner)\t\(owner)\nGid:\t\(owner)\t\(owner)\t\(owner)\t\(owner)\n"
            try Data(status.utf8).write(to: entry.appendingPathComponent("status"))
        }
        let log = root.appendingPathComponent("kills").path
        let after: String
        if let becomes {
            try Data(becomes.utf8).write(to: root.appendingPathComponent("next"))
            after = "cp '\(root.path)/next' \"$d/cmdline\""
        } else {
            after = dies ? "rm -rf \"$d\"" : "true"
        }
        let stands = "id() { echo \(shellUser); }; kill() { echo \"$*\" >> '\(log)'; \(after); }; "
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", stands + HelperProcess.endScript(pid: pid, proc: proc.path)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let kills = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        return Run(outcome: HelperProcess.parse(String(decoding: data, as: UTF8.self)), kills: kills)
    }

    @Test("a pid that runs Offsider's helper as the shell user is killed once and reads as ended", arguments: [niceName, fullCommand])
    func endsTheHelper(commandLine: String) throws {
        let run = try Self.run(commandLine: commandLine)
        #expect(run.outcome == .ended)
        #expect(run.kills == ["-9 \(Self.pid)"])
    }

    @Test("a pid that runs anything else is never signalled", arguments: [
        "com.example.app\0",
        "offsider-helper-two\0",
        "sh\0-c\0echo offsider-helper\0",
        "sh\0-c\0f=x; exec app_process /data/local/tmp --nice-name=offsider-helper com.mpalmes.offsider.helper.OffsiderHelper serve --idle-timeout-ms 10000\0",
        "app_process\0/system/bin\0com.example.Other\0serve\0",
        "",
    ])
    func leavesOtherProcesses(commandLine: String) throws {
        let run = try Self.run(commandLine: commandLine)
        #expect(run.outcome == .foreign)
        #expect(run.kills.isEmpty)
    }

    @Test("a helper that belongs to another user is never signalled")
    func leavesOtherUsers() throws {
        let run = try Self.run(commandLine: Self.niceName, owner: "10123")
        #expect(run.outcome == .foreign)
        #expect(run.kills.isEmpty)
    }

    @Test("a pid with no process is gone, and nothing is signalled")
    func goneAlready() throws {
        let run = try Self.run(commandLine: nil)
        #expect(run.outcome == .gone)
        #expect(run.kills.isEmpty)
    }

    @Test("a helper still there a second after the kill reads as alive, and was signalled once")
    func survivor() throws {
        let run = try Self.run(commandLine: Self.niceName, dies: false)
        #expect(run.outcome == .alive)
        #expect(run.kills == ["-9 \(Self.pid)"])
    }

    @Test("a pid another program takes right after the kill reads as ended, and that program is never signalled")
    func reusedAfterTheKill() throws {
        let run = try Self.run(commandLine: Self.niceName, becomes: "com.example.app\0")
        #expect(run.outcome == .ended)
        #expect(run.kills == ["-9 \(Self.pid)"])
    }

    @Test("the device's word is read from its marker line, and anything else is unknown", arguments: [
        ("offsider-helper-end=ended\n", HelperProcess.End.ended),
        ("warning: linker\n  offsider-helper-end=foreign \n", .foreign),
        ("offsider-helper-end=gone", .gone),
        ("offsider-helper-end=alive\n", .alive),
        ("offsider-helper-end=perhaps\n", .unknown),
        ("", .unknown),
    ])
    func parses(output: String, expected: HelperProcess.End) {
        #expect(HelperProcess.parse(output) == expected)
    }
}
