import Darwin
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Saved Xcode")
struct SavedXcodeTests {
    /// A home of its own, so nothing reads or writes the person's `~/.config/offsider`.
    static func store() throws -> (store: SavedXcodeStore, home: String) {
        let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("offsider-xcode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        return (SavedXcodeStore(directory: UserConfigDirectory(home: home)), home)
    }

    @Test("a saved choice reads back, is a private file, and reset removes it")
    func roundTrip() throws {
        let (store, home) = try Self.store()
        defer { try? FileManager.default.removeItem(atPath: home) }
        #expect(try store.load() == nil)
        try store.save(developerDirectory: "/Applications/Xcode-beta.app/Contents/Developer")
        #expect(try store.load() == "/Applications/Xcode-beta.app/Contents/Developer")
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        #expect(try store.remove())
        #expect(try store.load() == nil)
        #expect(try store.remove() == false)
    }

    @Test("DEVELOPER_DIR wins, then the saved Xcode, then xcode-select's; a damaged file is reported, never used")
    func precedence() throws {
        let (store, home) = try Self.store()
        defer { try? FileManager.default.removeItem(atPath: home) }
        #expect(SavedXcode.resolve(environment: [:], load: store.load) == .none)
        try store.save(developerDirectory: "/Applications/Xcode-beta.app/Contents/Developer")
        #expect(SavedXcode.resolve(environment: [:], load: store.load) == .applied("/Applications/Xcode-beta.app/Contents/Developer"))
        #expect(SavedXcode.resolve(environment: ["DEVELOPER_DIR": ""], load: store.load) == .applied("/Applications/Xcode-beta.app/Contents/Developer"))
        #expect(SavedXcode.resolve(environment: ["DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"], load: store.load) == .environment)
        try Data("{\"version\":1,\"developerDirectory\":\"relative\"}".utf8).write(to: URL(fileURLWithPath: store.path))
        guard case .unreadable = SavedXcode.resolve(environment: [:], load: store.load) else {
            Issue.record("a relative path was used")
            return
        }
    }

    @Test("a file another user could change is refused rather than trusted")
    func looseFileRefused() throws {
        let (store, home) = try Self.store()
        defer { try? FileManager.default.removeItem(atPath: home) }
        try store.save(developerDirectory: "/Applications/Xcode-beta.app/Contents/Developer")
        chmod(store.path, 0o666)
        guard case .unreadable = SavedXcode.resolve(environment: [:], load: store.load) else {
            Issue.record("a group-writable file was used")
            return
        }
    }

    @Test("a message names offsider xcode as the source only while DEVELOPER_DIR is the saved one this process set")
    func source() {
        let saved = "/Applications/Xcode-beta.app/Contents/Developer"
        #expect(DeveloperDirectorySource.of(environment: ["DEVELOPER_DIR": saved], saved: saved) == .saved)
        #expect(DeveloperDirectorySource.of(environment: ["DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"], saved: saved) == .environment)
        #expect(DeveloperDirectorySource.of(environment: [:], saved: saved) == .xcodeSelect)
        #expect(DeveloperDirectorySource.of(environment: ["DEVELOPER_DIR": saved], saved: nil) == .environment)
    }

    @Test("an app or its Contents/Developer folder names the same developer directory")
    func developerDirectory() {
        #expect(SavedXcode.developerDirectory(for: "/Applications/Xcode-beta.app") == "/Applications/Xcode-beta.app/Contents/Developer")
        #expect(SavedXcode.developerDirectory(for: "/Applications/Xcode-beta.app/") == "/Applications/Xcode-beta.app/Contents/Developer")
        #expect(SavedXcode.developerDirectory(for: "/Applications/Xcode-beta.app/Contents/Developer") == "/Applications/Xcode-beta.app/Contents/Developer")
        #expect(SavedXcode.app(of: "/Applications/Xcode-beta.app/Contents/Developer") == "/Applications/Xcode-beta.app")
    }

    @Test("xcode use saves only an Apple-signed Xcode 26 or later, refusing anything else with xcode_unusable")
    func useChecksTrustAndVersion() throws {
        let root = (DeveloperDirectoryTrust.realPath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()) + "/offsider-xcode-use-\(UUID().uuidString)"
        let developer = root + "/Xcode-beta.app/Contents/Developer"
        try FileManager.default.createDirectory(atPath: developer, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let trusted = DeveloperDirectoryTrust(validator: { _ in nil })
        #expect(try XcodeUse.check(root + "/Xcode-beta.app", trust: trusted, version: { _ in "27.1" }) == developer)
        #expect(try XcodeUse.check(developer, trust: trusted, version: { _ in "26.0" }) == developer)
        #expect(try XcodeUse.check(root + "/./other/../Xcode-beta.app/", trust: trusted, version: { _ in "27.1" }) == developer)

        let unsigned = #expect(throws: CLIError.self) {
            try XcodeUse.check(root + "/Xcode-beta.app", trust: DeveloperDirectoryTrust(validator: { _ in .notAppleSigned }), version: { _ in "27.1" })
        }
        #expect(unsigned?.reason == .xcodeUnusable)
        #expect(unsigned?.userFacingDescription.contains("Apple did not sign") == true)

        let old = #expect(throws: CLIError.self) { try XcodeUse.check(root + "/Xcode-beta.app", trust: trusted, version: { _ in "15.4" }) }
        #expect(old?.reason == .xcodeUnusable)
        #expect(old?.userFacingDescription.contains("needs Xcode 26 or later") == true)

        let notXcode = #expect(throws: CLIError.self) { try XcodeUse.check(root, trust: trusted, version: { _ in "27.1" }) }
        #expect(notXcode?.reason == .xcodeUnusable)
    }

    @Test("xcode use refuses a folder that is not an Xcode app, writing nothing, with exit 9")
    func useRefusesAFolder() async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated("xcode use /tmp --json")
        #expect(result.exitCode == 9)
        #expect(result.stdout.contains("\"reason\":\"xcode_unusable\""), "\(result.stdout)")
    }

