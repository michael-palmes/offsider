import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Reboot once, then doctor")
final class RebootAdviceTests {
    static let udid = "00000000-0000-4000-8000-0000000000B2"
    static let firstBoot = SimulatorBootStamp(pid: 4100, startSeconds: 1_800_000_000, startMicroseconds: 250)
    static let secondBoot = SimulatorBootStamp(pid: 5200, startSeconds: 1_800_000_900, startMicroseconds: 10)
    static let hinted = Date(timeIntervalSince1970: 1_800_000_600)

    let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("offsider-reboot-hint-test-\(UUID().uuidString)")

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    final class Clock: @unchecked Sendable {
        var now = RebootAdviceTests.hinted
        var boot: SimulatorBootStamp? = RebootAdviceTests.firstBoot
    }

    func hint(_ clock: Clock) -> SimulatorRebootHint {
        SimulatorRebootHint(root: root, now: { clock.now }, currentBoot: { _ in clock.boot })
    }

    // MARK: Deciding

    @Test("with no hint yet, or on the boot the hint was given on, the advice is one reboot")
    func firstFailureRebootsOnce() {
        let record = RebootHintRecord(boot: Self.firstBoot, hintedAt: Self.hinted)
        #expect(RebootAdvice.decide(record: nil, current: Self.firstBoot, now: Self.hinted) == .rebootOnce)
        #expect(RebootAdvice.decide(record: record, current: Self.firstBoot, now: Self.hinted.addingTimeInterval(600)) == .rebootOnce)
    }

    @Test("a failure on a later boot within the hour means the reboot did not help")
    func laterBootMeansRebootDidNotHelp() {
        let record = RebootHintRecord(boot: Self.firstBoot, hintedAt: Self.hinted)
        #expect(RebootAdvice.decide(record: record, current: Self.secondBoot, now: Self.hinted.addingTimeInterval(900)) == .rebootDidNotHelp)
    }

    @Test("an old hint, or a boot that cannot be read, never claims a reboot failed")
    func staleOrUnknownIsFirst() {
        let record = RebootHintRecord(boot: Self.firstBoot, hintedAt: Self.hinted)
        #expect(RebootAdvice.decide(record: record, current: Self.secondBoot, now: Self.hinted.addingTimeInterval(RebootHintRecord.lifetime)) == .rebootOnce)
        #expect(RebootAdvice.decide(record: record, current: nil, now: Self.hinted) == .rebootOnce)
    }

    @Test("the record survives a round trip and rejects junk")
    func recordRoundTrip() {
        let record = RebootHintRecord(boot: Self.firstBoot, hintedAt: Self.hinted)
        #expect(RebootHintRecord.parse(record.fileContents) == record)
        #expect(RebootHintRecord.parse("boot=0 1 2\nhinted=5\n") == nil)
        #expect(RebootHintRecord.parse("boot=1 2\nhinted=5\n") == nil)
        #expect(RebootHintRecord.parse("") == nil)
        #expect(RebootHintRecord.fileName(udid: "../\(Self.udid)", kind: .testManager) == "ios-___\(Self.udid)-testmanagerd.ini")
        #expect(RebootHintRecord.fileName(udid: Self.udid, kind: .emptyTree) == "ios-\(Self.udid)-tree.ini")
    }

    // MARK: Wording

    @Test("the first hint says to reboot once, with both commands, then doctor")
    func firstHintWording() {
        let step = RebootAdvice.rebootOnce.step(udid: Self.udid)
        #expect(step.contains("once"))
        #expect(step.contains("`offsider shutdown \(Self.udid)`, then `offsider boot \(Self.udid)`"))
        #expect(step.contains("If it fails again after that, run `offsider doctor --device \(Self.udid)`"))
    }

    @Test("the second hint names doctor and never asks for another reboot")
    func secondHintWording() {
        let step = RebootAdvice.rebootDidNotHelp.step(udid: Self.udid)
        #expect(step.contains("`offsider doctor --device \(Self.udid)`"))
        #expect(!step.contains("offsider shutdown"))
        #expect(step.contains("another reboot will not fix it"))
    }

