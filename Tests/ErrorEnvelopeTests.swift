import Foundation
import OffsiderCore
import Testing

@Suite("Error envelope")
struct ErrorEnvelopeTests {
    private static func envelope(_ stdout: String) throws -> [String: Any] {
        let lines = stdout.split(separator: "\n")
        try #require(lines.count == 1, "expected one JSON line, got: \(stdout)")
        return try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
    }

    @Test("screenshot --json on an unknown device prints one envelope on stdout and exits 7")
    func unknownDeviceEnvelope() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("screenshot --json --device \(UUID().uuidString)")

        #expect(result.exitCode == 7)
        let json = try Self.envelope(result.stdout)
        #expect(json["ok"] as? Bool == false && json["command"] as? String == "screenshot" && json["exitCode"] as? Int == 7)
        let error = try #require(json["error"] as? [String: Any])
        #expect(error["reason"] as? String == "device_not_found")
        #expect(error["hint"] as? String == "offsider devices")
        #expect(error["dispatched"] is NSNull)
        #expect(result.stderr.hasPrefix("Error: "))
    }

    @Test("a coordinate tap on an unknown device exits 7 and prints no JSON without --json")
    func unknownDeviceTapExits7() async throws {
        let udid = TestDevices.simulatorUDID()
        defer { TestDevices.removePrivateFiles(platform: .ios, id: udid) }
        let result = try await TestHelpers.runOffsiderCommandSeparated("tap -x 1 -y 1 --device \(udid)")
        #expect(result.exitCode == 7)
        #expect(result.stdout.isEmpty)
        #expect(result.stderr.contains("No device with ID \(udid) was found."))
    }

    @Test("OFFSIDER_DEVICE alone names the device, and an unknown one exits 7 naming it")
    func environmentDeviceIsUsed() async throws {
        let udid = TestDevices.simulatorUDID()
        defer { TestDevices.removePrivateFiles(platform: .ios, id: udid) }
        let result = try await TestHelpers.runOffsiderCommandSeparated("tap -x 1 -y 1", environment: ["OFFSIDER_DEVICE": udid])
        #expect(result.exitCode == 7)
        #expect(result.stderr.contains("No device with ID \(udid) was found."))
    }

    @Test("without --device or OFFSIDER_DEVICE a device command exits 64 naming both")
    func missingDeviceIsUsage() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("screenshot --json", environment: ["OFFSIDER_DEVICE": " "])
        #expect(result.exitCode == 64)
        let error = try #require(try Self.envelope(result.stdout)["error"] as? [String: Any])
        #expect(error["reason"] as? String == "usage")
        #expect(result.stderr.contains("Missing --device <id>. Pass --device, or set OFFSIDER_DEVICE; run offsider devices to see IDs."))
    }

    @Test("a usage error under --json still prints an envelope and exits 64")
    func usageEnvelope() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("screenshot --json --scale bogus --device \(UUID().uuidString)")

        #expect(result.exitCode == 64)
        let error = try #require(try Self.envelope(result.stdout)["error"] as? [String: Any])
        #expect(error["reason"] as? String == "usage")
        #expect(result.stderr.contains("Usage: offsider screenshot"))
    }

    @Test("every usage error under --json prints its envelope as well as the stderr line, even one that names --json", arguments: [
        ("tap --id a --json --jsonn --device 00000000-0000-0000-0000-000000000001", "Unknown option '--jsonn'. Did you mean '--json'?", "Usage: offsider tap"),
        ("tap --id --json --device 00000000-0000-0000-0000-000000000001", "Missing value for '--id <id>'", "Usage: offsider tap"),
        ("tap --json --retries 2 --device 00000000-0000-0000-0000-000000000001", "--verify-timeout and --retries require --verify.", "Usage: offsider tap"),
        ("tap --x 100 --y 200 --json --device 00000000-0000-0000-0000-000000000001", "Use -x and -y, not --x and --y.", "Error: Use -x and -y, not --x and --y."),
        ("wait --id a --json --verify-timeout 5 --device 00000000-0000-0000-0000-000000000001", "wait takes --timeout <seconds>, not --verify-timeout.", "Error: wait takes --timeout"),
        ("guide --json", "Unknown option '--json'", "Usage: offsider guide"),
    ])
    func usageEnvelopeNamesTheCause(command: String, message: String, stderr: String) async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated(command)

        #expect(result.exitCode == 64)
        let json = try Self.envelope(result.stdout)
        #expect(json["ok"] as? Bool == false && json["exitCode"] as? Int == 64)
        let error = try #require(json["error"] as? [String: Any])
        #expect(error["reason"] as? String == "usage")
        #expect(error["message"] as? String == message)
        #expect(result.stderr.contains(stderr))
    }

    @Test("--json after -- is text, so a usage error prints no envelope")
    func jsonAsTextPrintsNoEnvelope() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("tap --id --device 00000000-0000-0000-0000-000000000001 -- --json")
        #expect(result.exitCode == 64)
        #expect(result.stdout.isEmpty)
    }

    @Test("a malformed device ID exits 64")
    func malformedDeviceID() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("describe-ui --device a/b")
        #expect(result.exitCode == 64)
        let error = try #require(try Self.envelope(result.stdout)["error"] as? [String: Any])
        #expect(error["reason"] as? String == "invalid_device_id")
    }

    @Test("help and version output are unchanged")
    func helpUnchanged() async throws {
        let help = try await TestHelpers.runOffsiderCommandSeparated("tap --help")
        #expect(help.exitCode == 0)
        #expect(help.stdout.hasPrefix("OVERVIEW:"))
        #expect(!help.stdout.contains("\"error\""))

        let version = try await TestHelpers.runOffsiderCommandSeparated("--version")
        #expect(version.exitCode == 0)
        #expect(!version.stdout.contains("{"))
    }

    @Test("users appear only when present, at most 20, and survive a hint rewrite with coveredBy")
    func usersInEnvelope() {
        #expect(!ErrorEnvelope(command: "login", error: ErrorPayload(reason: .userNotFound, message: "m")).jsonLine().contains("users"))
        let user = FailureUser(name: "qa-admin", tags: ["role=admin"], about: "Admin on staging")
        let cover = CoverReport(role: "button", id: "close", label: nil, frame: nil, screen: nil, evidence: .hitTest)
        let payload = ErrorPayload(reason: .userAmbiguous, message: "m", hint: "offsider login --device <DEVICE_ID>", coveredBy: cover, users: Array(repeating: user, count: 25))
        #expect(payload.users.count == 20)
        let rewritten = payload.replacingHint("offsider login --device emulator-5554")
        #expect(rewritten.hint == "offsider login --device emulator-5554")
        #expect(rewritten.users == payload.users)
        #expect(rewritten.coveredBy == cover)
        let line = ErrorEnvelope(command: "login", error: ErrorPayload(reason: .userAmbiguous, message: "m", users: [user])).jsonLine()
        #expect(line.hasSuffix(#""candidates":[],"users":[{"name":"qa-admin","tags":["role=admin"],"about":"Admin on staging"}]}}"#))
        #expect(line.contains(#""exitCode":6"#))
    }
}

@Suite("Secret echo")
struct SecretEchoTests {
    static let sentinel = "S3NT1NEL"

    @Test("no failure ever echoes typed text", arguments: [
        "type '\(sentinel)'",
        "type '\(sentinel)£'",
        "type '\(sentinel)' --verify --json",
        "type '\(sentinel)' --json",
        "batch --json --step 'type \(sentinel)'",
    ])
    func noEcho(command: String) async throws {
        let udid = TestDevices.simulatorUDID()
        defer { TestDevices.removePrivateFiles(platform: .ios, id: udid) }
        let result = try await TestHelpers.runOffsiderCommandSeparated("\(command) --device \(udid)")
        #expect(result.exitCode != 0)
        #expect(!result.stdout.contains(Self.sentinel))
        #expect(!result.stderr.contains(Self.sentinel))
    }
}
