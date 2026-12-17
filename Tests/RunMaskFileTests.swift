import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("A run's mask file")
@MainActor
struct RunMaskFileTests {
    static func write(_ text: String, named name: String = "run.mask.json", in fixture: RunFixture) throws -> String {
        let folder = fixture.folder("masks")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = (folder as NSString).appendingPathComponent(name)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test("run start records the mask file, and the session's captures find it whatever their working folder")
    func recorded() throws {
        let fixture = try RunFixture()
        let file = try Self.write(#"{"ids": ["balance"], "valuePatterns": ["[0-9]{3}-[0-9]{3}"]}"#, in: fixture)
        let paths = try RunStart.maskFilePaths([file, file])
        #expect(paths == [RunRegistry.absolute(file)])
        let started = try fixture.start(masks: RunMasks(secure: true, files: paths))
        #expect(started.state.masks.fileList == paths)
        #expect(started.state.startJSONLine(dir: started.folder.path, continued: false).contains(#""files":["\#(paths[0])"]"#))
        let ambient = try EvidenceRecorder.ambientMasks(environment: fixture.environment())
        #expect(ambient?.fileList == paths)
        let loaded = try MaskConfigs.combined(found: nil, runFiles: ambient?.fileList ?? [])
        #expect(loaded?.config.ids == ["balance"])
        #expect(loaded?.config.valuePatterns == ["[0-9]{3}-[0-9]{3}"])
    }

    @Test("a mask file found from the working folder still applies, with the run's on top")
    func onTop() throws {
        let fixture = try RunFixture()
        let file = try Self.write(#"{"ids": ["balance"], "emails": true}"#, in: fixture)
        let found = MaskConfigs.Loaded(config: MaskConfig(ids: ["account-number"]), path: "/repo/offsider.mask.json")
        let loaded = try MaskConfigs.combined(found: found, runFiles: [file])
        #expect(loaded?.config.ids == ["account-number", "balance"])
        #expect(loaded?.config.emails == true)
        #expect(loaded?.path == "/repo/offsider.mask.json")
    }

    @Test("run start adds a mask file to the active run and never drops one")
    func added() throws {
        let fixture = try RunFixture()
        let first = try Self.write(#"{"ids": ["balance"]}"#, named: "one.mask.json", in: fixture)
        let second = try Self.write(#"{"ids": ["card"]}"#, named: "two.mask.json", in: fixture)
        _ = try fixture.start(masks: RunMasks(files: [first]))
        let again = try fixture.start(masks: RunMasks(files: [second]))
        #expect(again.unchanged && again.addedMasks)
        #expect(again.state.masks.fileList == [first, second])
        #expect(again.state.masks.summary == "the mask files \(first), \(second)")
    }

    @Test("a mask file is checked as offsider.mask.json is: bad JSON, unknown keys and unbounded patterns are refused", arguments: [
        "{", #"{"ids": ["a"], "colour": "red"}"#, #"{"valuePatterns": [".*"]}"#,
    ])
    func refusedContent(text: String) throws {
        let fixture = try RunFixture()
        let file = try Self.write(text, in: fixture)
        let error = #expect(throws: CLIError.self) { try RunStart.maskFilePaths([file]) }
        #expect(error?.reason == .usage)
    }

    @Test("a missing mask file, or a link out of its folder, is refused before the run starts")
    func refusedPath() throws {
        let fixture = try RunFixture()
        let missing = #expect(throws: CLIError.self) { try RunStart.maskFilePaths([fixture.folder("nowhere.mask.json")]) }
        #expect(missing?.userFacingDescription.contains("does not exist") == true)
        let outside = try Self.write(#"{"ids": ["a"]}"#, named: "outside.json", in: fixture)
        let inner = fixture.folder("inner")
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        let link = (inner as NSString).appendingPathComponent("run.mask.json")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outside)
        let linked = #expect(throws: CLIError.self) { try RunStart.maskFilePaths([link]) }
        #expect(linked?.userFacingDescription.contains("links outside") == true)
    }

    @Test("a run whose mask file has gone refuses the capture instead of dropping its masks")
    func goneFileRefuses() throws {
        let fixture = try RunFixture()
        let file = try Self.write(#"{"ids": ["balance"]}"#, in: fixture)
        try FileManager.default.removeItem(atPath: file)
        let error = #expect(throws: CLIError.self) { try MaskConfigs.combined(found: nil, runFiles: [file]) }
        #expect(error?.reason == .runUnavailable)
        #expect(error?.userFacingDescription.contains("offsider run stop") == true)
    }
}