    @Test("all three reboot hints say once, then doctor", arguments: [RebootAdvice.rebootOnce, .rebootDidNotHelp])
    func threeHintsAgree(advice: RebootAdvice) {
        let app = SimLaunchctl.App(bundleID: "com.mpalmes.offsider.playground", pid: 4242)
        let texts = [
            DoctorRules.emptyTreeHint(app, udid: Self.udid, advice: advice),
            DoctorRules.testManagerDisconnected(udid: Self.udid, advice: advice),
            advice.step(udid: Self.udid),
        ]
        for text in texts {
            switch advice {
            case .rebootOnce:
                #expect(text.contains("reboot the simulator once") || text.contains("Reboot the simulator once"), "\(text)")
                #expect(text.contains("`offsider shutdown \(Self.udid)`, then `offsider boot \(Self.udid)`"), "\(text)")
            case .rebootDidNotHelp:
                #expect(text.contains("another reboot will not fix it"), "\(text)")
                #expect(!text.contains("offsider shutdown"), "\(text)")
            }
        }
    }

    // MARK: The stored hint

    @Test("the first failure is told to reboot once and recorded; a failure after the reboot points at doctor")
    func firstThenSecondFailure() throws {
        let clock = Clock()
        let first = hint(clock).error("Offsider could not restore accessibility automation.", udid: Self.udid, reason: .treeReadFailed, unattended: false)
        #expect(first.reason == .treeReadFailed)
        #expect(first.userFacingDescription.contains("Reboot the simulator once"))
        #expect(first.ask == nil)
        #expect(hint(clock).read(Self.udid, kind: .testManager) == RebootHintRecord(boot: Self.firstBoot, hintedAt: Self.hinted))

        clock.now = Self.hinted.addingTimeInterval(120)
        #expect(hint(clock).error("Again.", udid: Self.udid, reason: .treeReadFailed, unattended: false).userFacingDescription.contains("Reboot the simulator once"))

        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(900)
        let second = hint(clock).error("Offsider could not restore accessibility automation.", udid: Self.udid, reason: .treeReadFailed, unattended: false)
        #expect(second.reason == .treeReadFailed)
        #expect(second.hint == "offsider doctor --device \(Self.udid)")
        #expect(second.userFacingDescription.contains("another reboot will not fix it"))
        #expect(hint(clock).read(Self.udid, kind: .testManager)?.boot == Self.firstBoot)
    }

    @Test("unattended, a failure the reboot did not fix waits for a person with the doctor step in ask")
    func unattendedSecondFailureNeedsPerson() throws {
        let clock = Clock()
        _ = hint(clock).error("Failed.", udid: Self.udid, reason: .treeReadFailed, unattended: true)
        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(300)
        let error = hint(clock).error("Failed.", udid: Self.udid, reason: .treeReadFailed, unattended: true)
        #expect(error.reason == .personRequired)
        #expect(try #require(error.ask).contains("offsider doctor --device \(Self.udid)"))
        #expect(try #require(error.ask).hasPrefix("Can you"))
    }

    @Test("unattended, the first failure is still the agent's to reboot")
    func unattendedFirstFailureStaysWithAgent() {
        let error = hint(Clock()).error("Failed.", udid: Self.udid, reason: .treeReadFailed, unattended: true)
        #expect(error.reason == .treeReadFailed)
        #expect(error.ask == nil)
    }

    @Test("doctor's peek never records a hint")
    func peekDoesNotRecord() {
        let clock = Clock()
        for kind in RebootHintKind.allCases {
            #expect(hint(clock).peek(udid: Self.udid, kind: kind) == .rebootOnce)
            #expect(hint(clock).read(Self.udid, kind: kind) == nil)
        }
    }