    @Test("show prints the Xcode in use, its source and what is saved, as one JSON object")
    func showJSON() throws {
        let choice = XcodeChoice(developerDirectory: "/Applications/Xcode-beta.app/Contents/Developer", source: .saved, saved: "/Applications/Xcode-beta.app/Contents/Developer")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(choice.json.utf8)) as? [String: Any])
        #expect(object["source"] as? String == "offsider xcode")
        #expect(object["app"] as? String == "/Applications/Xcode-beta.app")
        #expect(object["saved"] as? String == "/Applications/Xcode-beta.app/Contents/Developer")
        let overridden = XcodeChoice.after(saving: "/Applications/Xcode-beta.app/Contents/Developer", environment: ["DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"])
        #expect(overridden.source == .environment)
        #expect(overridden.text.contains("Saved but not in use, as DEVELOPER_DIR wins: /Applications/Xcode-beta.app."))
    }

    @Test("saving another Xcode over a saved one is not mistaken for a DEVELOPER_DIR the shell set")
    func replacingASavedChoice() {
        let old = "/Applications/Xcode.app/Contents/Developer"
        let new = "/Applications/Xcode-beta.app/Contents/Developer"
        let replaced = XcodeChoice.after(saving: new, environment: XcodeChoice.shell(["DEVELOPER_DIR": old], applied: old))
        #expect(replaced.source == .saved)
        #expect(replaced.developerDirectory == new)
        let shellSet = XcodeChoice.after(saving: new, environment: XcodeChoice.shell(["DEVELOPER_DIR": old], applied: nil))
        #expect(shellSet.source == .environment)
    }

    @Test("doctor's fix for a refused or misplaced saved Xcode is a new saved choice, never xcode-select, which it beats")
    func doctorFixesASavedChoiceWithXcodeUse() {
        let refused = DoctorRules.xcodeTrust(.failure(.modified), path: "/Applications/Xcode-beta.app/Contents/Developer", source: .saved, installed: [
            XcodeBundle(path: "/Applications/Xcode.app", version: "27.1", appleSigned: true),
        ])
        #expect(refused.status == .fail)
        #expect(refused.hint == "offsider xcode use /Applications/Xcode.app")
        let elsewhere = TrustedDeveloperDirectory(resolved: "/Users/me/Xcode-beta.app/Contents/Developer", app: "/Users/me/Xcode-beta.app")
        let moved = DoctorRules.xcodeTrust(.success(elsewhere), path: elsewhere.resolved, source: .saved, installed: [])
        #expect(moved.hint == "Move Xcode into /Applications, then run offsider xcode use /Applications/Xcode-beta.app.")
    }

    @Test("doctor passes a saved Apple-signed Xcode in /Applications and says it was chosen with offsider xcode use")
    func doctorPassesASavedChoice() {
        let trusted = TrustedDeveloperDirectory(resolved: "/Applications/Xcode-beta.app/Contents/Developer", app: "/Applications/Xcode-beta.app")
        let verdict = DoctorRules.xcodeTrust(.success(trusted), path: trusted.resolved, source: .saved, installed: [])
        #expect(verdict.status == .pass)
        #expect(verdict.detail.hasSuffix("chosen with offsider xcode use"))
    }
}
