import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

@Suite("Android app clear")
@MainActor
struct AndroidAppClearTests {
    static let package = "com.example.fixture"
    static let device = AndroidBackendTests.device

    static func clear(_ stdout: String) async throws -> (AppClear, [String]) {
        let (backend, server) = try AndroidAppLifecycleTests.setUp { _ in FakeAdbServer.shell(stdout: stdout) }
        let result = try await backend.clearAppData(package, on: device)
        return (result, AndroidAppLifecycleTests.shellCommands(server))
    }

    @Test("one round trip checks the app is there, then pm clear on the quoted package alone")
    func oneRoundTrip() async throws {
        let (result, commands) = try await Self.clear("offsider: running\nSuccess\n")
        #expect(result == AppClear(app: Self.package, wasRunning: true))
        #expect(commands == [AndroidAppPackage.clearScript(package: Self.package)])
        let script = AndroidAppPackage.clearScript(package: Self.package)
        #expect(script.hasPrefix("p='\(Self.package)'\n"))
        #expect(script.hasSuffix("\npm clear \"$p\""))
        #expect(try await Self.clear("offsider: stopped\nSuccess\n").0.wasRunning == false)
    }

    @Test("an app that is not installed fails as not installed, and nothing is cleared")
    func notInstalled() async throws {
        await #expect(throws: AndroidError.self) { try await Self.clear("offsider: not-installed\n") }
    }

    @Test("Android's refusal, or no answer, fails rather than reading as cleared", arguments: ["Failed\n", "Error: java.lang.SecurityException\n", "\n"])
    func refused(reply: String) async throws {
        await #expect(throws: (any Error).self) { try await Self.clear("offsider: stopped\n" + reply) }
    }

    @Test("a package id that is not a plain app id is refused before anything reaches the shell", arguments: ["com.example;reboot", "com.example app", "$(id)"])
    func refusesOddIDs(app: String) async throws {
        let (backend, server) = try AndroidAppLifecycleTests.setUp { _ in FakeAdbServer.shell(stdout: "Success\n") }
        await #expect(throws: (any Error).self) { try await backend.clearAppData(app, on: Self.device) }
        #expect(AndroidAppLifecycleTests.shellCommands(server).isEmpty)
    }

    @Test("the reply parser reads only Success or Failed")
    func reply() {
        #expect(AndroidAppPackage.clearReply("offsider: stopped\nSuccess") == .success)
        #expect(AndroidAppPackage.clearReply("Failed") == .failed)
        #expect(AndroidAppPackage.clearReply("offsider: stopped\nSuccessful nonsense") == .unknown)
    }
}
