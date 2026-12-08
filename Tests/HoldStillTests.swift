import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// `wait --id` and selector taps wait for a target to hold still, as a page sliding in can be found before it stops.
@Suite("Hold still")
@MainActor
struct HoldStillTests {
    static let device = DeviceID(rawValue: "fake-device", platform: .android)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func go(x: Double) -> UINode {
        FakeUI.node(.button, id: "go", label: "Go", frame: FakeUI.frame(x, 600, 44, 44))
    }

    static func screen(goX: Double?) -> UITree {
        FakeUI.tree([FakeUI.node(.text, label: "Title", frame: FakeUI.frame(0, 0, 100, 20))] + (goX.map { [go(x: $0)] } ?? []))
    }

    /// Scripted reads on a fake clock that only moves when the loop sleeps.
    final class Script {
        var now: TimeInterval = 0
        var reads = 0
        var trees: [UITree] = []
        var sleeps: [TimeInterval] = []

        var sources: WaitSources {
            WaitSources(
                tree: { [self] in
                    defer { reads += 1 }
                    return trees[min(reads, trees.count - 1)]
                },
                fingerprint: { throw CLIError(errorDescription: "no screen") },
                sleep: { [self] duration in
                    let seconds = TransitionGuard.seconds(duration)
                    sleeps.append(seconds)
                    now += seconds
                },
                now: { [self] in now }
            )
        }
    }

    static func probe(_ tree: UITree) -> ElementProbe {
        tree.roots.flatMap { $0.flattened() }.first { $0.id == "go" }.map { .present($0) } ?? .absent(reason: ElementProbe.notFound)
    }

    static func wait(_ xs: [Double?], timeout: TimeInterval = 5, holdsStill: Bool = true) async throws -> (outcome: WaitOutcome, script: Script) {
        let script = Script()
        script.trees = xs.map(screen(goX:))
        let outcome = try await WaitLoop.run(.element(probe: probe, gone: false, holdsStill: holdsStill), timeout: timeout, interval: 0.25, sources: script.sources)
        return (outcome, script)
    }

    // MARK: wait --id

    @Test("a wait whose element is still sliding in is met only once two reads agree on where it is")
    func slidingElementWaits() async throws {
        let (outcome, script) = try await Self.wait([-30, 60, 150, 150])

        #expect(outcome.met)
        #expect(outcome.match?.frame?.x == 150, "the frame it came to rest at, not one on the way")
        #expect(script.reads == 4)
    }

    @Test("an element already at rest costs one more read 100 ms after the first")
    func stillElementCostsOneRead() async throws {
        let (outcome, script) = try await Self.wait([150])

        #expect(outcome.met)
        #expect(script.reads == 2)
        #expect(script.sleeps == [WaitLoop.stillGap])
    }

    @Test("a bar that keeps filling, or centred text that keeps changing width, holds still: only a slide moves its origin and centre together")
    func growingElementIsStill() async throws {
        let script = Script()
        script.trees = (0..<20).map { step in
            FakeUI.tree([FakeUI.node(.other, id: "go", frame: FakeUI.frame(20, 600, 100 + Double(step * 10), 8))])
        }
        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false, holdsStill: true), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(script.reads == 2)

