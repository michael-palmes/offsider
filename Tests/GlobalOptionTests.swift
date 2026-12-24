import Foundation
import OffsiderCore
import Testing

@Suite("Options every command takes")
struct GlobalOptionTests {
    @Test("global options are lifted out wherever they stand, in order, and the rest is left for the command")
    func split() {
        let line = ["tap", "--id", "go", "--deadline", "75", "--lease", "PR 1", "--timings", "--json"]
        let split = GlobalArguments.split(line)
        #expect(split.global == ["--deadline", "75", "--lease", "PR 1", "--timings"])
        #expect(split.rest == ["tap", "--id", "go", "--json"])
        #expect(GlobalArguments.split(["--deadline=5", "devices", "--lease=x"]).global == ["--deadline=5", "--lease=x"])
        #expect(GlobalArguments.split(["devices", "--deadline=5"]).rest == ["devices"])
    }

    @Test("a word after -- is the command's, even when it looks like a global option")
    func terminator() {
        let split = GlobalArguments.split(["type", "--", "--timings", "--lease", "x"])
        #expect(split.global.isEmpty)
        #expect(split.rest == ["type", "--", "--timings", "--lease", "x"])
    }

    @Test("an app launch --arg or --extra value stays the app's, even when it names a global option")
    func launchValues() {
        let split = GlobalArguments.split(["app", "launch", "--arg", "--timings", "--extra", "--lease", "--timings", "--arg"])
        #expect(split.global == ["--timings"])
        #expect(split.rest == ["app", "launch", "--arg", "--timings", "--extra", "--lease", "--arg"])
    }

    @Test("replacing a global option's value changes that value alone, in either form and wherever it stands", arguments: [
        (["tap", "--session-idle", "900", "--id", "900"], ["tap", "--session-idle", "60", "--id", "900"]),
        (["--session-idle=900", "--lease", "900", "devices"], ["--session-idle=60", "--lease", "900", "devices"]),
        (["app", "launch", "--arg", "--session-idle", "--session-idle", "900"], ["app", "launch", "--arg", "--session-idle", "--session-idle", "60"]),
        (["type", "--", "--session-idle", "900"], ["type", "--", "--session-idle", "900"]),
        (["tap", "--session-idle", "--timings"], ["tap", "--session-idle", "--timings"]),
    ] as [([String], [String])])
    func replacing(line: [String], replaced: [String]) {
        #expect(GlobalArguments.replacing("--session-idle", with: "60", in: line) == replaced)
    }

    @Test("a valued option with no value keeps nothing that is not its own", arguments: [
        (["tap", "--lease"], ["--lease"], ["tap"]),
        (["tap", "--lease", "--deadline", "5"], ["--lease", "--deadline", "5"], ["tap"]),
        (["tap", "--lease", "-x", "10"], ["--lease"], ["tap", "-x", "10"]),
    ] as [([String], [String], [String])])
    func missingValue(line: [String], global: [String], rest: [String]) {
        let split = GlobalArguments.split(line)
        #expect(split.global == global)
        #expect(split.rest == rest)
    }

