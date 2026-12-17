import Darwin
import Foundation

/// A process's memory as the kernel counts it; readable for the user's own processes only.
public struct ProcessMemory: Equatable, Sendable {
    public let residentBytes: UInt64
    public let footprintBytes: UInt64

    public init(residentBytes: UInt64, footprintBytes: UInt64) {
        self.residentBytes = residentBytes
        self.footprintBytes = footprintBytes
    }

    /// Nil when the process has gone or belongs to another user.
    public static func of(_ pid: Int32) -> ProcessMemory? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { unsafe proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        return ProcessMemory(residentBytes: info.ri_resident_size, footprintBytes: info.ri_phys_footprint)
    }

    /// This user's live processes whose short name is `name`, each with its start time.
    public static func processes(named name: String, uid: uid_t = getuid()) -> [ProcessStamp] {
        let pidStride = Int32(MemoryLayout<pid_t>.stride)
        let needed = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(uid), nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed / pidStride) + 32)
        let bytes = unsafe proc_listpids(UInt32(PROC_UID_ONLY), UInt32(uid), &pids, Int32(pids.count) * pidStride)
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes / pidStride)).compactMap { pid in
            guard pid > 0 else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == uid else { return nil }
            let command = withUnsafeBytes(of: &info.pbi_comm) { raw in
                unsafe String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard command == name else { return nil }
            let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
            return ProcessStamp(pid: pid, startedAt: started)
        }
    }
}
