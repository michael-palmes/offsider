import Darwin
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Doctor Fixes Tests")
@MainActor
struct DoctorFixesTests {
    private func makeBrokerDirectory(entries: [String]) throws -> DoctorContext {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("offsider-doctor-fix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for entry in entries {
            FileManager.default.createFile(atPath: root.appendingPathComponent(entry).path, contents: nil)
        }
        var context = DoctorContext()
        context.brokerRootPath = root.path
        return context
    }

    @Test("A directory holding only stale sockets and locks is removed")
    func removesStaleDirectory() throws {
        let context = try makeBrokerDirectory(entries: ["a-b-v2.sock", "a-b-v2.sock.lock", "a-b-v2.sock.lifetime.lock"])
        defer { try? FileManager.default.removeItem(atPath: context.brokerRootPath) }

        let result = DoctorFixes.removeStaleBrokerDirectory(context)

        #expect(result.outcome == .applied)
        #expect(!FileManager.default.fileExists(atPath: context.brokerRootPath))
        #expect(DoctorFixes.removeStaleBrokerDirectory(context).outcome == .skipped)
    }

    @Test("A directory with a live broker is kept")
    func keepsLiveBroker() throws {
        let context = try makeBrokerDirectory(entries: [])
        defer { try? FileManager.default.removeItem(atPath: context.brokerRootPath) }
        let live = (context.brokerRootPath as NSString).appendingPathComponent("live-v2.sock")
        let stale = (context.brokerRootPath as NSString).appendingPathComponent("stale-v2.sock")
        FileManager.default.createFile(atPath: live, contents: nil)
        FileManager.default.createFile(atPath: stale, contents: nil)
        let lock = try HIDBroker.acquireLifetimeLock(endpoint: live)
        defer {
            flock(lock, LOCK_UN)
            Darwin.close(lock)
        }

        let result = DoctorFixes.removeStaleBrokerDirectory(context)

        #expect(result.outcome == .skipped)
        #expect(FileManager.default.fileExists(atPath: stale))
    }

    @Test("A directory with entries Offsider did not create is kept")
    func keepsUnknownEntries() throws {
        let context = try makeBrokerDirectory(entries: ["a-b-v2.sock", "notes.txt"])
        defer { try? FileManager.default.removeItem(atPath: context.brokerRootPath) }

        let result = DoctorFixes.removeStaleBrokerDirectory(context)

        #expect(result.outcome == .skipped)
        #expect(FileManager.default.fileExists(atPath: context.brokerRootPath))
    }

    @Test("A healthy directory with nothing stale is kept")
    func keepsHealthyDirectory() throws {
        let context = try makeBrokerDirectory(entries: ["a-b-v2.sock.lifetime.lock"])
        defer { try? FileManager.default.removeItem(atPath: context.brokerRootPath) }

        #expect(DoctorFixes.removeStaleBrokerDirectory(context).outcome == .skipped)
        #expect(FileManager.default.fileExists(atPath: context.brokerRootPath))
    }

    @Test("A regular file at the broker path is left in place")
    func keepsFileAtBrokerPath() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("offsider-doctor-fix-\(UUID().uuidString)").path
        FileManager.default.createFile(atPath: path, contents: Data("not ours".utf8), attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(atPath: path) }
        var context = DoctorContext()
        context.brokerRootPath = path

        let result = DoctorFixes.removeStaleBrokerDirectory(context)

