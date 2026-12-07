import Foundation
@testable import OffsiderCore
import Testing

@Suite("One JSON envelope: ok on every object")
struct JSONEnvelopeTests {
    static func object(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("a success object without ok gains ok true and keeps every other member in place")
    func successGainsOk() throws {
        let stamped = JSONEnvelope.stamp(#"{"version":1,"device":"A"}"# + "\n").text
        #expect(stamped == #"{"ok":true,"version":1,"device":"A"}"# + "\n")
    }

    @Test("failures read ok false: an error, a non-zero exit code, met or verified false, or a failed status")
    func failuresGainOkFalse() throws {
        for line in [
            #"{"error":{"reason":"timed_out"}}"#, #"{"exitCode":5}"#, #"{"met":false,"reason":"timed out"}"#,
            #"{"verified":false}"#, #"{"status":"fail","checks":[]}"#,
        ] {
            #expect(try Self.object(JSONEnvelope.stamp(line).text)["ok"] as? Bool == false, "\(line)")
        }
        for line in [#"{"error":null,"exitCode":0,"met":true}"#, #"{"status":"warn"}"#] {
            #expect(try Self.object(JSONEnvelope.stamp(line).text)["ok"] as? Bool == true, "\(line)")
        }
    }

    @Test("an object that already says ok is left byte for byte")
    func existingOkUntouched() {
        let line = #"{"version":1,"ok":false,"error":{"reason":"usage"}}"#
        #expect(JSONEnvelope.stamp(line).text == line)
    }

    @Test("pretty JSON stays valid and indented; an empty object gains ok alone")
    func prettyAndEmpty() throws {
        let pretty = "{\n  \"version\" : 1\n}\n"
        let stamped = JSONEnvelope.stamp(pretty).text
        #expect(stamped == "{\n  \"ok\" : true,\n  \"version\" : 1\n}\n")
        #expect(JSONEnvelope.stamp("{}").text == #"{"ok":true}"#)
        #expect(JSONEnvelope.stamp("{\n}").text == "{\n  \"ok\": true\n}")
    }

    @Test("one object per line: each gains ok, and the once-only members go to the first alone")
    func ndjson() throws {
        let extras = [("physicalDevice", #"{"id":"<serial>"}"#)]
        let (text, used) = JSONEnvelope.stamp("{\"a\":1}\n{\"b\":2}\n", extras: extras)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(used)
        #expect(lines.count == 2)
        #expect(try Self.object(lines[0])["physicalDevice"] != nil)
        #expect(try Self.object(lines[1])["physicalDevice"] == nil)
        #expect(try lines.allSatisfy { try Self.object($0)["ok"] as? Bool == true })
    }

    @Test("a stream (logs --follow --json, ndjson trees) puts ok on its first line only, so each entry costs no extra bytes")
    func streamFirstLineOnly() throws {
        let envelope = JSONEnvelope()
        envelope.configure(json: true)
        envelope.stream()
        let chunk = envelope.stamp("{\"screen\":1}\n{\"node\":2}\n{\"node\":3}\n")
        let lines = chunk.split(separator: "\n").map(String.init)
        #expect(try Self.object(lines[0])["ok"] as? Bool == true)
        #expect(lines[1] == "{\"node\":2}" && lines[2] == "{\"node\":3}")
        #expect(envelope.stamp("{\"entry\":4}\n") == "{\"entry\":4}\n")
    }

    @Test("a report that writes ok first passes unread once; any other write is still read, and a later object without ok still gains it")
    func leadingOKPassesOnce() throws {
        let envelope = JSONEnvelope()
        #expect(envelope.leadingOK("{\"a\":1}") == "{\"a\":1}")
        envelope.configure(json: true)
        let pretty = envelope.leadingOK("{\n  \"roots\" : []\n}\n")
        #expect(pretty == "{\n  \"ok\" : true,\n  \"roots\" : []\n}\n")
        #expect(envelope.stamp(pretty) == pretty)
        let lines = envelope.stamp("{\"ok\":true,\"a\":1}\n{\"b\":2}").split(separator: "\n").map(String.init)
        #expect(try Self.object(lines[1])["ok"] as? Bool == true)
    }

    @Test("stamping a describe-ui JSON tree of a few hundred KB stays cheap", arguments: [250, 2000, 5000])
    func stampCost(nodes: Int) throws {
        let tree = DescribeUIRedactionTests.syntheticTree(nodes: nodes)
        let text = String(decoding: UITreeRenderer.render(tree, UITreeRenderOptions()), as: UTF8.self)
        let envelope = JSONEnvelope()
        envelope.configure(json: true)
        var stamped = ""
        var leading = ""
        let general = DescribeUIRedactionTests.medianMilliseconds { stamped = JSONEnvelope.stamp(text).text }
        let describeUI = DescribeUIRedactionTests.medianMilliseconds { leading = envelope.stamp(envelope.leadingOK(text)) }
        let format = { (ms: Double) in String(format: "%.3f", ms) }
        print("offsider bench: stamp \(nodes) nodes \(text.utf8.count / 1024) KB: any object \(format(general)) ms, describe-ui with ok first \(format(describeUI)) ms")
        for output in [stamped, leading] {
            #expect(try Self.object(output)["ok"] as? Bool == true)
            #expect(output.utf8.count - text.utf8.count < 20)
            #expect(output.components(separatedBy: "\"ok\"").count == 2)
        }
        let scale = DescribeUIRedactionTests.sanitized ? 50.0 : 10.0
        #expect(general < Double(nodes) / 1000 * scale)
        #expect(describeUI < Double(nodes) / 4000 * scale)
    }

    @Test("text, arrays and broken JSON pass through untouched")
    func nonObjectsUntouched() {
        for text in ["Tapped id=save\n", "[1,2]", "{not json", "", "  plain {"] {
            #expect(JSONEnvelope.stamp(text).text == text)
        }
    }

    @Test("an inactive envelope stamps nothing; an active one adds a pending member once")
    func sharedLifecycle() throws {
        let envelope = JSONEnvelope()
        #expect(envelope.stamp("{}") == "{}")
        envelope.configure(json: true)
        envelope.attachOnce("physicalDevice", json: #""x""#)
        #expect(try Self.object(envelope.stamp("{}"))["physicalDevice"] as? String == "x")
        #expect(try Self.object(envelope.stamp("{}"))["physicalDevice"] == nil)
    }

    @Test("a warning an agent read on stderr rides in the next object's notes, once, so 2>/dev/null loses nothing")
    func notesRide() throws {
        let envelope = JSONEnvelope()
        envelope.note("Warning: ignored before JSON mode")
        envelope.configure(json: true)
        envelope.note("Warning: \"Pay\" is covered by \"Banner\"\n")
        envelope.note("Warning: \"Pay\" is covered by \"Banner\"")
        #expect(try Self.object(envelope.stamp("{}"))["notes"] as? [String] == [#"Warning: "Pay" is covered by "Banner""#])
        #expect(try Self.object(envelope.stamp("{}"))["notes"] == nil)
    }

    @Test("every JSON object a command prints as a binary carries ok, matching its exit code", arguments: [
        "lease status --json", "run status --json", "guide --json", "describe-ui --find --id x --json --device not-a-device",
        "tap --id x --verify --json --device not-a-device", "assert --id x --json --device not-a-device",
    ])
    func binaryObjectsHaveOk(command: String) async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated(command)
        let lines = result.stdout.split(separator: "\n").map(String.init).filter { $0.hasPrefix("{") }
        #expect(!lines.isEmpty, "\(command) printed no JSON object")
        for line in lines {
            #expect(try Self.object(line)["ok"] as? Bool == (result.exitCode == 0), "\(command): \(line)")
        }
    }

    @Test("describe-ui --find --json as a binary reaches the device lookup, never a usage refusal")
    func binaryFindTakesJSON() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("describe-ui --find --id x --json --device not-a-device")
        let object = try Self.object(try #require(result.stdout.split(separator: "\n").first.map(String.init)))
        let error = try #require(object["error"] as? [String: Any])
        #expect(result.exitCode != 64)
        #expect(error["reason"] as? String != "usage")
    }

    @Test("a --json usage failure still prints the error envelope with ok false, reason and hint")
    func binaryFailureHasOk() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("wait --json --device not-a-device --id x --timeout 1")
        let object = try Self.object(try #require(result.stdout.split(separator: "\n").first.map(String.init)))
        #expect(object["ok"] as? Bool == false)
        let error = try #require(object["error"] as? [String: Any])
        #expect(error["reason"] is String)
    }
}