    @Test("a bad value exits 64 naming the option, before the command runs", arguments: [
        ("guide --deadline 0", "--deadline must be from 1 to 86400 seconds."),
        ("guide --deadline 86401", "--deadline must be from 1 to 86400 seconds."),
        ("guide --deadline soon", "--deadline"),
        ("guide --lease", "Missing value for '--lease"),
        ("guide --lease ''", "--lease"),
        ("guide --session-idle 0", "--session-idle must be a whole number from 1 to 3600 seconds."),
        ("guide --session-idle 3601", "--session-idle must be a whole number from 1 to 3600 seconds."),
        ("guide --session-idle 1.5", "--session-idle must be a whole number from 1 to 3600 seconds."),
        ("guide --session-idle", "Missing value for '--session-idle"),
    ])
    func badValues(command: String, message: String) async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated(command)
        #expect(result.exitCode == 64)
        #expect(result.stderr.contains(message), "\(result.stderr)")
        #expect(result.stdout.isEmpty)
    }

    @Test("a command with global options before or after it reads the same")
    func positionDoesNotMatter() async throws {
        let before = try await TestHelpers.runOffsiderCommandSeparated("--deadline 30 guide errors")
        let after = try await TestHelpers.runOffsiderCommandSeparated("guide errors --deadline 30")
        let plain = try await TestHelpers.runOffsiderCommandSeparated("guide errors")
        #expect(before.exitCode == 0 && after.exitCode == 0)
        #expect(before.stdout == plain.stdout)
        #expect(after.stdout == plain.stdout)
    }

    @Test("offsider --help lists them, so an agent finds them there")
    func listedInHelp() async throws {
        let help = try await TestHelpers.runOffsiderCommandSeparated("--help").stdout
        for option in GlobalArguments.names {
            #expect(help.contains(option), "offsider --help does not list \(option)")
        }
    }

    @Test("the options lifted out of the line are exactly the ones offsider --help declares, valued ones as options")
    func liftedMatchDeclared() async throws {
        let dump = try await TestHelpers.runOffsiderCommandSeparated("--experimental-dump-help").stdout
        let tool = try #require(try JSONSerialization.jsonObject(with: Data(dump.utf8)) as? [String: Any])
        let command = try #require(tool["command"] as? [String: Any])
        let arguments = try #require(command["arguments"] as? [[String: Any]])
        var valued: Set<String> = [], flags: Set<String> = []
        for argument in arguments {
            let longs = ((argument["names"] as? [[String: Any]]) ?? []).filter { $0["kind"] as? String == "long" }.compactMap { $0["name"] as? String }.map { "--" + $0 }
            let declared = Set(longs).subtracting(["--help", "--version"])
            if argument["kind"] as? String == "option" { valued.formUnion(declared) } else { flags.formUnion(declared) }
        }
        #expect(valued == GlobalArguments.valued)
        #expect(flags == GlobalArguments.flags)
    }

    @Test("--timings prints the same phase lines as OFFSIDER_TIMINGS=1")
    func timingsMatchTheVariable() async throws {
        func phases(_ stderr: String) -> [String] {
            stderr.components(separatedBy: "\n").filter { $0.hasPrefix(PhaseTimings.linePrefix) }.map { $0.components(separatedBy: " ").dropLast(2).joined(separator: " ") }
        }
        let flag = try await TestHelpers.runOffsiderCommandSeparated("guide --timings", unsetting: [PhaseTimings.environmentKey])
        let variable = try await TestHelpers.runOffsiderCommandSeparated("guide", environment: [PhaseTimings.environmentKey: "1"])
        let neither = try await TestHelpers.runOffsiderCommandSeparated("guide", unsetting: [PhaseTimings.environmentKey])
        #expect(!phases(flag.stderr).isEmpty)
        #expect(phases(flag.stderr) == phases(variable.stderr))
        #expect(phases(neither.stderr).isEmpty)
        #expect(flag.stdout == neither.stdout)
    }

    @Test("--lease counts a label as this session's exactly as OFFSIDER_LEASE does, and beats it")
    func leaseMatchesTheVariable() async throws {
        let device = UUID().uuidString
        let label = "plain call \(UUID().uuidString.prefix(8))"
        let set = try await TestHelpers.runOffsiderCommandSeparated("lease set --device \(device) --lease '\(label)' --ttl 5 --json", unsetting: [DeviceLeaseRules.sessionVariable])
        #expect(set.exitCode == 0, "\(set.stderr)")
        #expect(set.stdout.contains("\"label\":\"\(label)\""), "lease set takes --lease as its label: \(set.stdout)")

        func check(_ flag: String?, variable: String?) async throws -> Int32 {
            let option = flag.map { " --lease '\($0)'" } ?? ""
            return try await TestHelpers.runOffsiderCommandSeparated(
                "lease check --device \(device)\(option)",
                environment: variable.map { [DeviceLeaseRules.sessionVariable: $0] },
                unsetting: variable == nil ? [DeviceLeaseRules.sessionVariable] : []
            ).exitCode
        }
        #expect(try await check(label, variable: nil) == 0)
        #expect(try await check(nil, variable: label) == 0)
        #expect(try await check("someone else", variable: nil) == 8)
        #expect(try await check(nil, variable: "someone else") == 8)
        #expect(try await check(label, variable: "someone else") == 0)
        #expect(try await check("someone else", variable: label) == 8)

        let released = try await TestHelpers.runOffsiderCommandSeparated("lease release --device \(device)")
        #expect(released.exitCode == 0)
    }

    @Test("blank --lease and OFFSIDER_LEASE count as unset, and the option wins over the variable")
    func sessionLabel() {
        #expect(DeviceLeaseRules.sessionLabel(option: "mine", environment: [DeviceLeaseRules.sessionVariable: "theirs"]) == "mine")
        #expect(DeviceLeaseRules.sessionLabel(option: nil, environment: [DeviceLeaseRules.sessionVariable: "theirs"]) == "theirs")
        #expect(DeviceLeaseRules.sessionLabel(option: "  ", environment: [DeviceLeaseRules.sessionVariable: " theirs "]) == "theirs")
        #expect(DeviceLeaseRules.sessionLabel(option: nil, environment: [:]) == nil)
    }
}