    @Test("a tree read after a testmanagerd hint means a failure on a later boot starts from one reboot again")
    func treeReadForgetsTestManagerHint() {
        let clock = Clock()
        _ = hint(clock).advice(udid: Self.udid, kind: .testManager)
        hint(clock).forget(udid: Self.udid, kind: .testManager)
        #expect(hint(clock).read(Self.udid, kind: .testManager) == nil)
        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(600)
        #expect(hint(clock).advice(udid: Self.udid, kind: .testManager) == .rebootOnce)
        hint(clock).forget(udid: Self.udid, kind: .testManager)
        hint(clock).forget(udid: Self.udid, kind: .testManager)
    }

    @Test("a tree read clears a testmanagerd hint, and an empty-tree hint only on the boot it was given on")
    func treeReadClearsByKindAndBoot() {
        let clock = Clock()
        _ = hint(clock).advice(udid: Self.udid, kind: .testManager)
        _ = hint(clock).advice(udid: Self.udid, kind: .emptyTree)
        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(300)
        hint(clock).treeRead(udid: Self.udid)
        #expect(hint(clock).read(Self.udid, kind: .testManager) == nil)
        #expect(hint(clock).read(Self.udid, kind: .emptyTree) != nil)

        clock.boot = Self.firstBoot
        hint(clock).treeRead(udid: Self.udid)
        #expect(hint(clock).read(Self.udid, kind: .emptyTree) == nil)
    }

    @Test("doctor never answers a reboot that did not help with 'run doctor'")
    func doctorHintNeverPointsAtItself() throws {
        let app = SimLaunchctl.App(bundleID: "com.mpalmes.offsider.playground", pid: 4242)
        let verdict = DoctorRules.accessibility(.emptyWithApp(app), udid: Self.udid, advice: .rebootDidNotHelp)
        let hint = try #require(verdict.hint)
        #expect(!hint.contains("offsider doctor"))
        #expect(!hint.contains("offsider shutdown"))
        #expect(hint.contains("another reboot will not fix it"))
        #expect(DoctorRules.accessibility(.emptyWithApp(app), udid: Self.udid, advice: .rebootOnce).hint == DoctorRules.emptyTreeHint(app, udid: Self.udid, advice: .rebootOnce))
    }

    @Test("an empty tree and a lost testmanagerd keep their own hints, so clearing one never resets the other")
    func kindsAreSeparate() {
        let clock = Clock()
        _ = hint(clock).advice(udid: Self.udid, kind: .emptyTree)
        hint(clock).forget(udid: Self.udid, kind: .testManager)
        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(600)
        #expect(hint(clock).advice(udid: Self.udid, kind: .emptyTree) == .rebootDidNotHelp)
        #expect(hint(clock).advice(udid: Self.udid, kind: .testManager) == .rebootOnce)
    }

    @Test("a testmanagerd restart that fails tells the agent to reboot once, then names doctor on the next boot")
    func failedRestartGivesRebootHint() async throws {
        let clock = Clock()
        var dependencies = AccessibilityRecoveryDependencies(runProcess: { _, _, _ in 1 }, wait: { _ in })
        dependencies.rebootHint = hint(clock)
        let first = await #expect(throws: CLIError.self) {
            try await AccessibilityFetcher.recoverTestManagerDaemon(simulatorUDID: Self.udid, dependencies: dependencies)
        }
        #expect(first?.reason == .treeReadFailed)
        #expect(first?.userFacingDescription.contains("Reboot the simulator once: `offsider shutdown \(Self.udid)`, then `offsider boot \(Self.udid)`") == true)

        clock.boot = Self.secondBoot
        clock.now = Self.hinted.addingTimeInterval(300)
        let second = await #expect(throws: CLIError.self) {
            try await AccessibilityFetcher.recoverTestManagerDaemon(simulatorUDID: Self.udid, dependencies: dependencies)
        }
        #expect(second?.userFacingDescription.contains("another reboot will not fix it") == true)
        #expect(second?.hint == "offsider doctor --device \(Self.udid)")
    }
}
