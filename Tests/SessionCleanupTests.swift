import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Session stop cleanup")
struct SessionCleanupTests {
    static let session = ProcessIdentity(pid: 100, startTime: 100_000, name: "node")
    static let other = ProcessIdentity(pid: 900, startTime: 900_000, name: "node")
    static let emulator = ProcessIdentity(pid: 4242, startTime: 4_242_000, name: "qemu-system-aarch64")
    static let simulator = "00000000-0000-0000-0000-000000000001"

    static func record(owner: ProcessIdentity?, instance: ProcessIdentity = emulator) -> BootRecord {
        BootRecord(platform: .android, key: "Offsider_E2E", instance: instance, owner: owner, booted: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test("only a boot this session started, still the same boot, may be shut down; anything found running stays")
    func ownership() {
        let chain = [ProcessIdentity(pid: 300, startTime: 300_000, name: "offsider"), ProcessIdentity(pid: 200, startTime: 200_000, name: "zsh"), Self.session]
        #expect(BootOwnership.of(Self.record(owner: Self.session), running: Self.emulator, ancestors: chain) == .thisSession)
        #expect(BootOwnership.of(nil, running: Self.emulator, ancestors: chain) == .foundRunning)
        #expect(BootOwnership.of(Self.record(owner: nil), running: Self.emulator, ancestors: chain) == .foundRunning)
        #expect(BootOwnership.of(Self.record(owner: Self.other), running: Self.emulator, ancestors: chain) == .otherSession(Self.other))
        let restarted = ProcessIdentity(pid: 4242, startTime: 9_999_000, name: "qemu-system-aarch64")
        #expect(BootOwnership.of(Self.record(owner: Self.session), running: restarted, ancestors: chain) == .bootedAgain)
        #expect(BootOwnership.of(Self.record(owner: Self.session), running: nil, ancestors: chain) == .bootedAgain)
        #expect(BootOwnership.thisSession.leftRunning("Offsider_E2E") == nil)
        #expect(BootOwnership.foundRunning.leftRunning("Offsider_E2E") == "Left Offsider_E2E running: this session did not boot it.")
    }

    @Test("--shutdown fails when it leaves a device this session booted, naming the shutdown to run, and stays quiet for one it never booted")
    func leftOwnBootFails() throws {
        let chain = [ProcessIdentity(pid: 300, startTime: 300_000, name: "offsider"), Self.session]
        let mine = Self.record(owner: Self.session)
        let left = try #require(SessionStop.kept(.bootedAgain, record: mine, ancestors: chain, name: "Offsider_E2E", id: "emulator-5554"))
        let cleanup = SessionCleanup(device: "emulator-5554", shutdown: left)
        let failure = try #require(SessionStop.failure(cleanup))
        #expect(failure.reason == .shutdownFailed)
        #expect(failure.reason.exitCode.rawValue != 0)
        #expect(failure.hint == "offsider shutdown emulator-5554")
        #expect(failure.errorDescription?.contains("though this session booted it") == true)
        let shutdown = try #require(cleanup.jsonFields(booted: []).fields["shutdown"] as? [String: Any])
        #expect(shutdown["state"] as? String == "left")
        #expect(shutdown["bootedBySession"] as? Bool == true)
        #expect(shutdown["hint"] as? String == "offsider shutdown emulator-5554")

        #expect(SessionStop.kept(.thisSession, record: mine, ancestors: chain, name: "Offsider_E2E", id: "emulator-5554") == nil)
        for (ownership, record) in [(BootOwnership.bootedAgain, Self.record(owner: Self.other)), (.foundRunning, nil), (.otherSession(Self.other), Self.record(owner: Self.other))] {
            let kept = try #require(SessionStop.kept(ownership, record: record, ancestors: chain, name: "Offsider_E2E", id: "emulator-5554"))
            guard case .left = kept else { Issue.record("\(ownership) failed the stop: \(kept)"); continue }
            #expect(SessionStop.failure(SessionCleanup(device: "emulator-5554", shutdown: kept)) == nil)
        }
        #expect(SessionStop.failure(SessionCleanup(device: "emulator-5554", shutdown: .done(name: "Offsider_E2E"))) == nil)
        #expect(SessionStop.failure(nil) == nil)
    }

    @Test("a boot record reads back only under its own device, from a private file")
    func storeRoundTrip() throws {
        let store = BootRecordStore(root: try makePrivateLockRoot())
        #expect(store.record(platform: .android, key: "Offsider_E2E") == nil)
        try store.save(Self.record(owner: Self.session))
        #expect(store.record(platform: .android, key: "Offsider_E2E") == Self.record(owner: Self.session))
        #expect(store.record(platform: .ios, key: "Offsider_E2E") == nil)
        #expect(store.record(platform: .android, key: "Offsider_E2E_Fold") == nil)
        store.remove(platform: .android, key: "Offsider_E2E")
        #expect(store.record(platform: .android, key: "Offsider_E2E") == nil)
    }

    @Test("another session's lease is never released, whatever --release-lease asks; this session's is")
    @MainActor
    func releasesOnlyThisSessionsLease() async throws {
        let processes = FakeProcesses()
        processes.add(pid: 900, name: "node", parent: 1, startTime: 900_000)
        let leases = DeviceLeaseStore(root: try makePrivateLockRoot())
        let now = Date()
        let key = Self.simulator.uppercased()
        _ = try leases.set(platform: .ios, key: key, now: now) { _ in DeviceLease(label: "theirs", created: now, expires: now.addingTimeInterval(600), pid: 901, owner: Self.other) }

        let kept = try await SessionStop.cleanUp(Self.simulator, shutdown: false, releaseLease: true, leases: leases, environment: [:], processes: processes.processTable)
        guard case .left(let label, let why) = kept.lease else { Issue.record("released another session's lease: \(String(describing: kept.lease))"); return }
        #expect(label == "theirs")
        #expect(why.contains("another session holds it"))
        #expect(leases.lease(platform: .ios, key: key, now: now)?.label == "theirs")

        let mine = try await SessionStop.cleanUp(
            Self.simulator, shutdown: false, releaseLease: true, leases: leases, environment: [DeviceLeaseRules.sessionVariable: "theirs"], processes: processes.processTable
        )
        #expect(mine.lease == .released(label: "theirs"))
        #expect(leases.lease(platform: .ios, key: key, now: now) == nil)

        let none = try await SessionStop.cleanUp(Self.simulator, shutdown: false, releaseLease: true, leases: leases, environment: [:], processes: processes.processTable)
        #expect(none.lease == .notLeased)
    }

    @Test("releasing a lease that another session replaced after it was read leaves the new lease in place")
    func releaseKeepsAReplacingLease() throws {
        let leases = DeviceLeaseStore(root: try makePrivateLockRoot())
        let now = Date()
        let key = Self.simulator.uppercased()
        let read = try leases.set(platform: .ios, key: key, now: now) { _ in DeviceLease(label: "mine", created: now, expires: now.addingTimeInterval(600), pid: 900, owner: nil) }.lease
        _ = try leases.set(platform: .ios, key: key, now: now) { _ in DeviceLease(label: "theirs", created: now, expires: now.addingTimeInterval(600), pid: 901, owner: Self.other) }

        #expect(!leases.remove(platform: .ios, key: key, ifStill: read, now: now))
        #expect(leases.lease(platform: .ios, key: key, now: now)?.label == "theirs")

        let current = try #require(leases.lease(platform: .ios, key: key, now: now))
        #expect(leases.remove(platform: .ios, key: key, ifStill: current, now: now))
        #expect(leases.lease(platform: .ios, key: key, now: now) == nil)
    }

    @Test("a phone, iPhone or iPad is never shut down, and nothing is sent to it")
    @MainActor
    func phonesStayRunning() async throws {
        #expect(SessionStop.phone("00000000-0000000000000001") != nil)
        #expect(SessionStop.phone("ZZ0000000001", isDefinedAVD: { _ in false }) != nil)
        #expect(SessionStop.phone("Offsider_E2E", isDefinedAVD: { _ in true }) == nil)
        #expect(SessionStop.phone(Self.simulator) == nil)
        let cleanup = try await SessionStop.cleanUp("00000000-0000000000000001", shutdown: true, releaseLease: false, leases: DeviceLeaseStore(root: try makePrivateLockRoot()))
        guard case .left(_, let why) = cleanup.shutdown else { Issue.record("a phone was shut down"); return }
        #expect(why.contains("never shuts down a phone"))
    }

    @Test("the JSON says what was done or left and lists what is still booted, its names marked untrusted")
    func json() throws {
        let booted = [DeviceSummary(id: Self.simulator, platform: .ios, state: "Booted", name: "iPhone 17", osVersion: "iOS 27.2", deviceType: "iPhone 17", kind: .simulator)]
        let cleanup = SessionCleanup(device: "emulator-5554", shutdown: .left(name: "Offsider_E2E", why: "Left Offsider_E2E running: this session did not boot it."), lease: .released(label: "review"))
        let extra = cleanup.jsonFields(booted: booted)
        let line = DeviceSessionRow.stoppedJSON([], extra: extra.fields, untrusted: extra.untrusted)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let shutdown = try #require(object["shutdown"] as? [String: Any])
        #expect(shutdown["state"] as? String == "left")
        #expect((object["lease"] as? [String: Any])?["state"] as? String == "released")
        let rows = try #require(object["booted"] as? [[String: Any]])
        #expect(rows.map { $0["id"] as? String } == [Self.simulator])
        #expect((object["untrusted"] as? [String])?.contains("booted[].name") == true)
        #expect(cleanup.lines(booted: booted).last == "Still booted: \(SessionCleanup.shown("iPhone 17")) (\(Self.simulator)).")
        #expect(SessionCleanup(device: "x", shutdown: .done(name: "Offsider_E2E")).lines(booted: []) == ["Shut down \(SessionCleanup.shown("Offsider_E2E")).", "Nothing is booted."])
    }

    @Test("an unreadable listing is never reported as nothing booted, and an unresolved device says no lease was released")
    func unreadState() throws {
        let cleanup = SessionCleanup(device: "emulator-5554", shutdown: .done(name: "Offsider_E2E"), lease: .unread(why: "Offsider could not tell which device emulator-5554 is, so no lease was released"))
        let lines = cleanup.lines(booted: nil)
        #expect(!lines.contains("Nothing is booted."))
        #expect(lines.last == "Offsider could not tell which device emulator-5554 is, so no lease was released.")
        let fields = cleanup.jsonFields(booted: nil).fields
        #expect(fields["booted"] == nil)
        #expect((fields["lease"] as? [String: Any])?["state"] as? String == "unread")
    }

    @Test("a device name that carries escapes or bidi controls reaches neither the text nor the JSON raw")
    func hostileNames() {
        let name = "Phone\u{1B}[2J\u{202E}evil"
        let booted = [DeviceSummary(id: Self.simulator, platform: .ios, state: "Booted", name: name, osVersion: nil, deviceType: nil, kind: .simulator)]
        let cleanup = SessionCleanup(device: "x", shutdown: .done(name: name))
        for line in cleanup.lines(booted: booted) {
            #expect(!line.contains("\u{1B}") && !line.contains("\u{202E}"), "\(line)")
        }
        let extra = cleanup.jsonFields(booted: booted)
        let json = DeviceSessionRow.stoppedJSON([], extra: extra.fields, untrusted: extra.untrusted)
        #expect(!json.contains("\u{1B}") && !json.contains("\u{202E}"), "\(json)")
    }
}
