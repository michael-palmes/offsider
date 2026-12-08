import Foundation
import Testing
import OffsiderCore

@Suite("Device slowdown rules")
struct DeviceSlowdownRulesTests {
    static let udid = "00000000-0000-4000-8000-0000000000A1"
    static let megabyte: UInt64 = 1_048_576
    static let gigabyte: UInt64 = 1_073_741_824
    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    static func stamp(_ pid: Int32, _ offset: TimeInterval) -> ProcessStamp {
        ProcessStamp(pid: pid, startedAt: base.addingTimeInterval(offset))
    }

    // MARK: Simulator

    @Test("a fresh simulator passes and reports SimRenderServer's memory and uptime")
    func freshSimulatorPasses() {
        let verdict = DeviceSlowdownRules.simulator(renderServerBytes: 48 * Self.megabyte, uptime: 2 * 3600, udid: Self.udid)
        #expect(verdict.status == .pass)
        #expect(verdict.detail == "SimRenderServer 48 MB, up 2 h")
        #expect(verdict.hint == nil)
    }

    @Test("SimRenderServer at 200 MB or more warns, naming shutdown then boot for that simulator", arguments: [200, 795])
    func renderServerPastLineWarns(megabytes: UInt64) throws {
        let verdict = DeviceSlowdownRules.simulator(renderServerBytes: megabytes * Self.megabyte, uptime: 600, udid: Self.udid)
        #expect(verdict.status == .warn)
        #expect(verdict.detail.contains("SimRenderServer holds \(megabytes) MB"))
        let hint = try #require(verdict.hint)
        #expect(hint.contains("`offsider shutdown \(Self.udid)`, then `offsider boot \(Self.udid)`"))
        #expect(!hint.contains("\n"))
    }

    @Test("just under the line still passes")
    func justUnderLinePasses() {
        #expect(DeviceSlowdownRules.simulator(renderServerBytes: 199 * Self.megabyte, uptime: 600, udid: Self.udid).status == .pass)
    }

    @Test("a simulator up 6 hours warns even when its render server's memory could not be read")
    func longUptimeWarns() throws {
        let verdict = DeviceSlowdownRules.simulator(renderServerBytes: nil, uptime: 6 * 3600 + 120, udid: Self.udid)
        #expect(verdict.status == .warn)
        #expect(verdict.detail.hasPrefix("Up 6 h 2 min"))
        #expect(try #require(verdict.hint).contains("offsider boot \(Self.udid)"))
        #expect(DeviceSlowdownRules.simulator(renderServerBytes: nil, uptime: 5 * 3600, udid: Self.udid).status == .pass)
    }

    @Test("an unread render server is said plainly, never guessed")
    func unreadRenderServer() {
        let verdict = DeviceSlowdownRules.simulator(renderServerBytes: nil, uptime: 60, udid: Self.udid)
        #expect(verdict.status == .pass)
        #expect(verdict.detail.contains("could not be read"))
    }

    // MARK: Pairing a render server with its simulator

    @Test("the render server started just before this simulator's launchd_sim is its own")
    func pairsByStartTime() {
        let mine = Self.stamp(200, 0)
        let other = Self.stamp(100, -3600)
        let servers = [Self.stamp(99, -3600.4), Self.stamp(199, -0.3)]
        #expect(DeviceSlowdownRules.renderServer(for: mine, launchdSims: [other, mine], renderServers: servers) == 199)
        #expect(DeviceSlowdownRules.renderServer(for: other, launchdSims: [other, mine], renderServers: servers) == 99)
    }

    @Test("a render server closer to another simulator's start is never taken")
    func closerToAnotherIsNotMine() {
        let mine = Self.stamp(200, 0)
        let other = Self.stamp(210, 20)
        let servers = [Self.stamp(209, 19.5)]
        #expect(DeviceSlowdownRules.renderServer(for: mine, launchdSims: [mine, other], renderServers: servers) == nil)
    }