        #expect(result.outcome == .skipped)
        #expect(FileManager.default.contents(atPath: path) == Data("not ours".utf8))
    }

    /// A simulator whose keyboard flag reads `flags` in turn, then keeps the last one; unplugging sets it to `afterUnplug`.
    private final class FakeKeyboard {
        var flags: [Int?]
        var afterUnplug: Int?
        var error: (any Error)?
        private(set) var unplugs = 0

        init(_ flags: [Int?], afterUnplug: Int? = 0, error: (any Error)? = nil) {
            self.flags = flags
            self.afterUnplug = afterUnplug
            self.error = error
        }

        @MainActor var keyboard: DoctorFixes.HardwareKeyboard {
            DoctorFixes.HardwareKeyboard(
                attached: { self.flags.count > 1 ? self.flags.removeFirst() : self.flags[0] },
                unplug: {
                    self.unplugs += 1
                    if let error = self.error { throw error }
                    self.flags = [self.afterUnplug]
                },
                pause: { _ in }
            )
        }
    }

    private func unplug(
        _ fake: FakeKeyboard, udid: String? = "TEST-SIMULATOR-UDID", booted: Bool = true, openedDeviceHub: Bool = false, lockRoot: String? = nil
    ) async throws -> DoctorFixResult {
        let root = try lockRoot ?? makePrivateLockRoot()
        defer { if lockRoot == nil { try? FileManager.default.removeItem(atPath: root) } }
        let claims = DeviceClaims()
        claims.root = { root }
        claims.environment = [:]
        var context = DoctorContext()
        context.xcodeMajor = 27
        context.simulatorBooted = booted
        let result = await DoctorFixes.unplugHardwareKeyboard(context, udid: udid, openedDeviceHub: openedDeviceHub, claims: claims) { _ in fake.keyboard }
        #expect(claims.heldKeys.isEmpty, "the fix keeps the device locked")
        return result
    }

    @Test("A plugged in hardware keyboard is unplugged once, and the result says what brings it back")
    func unplugsHardwareKeyboard() async throws {
        let fake = FakeKeyboard([1])
        let result = try await unplug(fake)
        #expect(result.id == .simulatorKeyboard)
        #expect(result.outcome == .applied)
        #expect(result.detail.contains("Close this simulator's Device Hub window"))
        #expect(fake.unplugs == 1)
    }

    @Test("A simulator with no hardware keyboard, an unreadable one, one that is off or none named is left alone", arguments: [
        (0, "TEST-SIMULATOR-UDID", true), (nil, "TEST-SIMULATOR-UDID", true), (1, "TEST-SIMULATOR-UDID", false), (1, nil, true),
    ] as [(Int?, String?, Bool)])
    func leavesKeyboardAlone(flag: Int?, udid: String?, booted: Bool) async throws {
        let fake = FakeKeyboard([flag])
        #expect(try await unplug(fake, udid: udid, booted: booted).outcome == .skipped)
        #expect(fake.unplugs == 0)
    }

    @Test("A keyboard Device Hub plugs in just after --fix opened it is unplugged too")
    func catchesLateKeyboard() async throws {
        let late = FakeKeyboard([0, 0, 0, 1])
        #expect(try await unplug(late, openedDeviceHub: true).outcome == .applied)
        #expect(late.unplugs == 1)
    }

    @Test("A keyboard that stays plugged in, or cannot be read again, is a failure, never a success", arguments: [1, nil] as [Int?])
    func reportsKeyboardThatStays(after: Int?) async throws {
        #expect(try await unplug(FakeKeyboard([1], afterUnplug: after)).outcome == .failed)
    }

    @Test("A simulator that refuses the change fails with its reason")
    func reportsUnplugError() async throws {
        let result = try await unplug(FakeKeyboard([1], error: DoctorTimeoutError(operation: "Unplugging", seconds: 10)))
        #expect(result.outcome == .failed)
        #expect(result.detail == "Unplugging did not finish within 10 s")
    }

    @Test("A simulator another command holds keeps its keyboard, and the result names the holder")
    func leavesBusySimulator() async throws {
        let root = try makePrivateLockRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let holder = DeviceClaims()
        holder.root = { root }
        holder.environment = [:]
        holder.configure(command: "batch", waitOption: nil)
        try await holder.claim(DeviceLockKey(platform: .ios, id: "TEST-SIMULATOR-UDID"))
        defer { holder.releaseAll() }

        let fake = FakeKeyboard([1])
        let result = try await unplug(fake, lockRoot: root)
        #expect(result.outcome == .skipped)
        #expect(result.detail.contains("batch"))
        #expect(fake.unplugs == 0)
    }

    @Test("Nothing in Offsider opens a simulator's Device Hub window, as an open one plugs in a hardware keyboard at every boot")
    func neverOpensDeviceWindow() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100, "the scan found only \(files.count) files")
        let found = try files.filter { try String(contentsOf: $0, encoding: .utf8).contains("devices://") }.map(\.lastPathComponent)
        #expect(found.isEmpty, "\(found) open a Device Hub link")
    }
}
