import Foundation

/// Lines past which a long-running device has slowed and a fresh boot clears it, from soak runs: a simulator's input ran 5 to 7 times slower once SimRenderServer held about 200 MB, and an emulator 2 to 10 times slower, or froze, once qemu's footprint passed about 4 times the guest's RAM.
public enum DeviceSlowdownRules {
    public typealias Verdict = DoctorRules.Verdict

    public static let renderServerLimitBytes: UInt64 = 200 * 1_048_576
    public static let simulatorUptimeLimit: TimeInterval = 6 * 3600
    public static let emulatorFootprintFactor: UInt64 = 3
    /// How far a render server's start may sit from its simulator's `launchd_sim` start: it starts first, a moment before.
    public static let renderServerStartWindow: ClosedRange<TimeInterval> = -60...5

    public static func rebootHint(_ id: String) -> String {
        "Reboot it: `offsider shutdown \(id)`, then `offsider boot \(id)`."
    }

    // MARK: Simulator

    /// `renderServerBytes` is SimRenderServer's resident memory, nil when it could not be read or matched to this simulator.
    public static func simulator(renderServerBytes: UInt64?, uptime: TimeInterval?, udid: String) -> Verdict {
        if let renderServerBytes, renderServerBytes >= renderServerLimitBytes {
            return (.warn, "SimRenderServer holds \(size(renderServerBytes)); input slows past \(size(renderServerLimitBytes))", rebootHint(udid))
        }
        if let uptime, uptime >= simulatorUptimeLimit {
            return (.warn, "Up \(DoctorRules.formatUptime(uptime)), past \(DoctorRules.formatUptime(simulatorUptimeLimit)); long boots slow input", rebootHint(udid))
        }
        let memory = renderServerBytes.map { "SimRenderServer \(size($0))" } ?? "SimRenderServer's memory could not be read"
        guard let uptime else { return (.pass, memory, nil) }
        return (.pass, "\(memory), up \(DoctorRules.formatUptime(uptime))", nil)
    }

    /// The render server serving `simulator`'s `launchd_sim`: started within `renderServerStartWindow` of it and closer to it than to any other `launchd_sim`; nil when none, or two, fit equally.
    public static func renderServer(for simulator: ProcessStamp, launchdSims: [ProcessStamp], renderServers: [ProcessStamp]) -> Int32? {
        func gap(_ server: Date, _ start: Date) -> TimeInterval? {
            let offset = server.timeIntervalSince(start)
            return renderServerStartWindow.contains(offset) ? abs(offset) : nil
        }
        let fits = renderServers.compactMap { server -> (pid: Int32, gap: TimeInterval)? in
            guard let mine = gap(server.startedAt, simulator.startedAt) else { return nil }
            let closerToAnother = launchdSims.contains { other in
                other.pid != simulator.pid && (gap(server.startedAt, other.startedAt).map { $0 < mine } ?? false)
            }
            return closerToAnother ? nil : (server.pid, mine)
        }.sorted { $0.gap < $1.gap }
        guard let best = fits.first else { return nil }
        if fits.count > 1, fits[1].gap == best.gap { return nil }
        return best.pid
    }

    // MARK: Emulator

    /// `footprintBytes` is qemu's `phys_footprint` on the Mac; `memTotalKB` the guest's `MemTotal`.
    public static func emulator(footprintBytes: UInt64?, memTotalKB: Int?, deviceID: String, isPhysical: Bool) -> Verdict {
        guard !isPhysical else { return (.skip, "applies to emulators only", nil) }
        guard let footprintBytes else { return (.skip, "could not read the emulator's memory on the Mac", nil) }
        guard let memTotalKB, memTotalKB > 0 else { return (.skip, "could not read MemTotal", nil) }
        let ram = UInt64(memTotalKB) * 1024
        let limit = ram * emulatorFootprintFactor
        guard footprintBytes >= limit else {
            return (.pass, "The emulator holds \(size(footprintBytes)) on the Mac; it slows past \(size(limit))", nil)
        }
        return (
            .warn,
            "The emulator holds \(size(footprintBytes)) on the Mac, over \(emulatorFootprintFactor) times its \(size(ram)) of RAM; it slows and can freeze from here",
            "Restart it: `offsider shutdown \(deviceID)`, then `offsider boot \(deviceID)`."
        )
    }

    // MARK: Sizes

    /// `48 MB` below a gigabyte, else `17.4 GB`, in binary units as `MemTotal` counts them.
    public static func size(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes < 1024 { return "\(Int(megabytes.rounded())) MB" }
        return unsafe String(format: "%.1f GB", megabytes / 1024)
    }
}