    @Test("no render server in the window, or two at the same distance, matches nothing")
    func noOrAmbiguousMatch() {
        let mine = Self.stamp(200, 0)
        #expect(DeviceSlowdownRules.renderServer(for: mine, launchdSims: [mine], renderServers: [Self.stamp(150, -120), Self.stamp(250, 30)]) == nil)
        #expect(DeviceSlowdownRules.renderServer(for: mine, launchdSims: [mine], renderServers: [Self.stamp(198, -1), Self.stamp(201, 1)]) == nil)
        #expect(DeviceSlowdownRules.renderServer(for: mine, launchdSims: [mine], renderServers: []) == nil)
    }

    // MARK: Emulator

    @Test("an emulator under three times its RAM passes and says where it slows")
    func emulatorUnderLinePasses() {
        let verdict = DeviceSlowdownRules.emulator(footprintBytes: 8 * Self.gigabyte, memTotalKB: 6 * 1_048_576, deviceID: "Offsider_E2E", isPhysical: false)
        #expect(verdict.status == .pass)
        #expect(verdict.detail == "The emulator holds 8.0 GB on the Mac; it slows past 18.0 GB")
    }

    @Test("an emulator at three times its RAM or more warns, naming shutdown then boot for its AVD", arguments: [18, 24, 72])
    func emulatorPastLineWarns(gigabytes: UInt64) throws {
        let verdict = DeviceSlowdownRules.emulator(footprintBytes: gigabytes * Self.gigabyte, memTotalKB: 6 * 1_048_576, deviceID: "Offsider_E2E", isPhysical: false)
        #expect(verdict.status == .warn)
        #expect(verdict.detail.contains("over 3 times its 6.0 GB of RAM"))
        #expect(try #require(verdict.hint) == "Restart it: `offsider shutdown Offsider_E2E`, then `offsider boot Offsider_E2E`.")
    }

    @Test("a phone, or an emulator whose memory or RAM could not be read, skips the check")
    func emulatorSkips() {
        #expect(DeviceSlowdownRules.emulator(footprintBytes: 99 * Self.gigabyte, memTotalKB: 6 * 1_048_576, deviceID: "<serial>", isPhysical: true).status == .skip)
        #expect(DeviceSlowdownRules.emulator(footprintBytes: nil, memTotalKB: 6 * 1_048_576, deviceID: "Offsider_E2E", isPhysical: false).status == .skip)
        #expect(DeviceSlowdownRules.emulator(footprintBytes: 30 * Self.gigabyte, memTotalKB: nil, deviceID: "Offsider_E2E", isPhysical: false).status == .skip)
    }

    @Test("the Android device checks warn on a swollen emulator and skip the check on a phone")
    func androidDeviceChecks() {
        var facts = AndroidDeviceFacts(id: "emulator-5556", serial: "emulator-5556", avdName: "Offsider_E2E", state: .booted)
        facts.awake = AwakeReading(
            screen: .on, lockScreen: .hidden, credential: "none", stayAwake: [], charging: [],
            screenTimeoutMilliseconds: 60_000, userUnlocked: true, memTotalKB: 6_149_664
        )
        facts.emulatorFootprintBytes = 29 * Self.gigabyte
        let check = AndroidDoctorRules.deviceChecks(facts, hostBlocker: nil).first { $0.id == .androidDeviceHostMemory }
        #expect(check?.status == .warn)
        #expect(check?.hint?.contains("offsider shutdown Offsider_E2E") == true)

        facts.isPhysical = true
        #expect(AndroidDoctorRules.deviceChecks(facts, hostBlocker: nil).first { $0.id == .androidDeviceHostMemory }?.status == .skip)
    }

    // MARK: Process memory

    @Test("this process's own memory and its name in the process list read back")
    func readsOwnProcess() throws {
        let memory = try #require(ProcessMemory.of(getpid()))
        #expect(memory.residentBytes > 0)
        #expect(memory.footprintBytes > 0)
        #expect(ProcessMemory.of(-1) == nil)
        var info = proc_bsdinfo()
        _ = proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        let name = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #expect(ProcessMemory.processes(named: name).contains { $0.pid == getpid() })
    }
}
