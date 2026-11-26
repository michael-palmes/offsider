import Darwin
import Foundation
import OffsiderAndroid
import OffsiderCore

/// Which boot of a device is running now, and the record `offsider boot` leaves for the session that started it.
enum BootRecords {
    /// The emulator's process, or the simulator's `launchd_sim`; nil when neither can be read.
    @MainActor
    static func instance(platform: DevicePlatform, id: String, processes: ProcessTable = .live) -> ProcessIdentity? {
        switch platform {
        case .android:
            let booter = EmulatorBooter(host: .live(), log: AndroidBackend.logBridge(logger: OffsiderLogger()))
            return booter.bootedBy(serial: id).flatMap { processes.lookup($0.pid)?.identity }
        case .ios:
            return (try? HIDBroker.currentBootIdentity(simulatorUDID: id)).flatMap { processes.lookup($0.processIdentifier)?.identity }
        }
    }

    /// After `boot` started the device itself; a device it found running gets no record, so no session can shut it down at the end of a check.
    /// False when the boot could not be tied to this session, so `session stop --shutdown` will leave the device running.
    @MainActor
    @discardableResult
    static func noteBooted(platform: DevicePlatform, key: String, id: String, store: BootRecordStore = BootRecordStore(), now: Date = Date()) -> Bool {
        guard let instance = instance(platform: platform, id: id) else { return false }
        let owner = ProcessAncestry.owner(from: getppid(), in: .live)
        return (try? store.save(BootRecord(platform: platform, key: key, instance: instance, owner: owner, booted: now))) != nil
    }

    static func untiedNotice(_ name: String) -> Notice {
        .warning("Offsider could not tie this boot of \(name) to this session, so `session stop --shutdown` will leave it running.", try: "offsider shutdown \(name)")
    }
}
