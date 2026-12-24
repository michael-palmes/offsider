import Darwin
import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("run stop --summary reads only a folder that is the user's alone")
@MainActor
struct RunStopSummaryTests {
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)
    static let ask = "Can you run `offsider unlock-code set --device emulator-5554` in your own terminal?"
    static let planted = "0007-screenshot-09.00.00.png"

    /// An `OFFSIDER_RUN` folder holding one person step and a numbered file no line names.
    static func folderRun(_ fixture: RunFixture) throws -> (dir: String, variables: [String: String]) {
        let dir = fixture.folder()
        let variables = ["OFFSIDER_RUN": dir]
        _ = try fixture.start(dir, variables: variables)
        PersonStepQueue(environment: fixture.environment(variables: variables), command: "type", arguments: [])
            .record(ask: ask, exit: 1, reason: "person_required", device: emulator)
        #expect(FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent(planted), contents: Data()))
        return (dir, variables)
    }

    @Test("under OFFSIDER_RUN, a folder others can write to shows none of its manifest or files, still ends the run and names the chmod; once fixed it reads")
    func sharedFolderUnderOverride() throws {
        let fixture = try RunFixture()
        let (dir, variables) = try Self.folderRun(fixture)
        #expect(chmod(dir, 0o770) == 0)

        let shared = try #require(RunRegistry.stop(in: fixture.environment(variables: variables)).first)
        #expect(shared.entries.isEmpty && shared.unrecorded.isEmpty)
        #expect(shared.unreadNote == "Other users can write to this folder, so its manifest was not read: run `chmod go-w \(VerifyOutput.shellWord(dir))`, then `offsider run stop --summary`.")
        #expect(try RunFolder(path: dir).readState()?.stoppedAt != nil)
        let text = shared.text(now: fixture.now, timeZone: RunFixture.timeZone)
        #expect(text.contains("chmod go-w") && !text.contains(Self.ask) && !text.contains(Self.planted))
        let json = shared.jsonLine(timeZone: RunFixture.timeZone)
        #expect(json.contains(#""sharedFolder":true"#) && !json.contains(Self.ask) && !json.contains(Self.planted) && !json.contains("untrusted"))
        let page = StartPersonView.runStopped(shared, summary: false, now: fixture.now, timeZone: RunFixture.timeZone)
        #expect(StartFixtures.capture(page, out: .agent, err: .agent).out.hasSuffix("0 files, 0 failures.\n\(shared.unreadNote ?? "")\n"))
        #expect(StartFixtures.capture(page).out.contains("chmod go-w"))

        #expect(chmod(dir, 0o700) == 0)
        let fixed = try #require(RunRegistry.stop(in: fixture.environment(variables: variables)).first)
        #expect(fixed.unreadNote == nil && fixed.entries.compactMap(\.ask) == [Self.ask] && fixed.unrecorded == [Self.planted])
        #expect(fixed.jsonLine().contains(#""sharedFolder":false"#))
    }

    @Test("the timeline read refuses a linked folder, a linked manifest and another owner, listing no file")
    func refusals() throws {
        let fixture = try RunFixture()
        let (dir, _) = try Self.folderRun(fixture)
        let folder = RunFolder(path: dir)
        let read = folder.privateTimelineRead()
        #expect(read.refusal == nil && read.lines.count == 1 && read.unrecorded == [Self.planted])
        let stranger = folder.privateTimelineRead(uid: getuid() + 1)
        #expect(stranger.refusal == .notYours && stranger.lines.isEmpty && stranger.unrecorded.isEmpty)

        let link = dir + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: dir)
        defer { try? FileManager.default.removeItem(atPath: link) }
        let linked = RunFolder(path: link).privateTimelineRead()
        #expect(linked.refusal == .link && linked.unrecorded.isEmpty)

        let elsewhere = dir + "-elsewhere.ndjson"
        try FileManager.default.moveItem(atPath: folder.file(RunFolder.manifestName), toPath: elsewhere)
        defer { try? FileManager.default.removeItem(atPath: elsewhere) }
        try FileManager.default.createSymbolicLink(atPath: folder.file(RunFolder.manifestName), withDestinationPath: elsewhere)
        let manifestLink = folder.privateTimelineRead()
        #expect(manifestLink.refusal == .link && manifestLink.lines.isEmpty && manifestLink.unrecorded.isEmpty)
    }

    @Test("the files listed are the open folder's, even after another folder is swapped in at its path")
    func listingFollowsTheOpenFolder() throws {
        let fixture = try RunFixture()
        let dir = try RunFolder.prepare(fixture.folder()).folder.path
        #expect(FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent("0001-screenshot-09.00.00.png"), contents: Data()))
        let descriptor = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        try FileManager.default.moveItem(atPath: dir, toPath: dir + "-moved")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
        #expect(FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent(Self.planted), contents: Data()))
        let names = RunFolder.entryNames(in: descriptor)
        #expect(names.contains("0001-screenshot-09.00.00.png") && !names.contains(Self.planted))
    }

    @Test("run stop --summary --json under OFFSIDER_RUN warns on stderr with the chmod when others can write to the folder")
    func jsonWarnsOnStderr() async throws {
        let fixture = try RunFixture()
        let (dir, variables) = try Self.folderRun(fixture)
        #expect(chmod(dir, 0o770) == 0)
        let stopped = try await TestHelpers.runOffsiderCommandSeparated("run stop --summary --json", environment: variables)
        #expect(stopped.exitCode == 0)
        #expect(stopped.stdout.contains(#""sharedFolder":true"#) && !stopped.stdout.contains(Self.ask))
        #expect(stopped.stderr.contains("Warning: Other users can write to this folder") && stopped.stderr.contains("chmod go-w"), "\(stopped.stderr)")
        #expect(chmod(dir, 0o700) == 0)
    }
}
