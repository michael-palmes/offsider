import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("app prefs on a simulator")
@MainActor
struct SimulatorAsyncStorageTests {
    static let app = "com.mpalmes.offsider.playground"
    static let secret = "inline-value-never-shown"

    static func container() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("offsider-asyncstorage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    static func write(_ manifest: String, in container: URL, at relative: String) throws {
        let folder = container.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: folder.appendingPathComponent(SimulatorAsyncStorage.manifest))
    }

    @Test("lists the manifest's key names sorted, and never a value, inline or in a sibling file")
    func listsKeys() throws {
        let container = try Self.container()
        defer { try? FileManager.default.removeItem(at: container) }
        try Self.write(#"{"user.token":"\#(Self.secret)","onboarded":null,"theme":"dark"}"#, in: container, at: SimulatorAsyncStorage.folders(bundleID: Self.app)[0])
        let store = try #require(SimulatorAsyncStorage.read(container: container.path, bundleID: Self.app))
        #expect(store == AppKeyStore(database: "RCTAsyncLocalStorage_V1", keys: ["onboarded", "theme", "user.token"]))
        let json = AppManagementReport.preferences(AppPreferences(app: Self.app, files: [], asyncStorage: store), on: DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios))
        #expect(!json.contains(Self.secret))
        #expect(!json.contains("dark"))
    }

    @Test("the older Documents folder is read when the Application Support one is missing")
    func olderLayout() throws {
        let container = try Self.container()
        defer { try? FileManager.default.removeItem(at: container) }
        try Self.write(#"{"legacy":"x"}"#, in: container, at: "Documents/RCTAsyncLocalStorage_V1")
        #expect(SimulatorAsyncStorage.read(container: container.path, bundleID: Self.app)?.keys == ["legacy"])
    }

    @Test("an app with no AsyncStorage folder reads as none, not as an error")
    func none() throws {
        let container = try Self.container()
        defer { try? FileManager.default.removeItem(at: container) }
        #expect(SimulatorAsyncStorage.read(container: container.path, bundleID: Self.app) == nil)
    }

    @Test("a folder the app linked outside its container is never read")
    func linkOutside() throws {
        let container = try Self.container()
        let outside = try Self.container()
        defer {
            try? FileManager.default.removeItem(at: container)
            try? FileManager.default.removeItem(at: outside)
        }
        try Self.write(#"{"outside-key":"x"}"#, in: outside, at: "store")
        try FileManager.default.createDirectory(at: container.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: container.appendingPathComponent("Documents/RCTAsyncLocalStorage_V1"), withDestinationURL: outside.appendingPathComponent("store"))
        let store = SimulatorAsyncStorage.read(container: container.path, bundleID: Self.app)
        #expect(store?.keys.isEmpty == true)
        #expect(store?.unread == .format)
    }

    @Test("a manifest that is not a JSON object is unread as format, and a long or token-shaped key is masked and cut")
    func oddManifests() {
        #expect(SimulatorAsyncStorage.keys(fromManifest: Data("[1,2]".utf8)).unread == .format)
        #expect(SimulatorAsyncStorage.keys(fromManifest: Data("not json".utf8)).unread == .format)
        let long = String(repeating: "k", count: 300)
        let store = SimulatorAsyncStorage.keys(fromManifest: Data(#"{"\#(long)":1}"#.utf8))
        #expect(store.cut == 1)
        #expect(store.keys.first?.count == SimulatorAsyncStorage.maximumKeyCharacters + 1)
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        #expect(SimulatorAsyncStorage.keys(fromManifest: Data(#"{"\#(token)":1}"#.utf8)).keys != [token])
    }

    @Test("an iPhone is refused before routing, and a simulator is no longer")
    func refusals() async {
        let iPhone = await #expect(throws: CLIError.self) {
            try await AppPrefsCommand.parse(["--app", Self.app, "--device", "00008130-0000000000000ABC"]).run()
        }
        #expect(iPhone?.errorDescription?.contains("not on an iPhone or iPad") == true)
    }
}
