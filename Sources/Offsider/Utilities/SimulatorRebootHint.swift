import Darwin
import Foundation
import OffsiderCore

/// Reboot once, then doctor: remembers, per simulator and kind of failure, the boot the first reboot hint was given on.
struct SimulatorRebootHint {
    var root: String = OffsiderPrivateDirectory.root
    var now: () -> Date = Date.init
    var currentBoot: (String) -> SimulatorBootStamp? = { udid in
        (try? HIDBroker.currentBootIdentity(simulatorUDID: udid)).map(Self.stamp)
    }

    static func stamp(_ identity: HIDBrokerBootIdentity) -> SimulatorBootStamp {
        SimulatorBootStamp(pid: identity.processIdentifier, startSeconds: Int(identity.startSeconds), startMicroseconds: Int(identity.startMicroseconds))
    }

    private var directory: String { (root as NSString).appendingPathComponent(OffsiderPrivateDirectory.rebootsDirectoryName) }

    /// Decides once per failure, storing a first hint so a failure on a later boot reads as one the reboot did not fix.
    func advice(udid: String, kind: RebootHintKind) -> RebootAdvice {
        let record = read(udid, kind: kind)
        let current = currentBoot(udid)
        let time = now()
        if RebootAdvice.shouldRecord(record: record, current: current, now: time), let current {
            try? write(RebootHintRecord(boot: current, hintedAt: time), udid: udid, kind: kind)
        }
        return RebootAdvice.decide(record: record, current: current, now: time)
    }

    /// The advice without recording a hint, for doctor, which reports and never counts as a failure.
    func peek(udid: String, kind: RebootHintKind) -> RebootAdvice {
        peek(udid: udid, kind: kind, boot: currentBoot(udid))
    }

    func peek(udid: String, kind: RebootHintKind, boot: SimulatorBootStamp?) -> RebootAdvice {
        RebootAdvice.decide(record: read(udid, kind: kind), current: boot, now: now())
    }

    /// The failure is over, whichever way it ended, so a later one starts from one reboot again.
    func forget(udid: String, kind: RebootHintKind) {
        OffsiderPrivateDirectory.removeFile(named: RebootHintRecord.fileName(udid: udid, kind: kind), in: directory)
    }

    /// A tree with elements: testmanagerd answers, and an empty tree hinted on this same boot was fixed without a reboot.
    func treeRead(udid: String) {
        forget(udid: udid, kind: .testManager)
        guard let record = read(udid, kind: .emptyTree), record.boot == currentBoot(udid) else { return }
        forget(udid: udid, kind: .emptyTree)
    }

    /// A testmanagerd restart that failed: the step to take after `message`; under `OFFSIDER_UNATTENDED` one a reboot did not fix waits for a person.
    func error(_ message: String, udid: String, reason: FailureReason, unattended: Bool = Unattended.isOn) -> CLIError {
        let advice = advice(udid: udid, kind: .testManager)
        let description = "\(message) \(advice.step(udid: udid))"
        let doctor = RebootAdvice.doctorCommand(udid)
        switch advice {
        case .rebootDidNotHelp where unattended:
            return CLIError(errorDescription: description, reason: .personRequired, hint: doctor, ask: RebootAdvice.personAsk(udid: udid))
        case .rebootDidNotHelp:
            return CLIError(errorDescription: description, reason: reason, hint: doctor)
        case .rebootOnce:
            return CLIError(errorDescription: description, reason: reason, hint: "offsider shutdown \(udid)")
        }
    }

    func read(_ udid: String, kind: RebootHintKind) -> RebootHintRecord? {
        guard let data = try? OffsiderPrivateDirectory.readOwnedFile(named: RebootHintRecord.fileName(udid: udid, kind: kind), in: directory, maxBytes: 1024) else { return nil }
        return RebootHintRecord.parse(String(decoding: data, as: UTF8.self))
    }

    func write(_ record: RebootHintRecord, udid: String, kind: RebootHintKind) throws {
        let directory = try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.rebootsDirectoryName, root: root)
        try OffsiderPrivateDirectory.writeAtomically(Data(record.fileContents.utf8), named: RebootHintRecord.fileName(udid: udid, kind: kind), in: directory)
    }
}
