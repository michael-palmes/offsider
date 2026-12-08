import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

@Suite("lease renewal under OFFSIDER_LEASE")
struct LeaseRenewalTests {
    static let avd = (platform: DevicePlatform.android, key: "Offsider_E2E")
    static let simulator = (platform: DevicePlatform.ios, key: "00000000-0000-4000-8000-000000000001")
    static let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func set(_ label: String, on target: (platform: DevicePlatform, key: String) = avd, store: DeviceLeaseStore, minutes: Int) throws {
        _ = try LeaseCommand.perform(.set, target: target, label: label, minutes: minutes, force: false, json: true, store: store, now: now, pid: 77)
    }

    @Test("a lease with under an hour left is renewed by the TTL it was set with; its start and setter stay")
    func renewsByItsTTL() throws {
        let store = DeviceLeaseStore(root: try makePrivateLockRoot())
        try Self.set("soak", store: store, minutes: 120)
        let early = Self.now.addingTimeInterval(50 * 60)
        #expect(store.renew(label: "soak", now: early).isEmpty)
        #expect(store.lease(platform: .android, key: Self.avd.key, now: early)?.expires == Self.now.addingTimeInterval(120 * 60))

        let late = Self.now.addingTimeInterval(70 * 60)
        let renewed = store.renew(label: "soak", now: late)
        #expect(renewed.map(\.key) == [Self.avd.key])
        let lease = try #require(store.lease(platform: .android, key: Self.avd.key, now: late))
        #expect(lease.expires == late.addingTimeInterval(120 * 60))
        #expect(lease.created == Self.now)
        #expect(lease.pid == 77)
        #expect(lease.minutes == 120)
    }

    @Test("only the named label's leases renew, and a lapsed lease is never brought back")
    func onlyItsOwnLabel() throws {
        let store = DeviceLeaseStore(root: try makePrivateLockRoot())
        try Self.set("soak", store: store, minutes: 60)
        try Self.set("other", on: Self.simulator, store: store, minutes: 60)
        let late = Self.now.addingTimeInterval(50 * 60)
        #expect(store.renew(label: "soak", now: late).map(\.key) == [Self.avd.key])
        #expect(store.lease(platform: .ios, key: Self.simulator.key, now: late)?.expires == Self.now.addingTimeInterval(3600))

        let lapsed = Self.now.addingTimeInterval(5 * 3600)
        #expect(store.renew(label: "other", now: lapsed).isEmpty)
        #expect(store.lease(platform: .ios, key: Self.simulator.key, now: lapsed) == nil)
    }

    @Test("a short lease renews in its last half, not on every command")
    func shortLease() throws {
        let store = DeviceLeaseStore(root: try makePrivateLockRoot())
        try Self.set("soak", store: store, minutes: 30)
        #expect(store.renew(label: "soak", now: Self.now.addingTimeInterval(10 * 60)).isEmpty)
        let late = Self.now.addingTimeInterval(20 * 60)
        #expect(store.renew(label: "soak", now: late).first?.lease.expires == late.addingTimeInterval(30 * 60))
    }

    @Test("a lease file written before the TTL was recorded renews by the 240 minute default")
    func olderFile() throws {
        let lease = try #require(DeviceLease.parse("label=soak\ncreated=1790000000\nexpires=1790003600\npid=9\n"))
        #expect(lease.minutes == nil)
        #expect(lease.renewed(now: Self.now).expires == Self.now.addingTimeInterval(240 * 60))
        #expect(DeviceLease.parse(DeviceLease(label: "soak", created: Self.now, expires: Self.now, pid: 1, minutes: 90).fileContents)?.minutes == 90)
        #expect(DeviceLease.parse("label=soak\ncreated=1\nexpires=2\nttl=99999\n")?.minutes == nil)
    }

    @Test("a routed command under the label renews once and says so in one note; with no label it touches nothing")
    @MainActor
    func commandRenews() throws {
        let store = DeviceLeaseStore(root: try makePrivateLockRoot())
        try Self.set("soak", store: store, minutes: 120)
        let late = Self.now.addingTimeInterval(100 * 60)

        let unlabelled = CommandScope(claims: DeviceClaims())
        unlabelled.leaseStore = store
        unlabelled.sessionLabel = { nil }
        unlabelled.renewLeases(now: late)
        #expect(store.lease(platform: .android, key: Self.avd.key, now: late)?.expires == Self.now.addingTimeInterval(120 * 60))

        let capture = ConsoleCapture()
        let scope = CommandScope(claims: DeviceClaims())
        scope.leaseStore = store
        scope.sessionLabel = { "soak" }
        Console.$current.withValue(capture.console(out: .agent, err: .agent)) {
            scope.renewLeases(now: late)
            scope.renewLeases(now: late.addingTimeInterval(119 * 60))
        }
        #expect(store.lease(platform: .android, key: Self.avd.key, now: late)?.expires == late.addingTimeInterval(120 * 60))
        #expect(capture.err.components(separatedBy: "Renewed the lease 'soak' on Offsider_E2E").count == 2)
    }
}