        #expect(WaitLoop.heldStill(FakeUI.frame(100, 600, 50, 20), FakeUI.frame(90, 600, 70, 20)), "centred text that grew")
        #expect(WaitLoop.heldStill(FakeUI.frame(100, 600, 50, 20), FakeUI.frame(80, 600, 70, 20)), "right-aligned text that grew")
        #expect(!WaitLoop.heldStill(FakeUI.frame(100, 600, 50, 20), FakeUI.frame(110, 600, 50, 20)), "a slide")
    }

    @Test("an element that never stops moving times out saying so, and the failure names --no-settle")
    func neverStillTimesOut() async throws {
        let (outcome, script) = try await Self.wait((0..<40).map { Double($0 * 10) }, timeout: 1)

        #expect(!outcome.met)
        #expect(!script.sleeps.contains(0), "a sleep that rounds to nothing reads again at once")
        #expect(outcome.reason == WaitLoop.stillMoving)
        let line = try Wait.parse(["--id", "go", "--timeout", "1", "--device", "emulator-5554"]).failureLine(outcome)
        #expect(line.contains("--no-settle"), "\(line)")

        let json = JSONEnvelope.stamp(WaitReport(outcome, failure: line).jsonLine()).text
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let error = try #require(object["error"] as? [String: Any])
        #expect(object["ok"] as? Bool == false)
        #expect(error["reason"] as? String == "condition_not_met")
        #expect((error["message"] as? String)?.contains("--no-settle") == true, "\(json)")
    }

    @Test("--timeout 0 still answers on its one read, and --no-settle takes the first read that finds it")
    func oneReadWhenNoTimeOrOptedOut() async throws {
        let immediate = try await Self.wait([-30, 60], timeout: 0)
        #expect(immediate.outcome.met && immediate.script.reads == 1)

        let optedOut = try await Self.wait([-30, 60], holdsStill: false)
        #expect(optedOut.outcome.met && optedOut.script.reads == 1)
        #expect(optedOut.outcome.match?.frame?.x == -30)
    }

    @Test("wait --no-settle drops the hold, and only a selector wait for an element to show takes it")
    func noSettleFlag() throws {
        let held = try Wait.parse(["--id", "go", "--device", "emulator-5554"])
        let opted = try Wait.parse(["--id", "go", "--no-settle", "--device", "emulator-5554"])
        guard case .element(_, _, _, _, let holds) = held.condition, case .element(_, _, _, _, let optedHolds) = opted.condition else {
            Issue.record("not an element wait")
            return
        }
        #expect(holds && !optedHolds)
        #expect(throws: (any Error).self) { try Wait.parse(["--id", "go", "--gone", "--no-settle", "--device", "emulator-5554"]) }
        #expect(throws: (any Error).self) { try Wait.parse(["--settled", "--no-settle", "--device", "emulator-5554"]) }
    }

    @Test("--no-settle and --screenshot-on-fail go together on wait and on tap --verify")
    func noSettleWithFailureScreenshot() throws {
        let wait = try Wait.parse(["--id", "go", "--no-settle", "--screenshot-on-fail", "--device", "emulator-5554"])
        guard case .element(_, _, _, _, let holds) = wait.condition else {
            Issue.record("not an element wait")
            return
        }
        #expect(!holds && wait.screenshotOnFail)

        let tap = try Tap.parse(["--id", "go", "--no-settle", "--verify", "--screenshot-on-fail", "--device", "emulator-5554"])
        #expect(tap.noSettle && tap.verification.screenshotOnFail)
    }

    // MARK: Selector taps

    static func record(goX: Double?, inputAge: TimeInterval?, readAge: TimeInterval = 5) -> TreeCacheRecord {
        let roots = screen(goX: goX).roots
        return TreeCacheRecord(
            platform: .android, device: device.rawValue, command: "describe-ui", writtenAt: now - readAge, treeReadAt: now - readAge,
            lastInputAt: inputAge.map { now - $0 }, treeRole: .read, appFrame: UITree.applicationFrame(in: roots), roots: roots
        )
    }

    /// The guard on a tap whose first read found `go` at `first`, then reads `later` in turn; the frame it acts on, the reads and the decision.
    static func settle(first: Double, later: [Double], record: TreeCacheRecord?) async throws -> (x: Double?, reads: Int, decision: TransitionDecision?) {
        var reads = 0
        let environment = TreeCacheEnvironment(directory: { nil }, cacheOn: true, now: { HoldStillTests.now }, sleep: { _ in })
        let target = go(x: first)
        let polled = try await AccessibilityPoller.settled(
            Polled(value: target, tree: screen(goX: first)), policy: .guarded(record: record), target: { $0 },
            logger: OffsiderLogger(), environment: environment,
            treeFetcher: {
                defer { reads += 1 }
                return screen(goX: later[min(reads, later.count - 1)])
            }
        ) { tree, _ in tree.roots.flatMap { $0.flattened() }.first { $0.normalizedID == "go" }! }
        return (polled.value.frame?.x, reads, polled.settledBy)
    }

    @Test("a tap whose target is still sliding in with no recent input acts where it stops, not where it was first found")
    func slidingTargetTapsAtRest() async throws {
        let result = try await Self.settle(first: -30, later: [60, 150, 150], record: Self.record(goX: nil, inputAge: nil))

        #expect(result.x == 150)
        #expect(result.reads == 3)
        #expect(result.decision == .recheck(after: TransitionGuard.stillGap))
    }

    @Test("a target at rest costs one more read, or none when the cached read already showed it in the same place")
    func stillTargetCost() async throws {
        let unseen = try await Self.settle(first: 150, later: [150], record: Self.record(goX: nil, inputAge: nil))
        #expect(unseen.x == 150 && unseen.reads == 1)

        let seen = try await Self.settle(first: 150, later: [150], record: Self.record(goX: 150, inputAge: nil))
        #expect(seen.x == 150 && seen.reads == 0)
        #expect(seen.decision == .actNow(.noRecentInput))

        let moved = try await Self.settle(first: 150, later: [150], record: Self.record(goX: 20, inputAge: nil))
        #expect(moved.reads == 1, "a cached read with it elsewhere proves nothing about now")
    }

    @Test("only the no-recent-input decision gets the extra read")
    func confirmingStillTouchesOnlyNoRecentInput() {
        let target = Self.go(x: 150)
        #expect(TransitionGuard.confirmingStill(.actNow(.sameFrame), target: target, record: nil) == .actNow(.sameFrame))
        #expect(TransitionGuard.confirmingStill(.actNow(.optedOut), target: target, record: nil) == .actNow(.optedOut))
        #expect(TransitionGuard.confirmingStill(.recheck(after: .milliseconds(300)), target: target, record: nil) == .recheck(after: .milliseconds(300)))
        #expect(TransitionGuard.confirmingStill(.actNow(.noRecentInput), target: target, record: nil) == .recheck(after: TransitionGuard.stillGap))
    }

    @Test("--no-settle acts on the first read")
    func optedOutTapReadsNothing() async throws {
        var reads = 0
        let target = Self.go(x: -30)
        let polled = try await AccessibilityPoller.settled(
            Polled(value: target, tree: Self.screen(goX: -30)), policy: .off, target: { $0 }, logger: OffsiderLogger(),
            treeFetcher: {
                reads += 1
                return Self.screen(goX: 150)
            }
        ) { tree, _ in tree.roots.flatMap { $0.flattened() }.first { $0.normalizedID == "go" }! }
        #expect(polled.value.frame?.x == -30 && reads == 0)
    }
}
