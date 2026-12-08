import Foundation
@testable import Offsider
@testable import OffsiderCore
import Testing

@Suite("Physical device banner: once per agent session")
struct SessionNoticeTests {
    static func root() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-notices-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return path
    }

    static let session = ProcessIdentity(pid: 4242, startTime: 1_000_000, name: "node")
    static let other = ProcessIdentity(pid: 4343, startTime: 2_000_000, name: "node")

    static func table(alive: [ProcessIdentity]) -> ProcessTable {
        ProcessTable { pid in alive.first { $0.pid == pid }.map { ($0, 1) } }
    }

    @Test("a session reads each banner once; another session, or a changed banner, reads it again")
    func oncePerSession() throws {
        let root = try Self.root()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = SessionNoticeStore(root: root, processes: Self.table(alive: [Self.session, Self.other]))
        #expect(store.firstTime("phone A until 18:00", owner: Self.session))
        #expect(!store.firstTime("phone A until 18:00", owner: Self.session))
        #expect(store.firstTime("phone B until 18:00", owner: Self.session))
        #expect(store.firstTime("phone A until 18:00", owner: Self.other))
        #expect(store.firstTime("phone A until 19:00", owner: Self.session))
    }

    @Test("the store keeps digests, never the banner's words, and sweeps sessions that have ended")
    func digestsAndSweep() throws {
        let root = try Self.root()
        defer { try? FileManager.default.removeItem(atPath: root) }
        _ = SessionNoticeStore(root: root, processes: Self.table(alive: [Self.session, Self.other])).firstTime("Test iPhone", owner: Self.other)
        let store = SessionNoticeStore(root: root, processes: Self.table(alive: [Self.session]))
        _ = store.firstTime("Test iPhone", owner: Self.session)
        let folder = (root as NSString).appendingPathComponent(SessionNoticeStore.directoryName)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder)
        #expect(files == [SessionNoticeStore.fileName(Self.session)])
        let text = try String(contentsOfFile: (folder as NSString).appendingPathComponent(files[0]), encoding: .utf8)
        #expect(!text.contains("iPhone"))
    }

    @Test("an agent reads the banner once, a person on every command, and OFFSIDER_OUTPUT decides first")
    func audience() {
        #expect(SessionNoticeAudience.once(environment: ["CLAUDE_CODE_CHILD_SESSION": "1"], stderrIsTerminal: true))
        #expect(SessionNoticeAudience.once(environment: [:], stderrIsTerminal: false))
        #expect(!SessionNoticeAudience.once(environment: [:], stderrIsTerminal: true))
        #expect(!SessionNoticeAudience.once(environment: ["OFFSIDER_OUTPUT": "person", "AI_AGENT": "1"], stderrIsTerminal: false))
        #expect(SessionNoticeAudience.once(environment: ["OFFSIDER_OUTPUT": "agent"], stderrIsTerminal: true))
    }

    @Test("--json carries the banner as physicalDevice: platform, name, id, until, apps")
    func bannerJSON() throws {
        let allowance = PolicyFixtures.entry(apps: ["com.mpalmes.offsider.playground"])
        let json = allowance.bannerJSON(managed: false, wholeDevice: false)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["platform"] as? String == "ios")
        #expect(object["id"] as? String == allowance.key)
        #expect(object["apps"] as? [String] == ["com.mpalmes.offsider.playground"])
        #expect(object["until"] is String)
        #expect(object["testDevice"] as? Bool == false)
    }
}
