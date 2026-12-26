import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("An evidence run's files never name the home folder", .personOutput)
@MainActor
struct RunHomeFolderTests {
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)

    /// A home folder inside the fixture with a mask file in its `app` folder.
    static func home(_ fixture: RunFixture, _ name: String = "me", ids: String = "balance") throws -> (folder: HomeFolder, maskFile: String) {
        let path = fixture.folder("Users/\(name)")
        try FileManager.default.createDirectory(atPath: path + "/app", withIntermediateDirectories: true)
        let file = path + "/app/run.mask.json"
        try Data(#"{"ids": ["\#(ids)"]}"#.utf8).write(to: URL(fileURLWithPath: file))
        return (HomeFolder(path: path), file)
    }

    /// Whether `data` holds `path` in any letter case, with JSON's escaped slashes, a URL's encoded ones and doubled ones read as one slash, or with `-` for each.
    static func holds(_ path: String, _ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "%25", with: "%").replacingOccurrences(of: "%2F|u002F", with: "/", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "/+", with: "/", options: .regularExpression).lowercased()
        return [path, agentName(path)].contains { text.contains($0.lowercased()) }
    }

    /// The name an agent gives a folder for `path`: `/Users/me/app` as `-Users-me-app`.
    static func agentName(_ path: String) -> String {
        path.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
    }

    /// A mask file in the folder an agent keeps for a project under `home`, which is not under `home` itself.
    static func agentMaskFile(_ fixture: RunFixture, _ home: HomeFolder) throws -> String {
        let folder = fixture.folder("agent/\(agentName(home.path))-project")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(#"{"ids": ["card"]}"#.utf8).write(to: URL(fileURLWithPath: folder + "/run.mask.json"))
        return folder + "/run.mask.json"
    }

    static func maskFiles(in dir: String) throws -> [String]? {
        let state = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/run.json"))) as? [String: Any]
        return (state?["masks"] as? [String: Any])?["files"] as? [String]
    }

    /// The ids a capture under `OFFSIDER_RUN=<dir>` masks from the run's mask files.
    static func loadedIDs(_ fixture: RunFixture, _ dir: String) throws -> [String]? {
        let masks = try EvidenceRecorder.ambientMasks(environment: fixture.environment(variables: ["OFFSIDER_RUN": dir]))
        return try MaskConfigs.combined(found: nil, runFiles: masks?.fileList ?? [])?.config.ids
    }

    /// A folder whose `run.json` lists `files` as given, `home` the key beside them.
    static func folder(_ fixture: RunFixture, files: [String], home: String? = nil) throws -> String {
        let dir = try RunFolder.prepare(fixture.folder()).folder.path
        let list = files.map { "\"\($0.replacingOccurrences(of: "/", with: #"\/"#))\"" }.joined(separator: ",")
        let json = #"{"masks":{"emails":true,"files":[\#(list)],\#(home.map { #""home":"\#($0)","# } ?? "")"ids":[],"secure":true},"next":3,"startedAt":"2026-12-25T09:00:00.000+09:30","version":1}"#
        try OffsiderPrivateDirectory.writeAtomically(Data(json.utf8), named: "run.json", in: dir)
        return dir
    }

    @Test("no file of a finished run holds the home folder's path, whatever its commands named, while stdout keeps it")
    func finishedRun() async throws {
        let fixture = try RunFixture()
        let (home, maskFile) = try Self.home(fixture)
        let agentMaskFile = try Self.agentMaskFile(fixture, home)
        let dir = home.path + "/runs/evidence"
        let output = home.path + "/app/after.png"
        var stdout: [String] = []
        try await HomeFolder.$current.withValue(home) {
            _ = try fixture.start(dir, label: "app in \(home.path)/app", masks: RunMasks(secure: true, files: try RunStart.maskFilePaths([maskFile, agentMaskFile])))
            let log = FakeLogBackend(entries: [
                LogEntry(message: "opened \(home.path)/app/index.js", raw: "raw \(home.path)"),
                LogEntry(message: #"{"path":"\#(home.path.replacingOccurrences(of: "/", with: #"\/"#))\/app"}"#),
                LogEntry(message: "on disk \(home.path.uppercased())//app and \(home.path.replacingOccurrences(of: "/", with: "//"))"),
                LogEntry(message: "GET /?file=\(home.path.replacingOccurrences(of: "/", with: "%2F"))%2Fapp"),
            ])
            for arguments in [["--json"], [], ["--follow", "--json"]] {
                try await fixture.command(fixture.recorder("logs", arguments: arguments)) {
                    try await Logs.parse(arguments + ["--device", "emulator-5554"])
                        .read(from: DeviceRouter.Route(backend: log, device: Self.emulator), note: { _ in }, write: { stdout.append($0) })
                }
            }
            let compare = ["--output", output, "--compare", try RunTests.differingBaseline()]
            try await fixture.command(fixture.recorder("screenshot", arguments: compare)) { _ = try await RunTests.screenshot(compare, on: try RunTests.screenshotBackend()) }
            let batch = fixture.recorder("batch", arguments: ["--file", home.path + "/app/steps.txt"])
            _ = try batch.begin(device: Self.emulator, kind: "screenshot")
            batch.finishPending(step: 2, line: "screenshot --output \(output)", exit: 1, reason: "command_failed")
            PersonStepQueue(environment: fixture.environment(), command: "app install", arguments: [output])
                .record(ask: "Can you run `offsider app install '\(home.path)/My App/a.apk'` in your own terminal?", exit: 1, reason: "person_required", device: Self.emulator)
            _ = try RunRegistry.stop(in: fixture.environment())
        }

        let names = try FileManager.default.subpathsOfDirectory(atPath: dir)
        #expect(Set(names.map { ($0 as NSString).pathExtension }).isSuperset(of: ["json", "ndjson", "log", "png"]))
        for name in names {
            #expect(!Self.holds(home.path, try Data(contentsOf: URL(fileURLWithPath: dir + "/" + name))), "\(name) holds the home folder's path")
        }
        let lines = fixture.manifest(dir)
        #expect(lines.count == 6)
        #expect(lines.first { $0.command == "screenshot" }?.output == "~/app/after.png")
        #expect(lines.last?.ask == "Can you run `offsider app install ~/'My App/a.apk'` in your own terminal?", "a shell still expands the path")
        let saved = try String(contentsOfFile: dir + "/" + (try #require(lines.first?.file)), encoding: .utf8)
        #expect(saved.contains(#""runFile":"\#(lines.first?.file ?? "")""#))
        #expect(stdout.first?.contains("opened \(home.path)/app/index.js") == true && stdout.first?.contains(#""runFile":"\#(dir)/"#) == true)
    }

    @Test("every text in a manifest line is shortened; a field added to the line needs a path here")
    func everyManifestField() throws {
        let fixture = try RunFixture()
        let home = try Self.home(fixture).folder
        let text = home.path + "/x"
        let line = RunManifestLine(
            n: 1, file: text, command: text, step: 1, line: text, device: text, platform: text, time: fixture.now, ms: 1, exit: 1, reason: text, args: [text], output: text, diff: text,
            masked: 1, skippedBeneath: 1, maskUnproven: text, changed: true, expect: text, entries: 1, redacted: 1, prompt: text, button: text,
            fields: [RunFieldOutcome(field: text, state: text)], ask: text, enrolled: true, event: text, recovered: text
        )
        for field in Mirror(reflecting: line).children {
            let value = Mirror(reflecting: field.value)
            #expect(value.displayStyle != .optional || !value.children.isEmpty, "\(field.label ?? "a field") is not covered")
        }
        let folder = try RunFolder.prepare(fixture.folder()).folder
        try HomeFolder.$current.withValue(home) { try folder.append(line) }
        #expect(!Self.holds(home.path, try Data(contentsOf: URL(fileURLWithPath: folder.file(RunFolder.manifestName)))))
        #expect(folder.manifest().first?.fields?.first?.field == "~/x")
    }

    @Test("run.json holds a mask file under the home folder as ~/, and OFFSIDER_RUN captures load it before and after a capture writes run.json again")
    func maskFileIsShort() throws {
        let fixture = try RunFixture()
        let (home, maskFile) = try Self.home(fixture)
        let outside = try RunMaskFileTests.write(#"{"ids": ["card"]}"#, in: fixture)
        let dir = fixture.folder()
        try HomeFolder.$current.withValue(home) {
            let started = try fixture.start(dir, masks: RunMasks(files: try RunStart.maskFilePaths([maskFile, outside])), variables: ["OFFSIDER_RUN": dir])
            #expect(started.state.masks.fileList == [maskFile, outside])
            for _ in 0..<2 {
                #expect(try Self.maskFiles(in: dir) == ["~/app/run.mask.json", outside])
                #expect(try Self.loadedIDs(fixture, dir) == ["balance", "card"])
                _ = try RunFolder(path: dir).reserveNumber(now: fixture.now)
            }
        }
    }

    @Test("a mask file in an agent's folder is kept without the home folder's name and still loads, in memory whole and again after each capture")
    func agentFolderMaskFile() throws {
        let fixture = try RunFixture()
        let home = try Self.home(fixture).folder
        let file = try Self.agentMaskFile(fixture, home)
        let dir = fixture.folder()
        try HomeFolder.$current.withValue(home) {
            let started = try fixture.start(dir, masks: RunMasks(files: try RunStart.maskFilePaths([file])), variables: ["OFFSIDER_RUN": dir])
            #expect(started.state.masks.fileList == [file])
            for _ in 0..<2 {
                #expect(!Self.holds(home.path, try Data(contentsOf: URL(fileURLWithPath: dir + "/run.json"))))
                #expect(try Self.maskFiles(in: dir)?.first?.hasSuffix("/agent/~-project/run.mask.json") == true)
                #expect(try Self.loadedIDs(fixture, dir) == ["card"])
                _ = try RunFolder(path: dir).reserveNumber(now: fixture.now)
            }
        }
    }

    @Test("a shortened mask file in an agent's folder refuses the capture once it has gone, for another home folder and without its key, though a mask file stands at the path as written", arguments: ["gone", "other home", "no key"])
    func agentFolderMaskFileRefuses(change: String) throws {
        let fixture = try RunFixture()
        let home = try Self.home(fixture).folder
        let theirs = try Self.home(fixture, "you", ids: "other").folder
        let file = try Self.agentMaskFile(fixture, home)
        let theirFile = try Self.agentMaskFile(fixture, theirs)
        let literal = fixture.folder("agent/~-project")
        try FileManager.default.createDirectory(atPath: literal, withIntermediateDirectories: true)
        try Data(#"{"ids": ["other"]}"#.utf8).write(to: URL(fileURLWithPath: literal + "/run.mask.json"))
        let dir = try Self.folder(fixture, files: [home.savedPath(file)], home: change == "no key" ? nil : home.key)
        if change == "gone" { try FileManager.default.removeItem(atPath: file) }
        let error = HomeFolder.$current.withValue(change == "other home" ? theirs : home) { #expect(throws: CLIError.self) { try Self.loadedIDs(fixture, dir) } }
        #expect(error?.reason == .runUnavailable)
        if change == "other home" { #expect(error?.userFacingDescription.contains("--mask-file \(theirFile)`") == true, "the command names the file it says to check") }
    }

    @Test("0.20.0, which knows no key and reads each path as it stands, refuses a mask file kept in an agent's folder rather than skip it")
    func agentFolderMaskFileInOlderVersion() throws {
        let fixture = try RunFixture()
        let home = try Self.home(fixture).folder
        let inside = home.path + "/.claude/projects/\(Self.agentName(home.path))-project/run.mask.json"
        for file in [try Self.agentMaskFile(fixture, home), inside] {
            let error = #expect(throws: CLIError.self) { try MaskConfigs.combined(found: nil, runFiles: [home.savedPath(file)]) }
            #expect(error?.reason == .runUnavailable)
        }
    }

    @Test("a mask file's path loses the home folder's name and comes back exactly, one with a ~ of its own too", arguments: [
        ("/homes/me/app/m.json", "~/app/m.json"),
        ("/homes/me/.claude/projects/-homes-me-app/m.json", "~/.claude/projects/~-app/m.json"),
        ("/tmp/agent/-homes-me-app/m.json", "~//tmp/agent/~-app/m.json"),
        ("/tmp/agent/-homes-me/m.json", "~//tmp/agent/~/m.json"),
        ("/Volumes/copy/homes/me/m.json", "~//Volumes/copy~1/m.json"),
        ("/tmp/~x/-homes-me-app/~1/m.json", "~//tmp/~0x/~-app/~01/m.json"),
        ("/homes/me/~/m.json", "~/~0/m.json"),
        ("/tmp/~-app/m.json", "/tmp/~-app/m.json"),
        ("/tmp/-homes-me2-app/m.json", "/tmp/-homes-me2-app/m.json"),
    ])
    func savedPaths(path: String, saved: String) {
        let home = HomeFolder(path: "/homes/me")
        #expect(home.savedPath(path) == saved)
        #expect(home.wholePath(saved) == (saved.hasPrefix("~") ? path : nil))
    }

    @Test("a mask file's path Offsider would not have written that way names no file", arguments: ["~//tmp/m.json", "~//homes/me/m.json", "~root/m.json", "~", "tmp/~-app/m.json", "/tmp/~-app/m.json"])
    func unwrittenPaths(saved: String) {
        #expect(HomeFolder(path: "/homes/me").wholePath(saved) == nil)
    }

    @Test("a run.json from 0.20.0 or earlier, with whole paths and no key, still loads its masks, and its next capture shortens them")
    func olderRun() throws {
        let fixture = try RunFixture()
        let (home, maskFile) = try Self.home(fixture)
        let dir = try Self.folder(fixture, files: [maskFile])
        try HomeFolder.$current.withValue(home) { () throws -> Void in
            #expect(try Self.loadedIDs(fixture, dir) == ["balance"])
            #expect(try RunFolder(path: dir).reserveNumber(now: fixture.now) == 3)
            #expect(try Self.maskFiles(in: dir) == ["~/app/run.mask.json"])
            #expect(try Self.loadedIDs(fixture, dir) == ["balance"])
        }
    }

    @Test("a mask file that has gone, no longer parses or became a folder refuses the capture, from a new run.json and an older one", arguments: ["gone", "broken", "folder"], [false, true])
    func unusableMaskFileRefuses(change: String, older: Bool) throws {
        let fixture = try RunFixture()
        let (home, maskFile) = try Self.home(fixture)
        try HomeFolder.$current.withValue(home) {
            let dir = try Self.folder(fixture, files: [older ? maskFile : "~/app/run.mask.json"], home: older ? nil : home.key)
            #expect(try Self.loadedIDs(fixture, dir) == ["balance"])
            try FileManager.default.removeItem(atPath: maskFile)
            if change == "broken" { try Data("{".utf8).write(to: URL(fileURLWithPath: maskFile)) }
            if change == "folder" { try FileManager.default.createDirectory(atPath: maskFile, withIntermediateDirectories: false) }
            let error = #expect(throws: CLIError.self) { try Self.loadedIDs(fixture, dir) }
            #expect(error?.reason == .runUnavailable)
            #expect(error?.userFacingDescription.contains(maskFile) == true)
        }
    }

    @Test("run.json read with another home folder refuses, and is left as it is, though a mask file stands at the same place there")
    func otherHomeRefuses() throws {
        let fixture = try RunFixture()
        let (mine, maskFile) = try Self.home(fixture)
        let theirs = try Self.home(fixture, "you", ids: "other").folder
        let dir = fixture.folder()
        _ = try HomeFolder.$current.withValue(mine) {
            try fixture.start(dir, masks: RunMasks(ids: ["card number"], files: [maskFile]), variables: ["OFFSIDER_RUN": dir])
        }
        HomeFolder.$current.withValue(theirs) {
            let error = #expect(throws: CLIError.self) { try Self.loadedIDs(fixture, dir) }
            #expect(error?.reason == .runUnavailable)
            #expect(error?.userFacingDescription.contains("check that file first, then move run.json aside, then run `") == true)
            #expect(error?.userFacingDescription.contains("offsider run start \(dir) --mask-id 'card number' --mask-file \(theirs.path)/app/run.mask.json`") == true)
            #expect(throws: RunFolder.StateError.self) { try RunFolder(path: dir).reserveNumber(now: fixture.now) }
        }
        try HomeFolder.$current.withValue(mine) { () throws -> Void in #expect(try Self.loadedIDs(fixture, dir) == ["balance"]) }
    }

    @Test("a path in run.json that is not whole loads nothing unless Offsider wrote it for this home folder, though a mask file stands where it could lead", arguments: [
        ("~/app/run.mask.json", false), ("~root/app/run.mask.json", true), ("offsider.mask.example.json", true), ("~//homes/run.mask.json", true),
    ])
    func unprovenPathRefuses(path: String, keyed: Bool) throws {
        let fixture = try RunFixture()
        let home = try Self.home(fixture).folder
        _ = try Self.home(fixture, "meroot", ids: "other")
        let dir = try Self.folder(fixture, files: [path], home: keyed ? home.key : nil)
        let error = HomeFolder.$current.withValue(home) { #expect(throws: CLIError.self) { try Self.loadedIDs(fixture, dir) } }
        #expect(error?.reason == .runUnavailable)
    }

    @Test("a run taken over by a new session keeps its mask file once, whole in memory and ~/ in run.json")
    func takeover() throws {
        let fixture = try RunFixture()
        let (home, maskFile) = try Self.home(fixture)
        try HomeFolder.$current.withValue(home) {
            _ = try fixture.start(label: "in \(home.path)", masks: RunMasks(secure: true, files: [maskFile]))
            RunTests.newSession(after: fixture)
            let started = try RunRegistry.start(fixture.folder(), label: nil, masks: .defaults, explicit: RunMasks(), in: RunTakeoverTests.newEnvironment(fixture))
            #expect(started.tookOver)
            #expect(started.state.label == "in ~")
            #expect(started.state.masks.fileList == [maskFile])
            #expect(try Self.maskFiles(in: fixture.folder()) == ["~/app/run.mask.json"])
        }
    }

    @Test("HOME in the environment moves neither what run.json shortens nor the mask file its ~ names")
    func homeVariable() async throws {
        let fixture = try RunFixture()
        let dir = fixture.folder()
        let maskFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("offsider.mask.example.json").path
        let home = try #require(UserConfigDirectory.home())
        let started = try await TestHelpers.runOffsiderCommandSeparated("run start '\(dir)' --mask-file '\(maskFile)' --json", environment: ["OFFSIDER_RUN": dir, "HOME": fixture.root])
        #expect(started.exitCode == 0)
        #expect(!Self.holds(home, try Data(contentsOf: URL(fileURLWithPath: dir + "/run.json"))))
        let again = try await TestHelpers.runOffsiderCommandSeparated("run start '\(dir)' --mask-id card --json", environment: ["OFFSIDER_RUN": dir])
        #expect(again.stdout.contains(#""ids":["card"],"files":["\#(RunRegistry.absolute(maskFile))"]"#))
    }

    @Test("the home folder reads ~ in every spelling a log holds, and another folder is left alone", arguments: [
        ("open /homes/me/app/a.js:3", "open ~/app/a.js:3"),
        ("file:///homes/me/app", "file://~/app"),
        ("cwd=/homes/me", "cwd=~"),
        ("in /homes/me.", "in ~."),
        (#"{"path":"\/homes\/me\/app"}"#, #"{"path":"~\/app"}"#),
        (#"{"raw":"\\/homes\\/me\\/app"}"#, #"{"raw":"~\\/app"}"#),
        ("?file=%2Fhomes%2Fme%2Fapp&dir=%2fhomes%2fme", "?file=~%2Fapp&dir=~"),
        ("%252Fhomes%252Fme%252Fapp", "~%252Fapp"),
        (#"\\\\\\\\\\\\\\/homes\\\\\\\\\\\\\\/me\\\\\\\\\\\\\\/app"#, #"~\\\\\\\\\\\\\\/app"#),
        (#"{"path":"\u002Fhomes\u002fme\u002Fapp"}"#, #"{"path":"~\u002Fapp"}"#),
        ("/Homes/ME/app and /tmp/-homes-Me-app", "~/app and /tmp/~-app"),
        ("GET https://host/homes/ME/orders and https://host/list-homes-Me", "GET https://host/homes/ME/orders and https://host/list-homes-Me"),
        (#"{"url":"https:\/\/host\/homes\/ME\/orders","path":"\/homes\/ME\/app"}"#, #"{"url":"https:\/\/host\/homes\/ME\/orders","path":"~\/app"}"#),
        ("/homes//me//app and file:///homes/me", "~//app and file://~"),
        ("/private/tmp/agent/-homes-me-project/after.png", "/private/tmp/agent/~-project/after.png"),
        ("/tmp/-homes-me2-project", "/tmp/-homes-me2-project"),
        ("/homes/me2/app and /homes/me_old", "/homes/me2/app and /homes/me_old"),
        ("/homes/you/me and /homes", "/homes/you/me and /homes"),
    ])
    func spellings(text: String, expected: String) {
        #expect(HomeFolder(path: "/homes/me").shortened(text) == expected)
    }

    @Test("a person's step naming an agent's folder is short in the manifest and works again when the run is read")
    func personStepInAgentFolder() throws {
        let fixture = try RunFixture()
        let folder = try RunFolder.prepare(fixture.folder()).folder
        let ask = "Can you run `offsider app install '/tmp/agent/-homes-first-last-app/My App.apk' ~/b.apk` with file:///homes/first.last/c and myapp://host/~me?"
        try HomeFolder.$current.withValue(HomeFolder(path: "/homes/first.last")) {
            try folder.append(RunManifestLine(command: "app install", time: fixture.now, ms: 1, exit: 1, ask: ask))
            let saved = try String(contentsOfFile: folder.file(RunFolder.manifestName), encoding: .utf8)
            #expect(!saved.contains("first"))
            #expect(folder.manifest().first?.ask == ask.replacingOccurrences(of: "/homes/first.last", with: "~"))
            #expect(folder.privateManifestRead().lines.first?.ask == folder.manifest().first?.ask)
        }
    }

    @Test("a person's step with a quoted path in another letter case or with doubled slashes still opens its quote after the ~", arguments: ["/HOMES/me/My App/a.apk", "/homes//me//My App/a.apk"])
    func quotedSpellings(path: String) {
        #expect(HomeFolder(path: "/homes/me").shortenedCommand("run `offsider app install '\(path)'`") == "run `offsider app install ~/'My App/a.apk'`")
    }

    @Test("a name with a dot is hidden in an agent's folder too, and a home one folder deep never eats a flag")
    func hyphenatedNames() {
        #expect(HomeFolder(path: "/homes/first.last").shortened("/tmp/-homes-first-last-app/a.png") == "/tmp/~-app/a.png")
        #expect(HomeFolder(path: "/homes").shortened("--homes /homes/x") == "--homes ~/x")
    }
}
