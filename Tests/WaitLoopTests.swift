import CoreGraphics
import Foundation
import OffsiderCore
import Testing

@Suite("Wait loop")
@MainActor
struct WaitLoopTests {
    private struct Flicker: TransientFailure {
        var isTransient = true
    }

    private struct Broken: Error {}

    private struct OtherApp: OtherAppFailure, LocalizedError {
        var isOtherAppInFront = true
        var errorDescription: String? { "com.example.other is in front" }
    }

    /// Scripted reads on a fake clock that only moves when the loop sleeps.
    private final class Script {
        var now: TimeInterval = 0
        var treeReads = 0
        var fingerprintReads = 0
        var trees: [Result<UITree, Error>] = []
        var fingerprints: [ImageFingerprint] = []

        var sources: WaitSources {
            WaitSources(
                tree: { [self] in
                    defer { treeReads += 1 }
                    return try trees[min(treeReads, trees.count - 1)].get()
                },
                fingerprint: { [self] in
                    defer { fingerprintReads += 1 }
                    return fingerprints[min(fingerprintReads, fingerprints.count - 1)]
                },
                sleep: { [self] duration in
                    now += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
                },
                now: { [self] in now }
            )
        }
    }

    private static let save = FakeUI.node(.button, id: "save", label: "Save", frame: FakeUI.frame(20, 600, 350, 44))

    private static func screen(_ children: [UINode] = []) -> UITree {
        FakeUI.tree([FakeUI.node(.text, label: "Title", frame: FakeUI.frame(0, 0, 100, 20))] + children)
    }

    private static func probe(_ tree: UITree) -> ElementProbe {
        let match = tree.roots.flatMap { $0.flattened() }.first { $0.id == "save" }
        return match.map { .present($0) } ?? .absent(reason: "not found")
    }

    private static func fingerprint(marked: [(x: Int, y: Int)] = []) -> ImageFingerprint {
        ImageFingerprint(image: TestImages.make(width: 16, height: 16, marked: marked), columns: 4, rows: 4)!
    }

    @Test("an element that appears on the third read is met, with the time it took")
    func elementAppears() async throws {
        let script = Script()
        script.trees = [.success(Self.screen()), .success(Self.screen()), .success(Self.screen([Self.save]))]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome == WaitOutcome(met: true, elapsed: 0.5, reason: "on screen", match: Self.save))
        #expect(script.treeReads == 3)
    }

    @Test("with a dwell, a 250 ms absence then a return does not satisfy gone, and 500 ms gone does")
    func goneDwell() async throws {
        let present = Result<UITree, Error>.success(Self.screen([Self.save]))
        let absent = Result<UITree, Error>.success(Self.screen())
        let flicker = Script()
        flicker.trees = [present, absent, absent, present, present, present, present, present, present]
        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: true, stableFor: 0.5), timeout: 2, interval: 0.125, sources: flicker.sources)
        #expect(!outcome.met)
        #expect(outcome.reason == "still on screen")

        let leaves = Script()
        leaves.trees = [present, absent, absent, absent, absent, absent]
        let gone = try await WaitLoop.run(.element(probe: Self.probe, gone: true, stableFor: 0.5), timeout: 2, interval: 0.125, sources: leaves.sources)
        #expect(gone.met)
        #expect(gone.reason == "gone for 0.5 s")
        #expect(gone.elapsed == 0.625)
    }

    @Test("a dwell needs two reads, and a transient failure restarts it")
    func dwellReadsAndFailures() async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save])), .failure(Flicker()), .success(Self.screen([Self.save])), .success(Self.screen([Self.save]))]
        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false, stableFor: 0.5), timeout: 2, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1)
        #expect(outcome.reason == "on screen for 0.5 s")
        #expect(outcome.match == Self.save)
    }

    @Test("gone is met once the element is absent")
    func elementGone() async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save])), .success(Self.screen())]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: true), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(outcome.reason == "not found")
        #expect(outcome.elapsed == 0.25)
    }

    @Test("a timeout is not met and carries the last reason")
    func timeoutKeepsLastReason() async throws {
        let script = Script()
        script.trees = [.success(Self.screen())]
        let parked: (UITree) -> ElementProbe = { _ in .absent(reason: "off screen at (20, 10700) 350x44") }

        let outcome = try await WaitLoop.run(.element(probe: parked, gone: false), timeout: 1, interval: 0.25, sources: script.sources)

        #expect(outcome == WaitOutcome(met: false, elapsed: 1, reason: "off screen at (20, 10700) 350x44"))
        #expect(script.treeReads == 5)
    }

    @Test("a zero timeout reads exactly once")
    func zeroTimeoutReadsOnce() async throws {
        let script = Script()
        script.trees = [.success(Self.screen()), .success(Self.screen([Self.save]))]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 0, interval: 0.25, sources: script.sources)

        #expect(!outcome.met)
        #expect(script.treeReads == 1)
        #expect(script.now == 0)
    }

    @Test("a transient read failure counts as not yet and is retried")
    func transientFailureRetried() async throws {
        let script = Script()
        script.trees = [.failure(Flicker()), .success(Self.screen([Self.save]))]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(script.treeReads == 2)
    }

    @Test("a wait that never read successfully throws the transient failure")
    func onlyTransientFailuresThrow() async {
        let script = Script()
        script.trees = [.failure(Flicker())]

        await #expect(throws: Flicker.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 0.5, interval: 0.25, sources: script.sources)
        }
    }

    @Test("other read failures stop the wait at once")
    func otherFailuresPropagate() async {
        let script = Script()
        script.trees = [.failure(Broken())]

        await #expect(throws: Broken.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: script.sources)
        }
        #expect(script.treeReads == 1)
    }

    @Test("settled needs two reads and a full quiet window")
    func settledNeedsQuietWindow() async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save]))]

        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met && outcome.elapsed == 0.5 && outcome.reason == "settled")
        #expect(script.treeReads == 3)
    }

    @Test("settled by tree on a tree that is never readable fails with a pointer to --settle-by screen")
    func unreadableTreeFails() async throws {
        let script = Script()
        script.trees = [.success(UITree(platform: .ios, device: "fake", roots: []))]

        let error = await #expect(throws: WaitUnreadableError.self) {
            try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 1, interval: 0.25, sources: script.sources)
        }
        #expect(error?.message.contains("--settle-by screen") == true)
        #expect(script.treeReads == 5)
    }

    @Test("settled by tree that was readable at least once still times out as unmet")
    func partlyReadableTreeTimesOut() async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save])), .success(UITree(platform: .ios, device: "fake", roots: []))]

        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 1, interval: 0.25, sources: script.sources)

        #expect(!outcome.met)
        #expect(outcome.reason == "accessibility tree not readable")
    }

    @Test("a tree change mid-way restarts the quiet window")
    func treeChangeResetsQuiet() async throws {
        var moved = Self.save
        moved.frame = FakeUI.frame(20, 300, 350, 44)
        let script = Script()
        script.trees = [.success(Self.screen([Self.save])), .success(Self.screen([moved]))]

        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(outcome.elapsed == 0.75)
    }

    private static func heartRate(_ text: String, saveAt y: Double = 600) -> UITree {
        var save = Self.save
        save.frame = FakeUI.frame(20, y, 350, 44)
        return Self.screen([FakeUI.node(.text, id: "heart-rate", label: text, frame: FakeUI.frame(0, 100, 200, 30)), save])
    }

    @Test("with --ignore-values a ticking label lets the screen settle, resizing with its text or not, while a move still restarts the quiet window")
    func ignoreValuesSettlesOnTicker() async throws {
        let ticking = Script()
        ticking.trees = (0..<20).map { .success(Self.heartRate("\($0) bpm")) }
        let settled = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true), timeout: 5, interval: 0.25, sources: ticking.sources)
        #expect(settled.met && settled.elapsed == 0.5)

        let resizing = Script()
        resizing.trees = (0..<20).map { tick in
            var tree = Self.heartRate("\(tick) bpm")
            tree.roots[0].children[1].frame = FakeUI.frame(Double(300 - tick), 100, Double(80 + tick), 30)
            return .success(tree)
        }
        let resized = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true), timeout: 5, interval: 0.25, sources: resizing.sources)
        #expect(resized.met && resized.elapsed == 0.5, "a right-aligned ticker's frame follows its text")

        let moving = Script()
        moving.trees = [.success(Self.heartRate("61 bpm")), .success(Self.heartRate("62 bpm", saveAt: 300))]
        let moved = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true), timeout: 5, interval: 0.25, sources: moving.sources)
        #expect(moved.met && moved.elapsed == 0.75)
    }

    @Test("a ticking label without --ignore-values never settles, and the outcome says only text moved")
    func tickerTimesOutAsTextOnly() async throws {
        let ticking = Script()
        ticking.trees = (0..<20).map { .success(Self.heartRate("\($0) bpm")) }
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 1, interval: 0.25, sources: ticking.sources)
        #expect(!outcome.met && outcome.onlyTextMoved)

        let moving = Script()
        moving.trees = (0..<20).map { .success(Self.heartRate("\($0) bpm", saveAt: 300 + Double($0))) }
        #expect(try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 1, interval: 0.25, sources: moving.sources).onlyTextMoved == false)
    }

    @Test("after an input, settled holds until a read differs from the screen before it, then waits a full quiet window")
    func gateWaitsForTheInputsEffect() async throws {
        let before = Self.screen([Self.save])
        let pushed = Self.screen([FakeUI.node(.header, id: "detail", label: "Detail", frame: FakeUI.frame(0, 60, 402, 44))])
        let script = Script()
        script.trees = [.success(before), .success(before), .success(before), .success(before), .success(pushed)]
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1.5)
    }

    @Test("with no visible effect the gate opens 2 s after the input, or 1 s when no read from before it was kept", arguments: [(true, 2.0), (false, 1.0)])
    func gateOpensByTime(keptBefore: Bool, elapsed: TimeInterval) async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save]))]
        let gate = try #require(SettleGate(sinceInput: 0.2, before: keptBefore ? Self.screen([Self.save]) : nil))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == elapsed)
    }

    @Test("a screen cached before the input holds the gate against live reads of it, which carry native types, until a page is pushed", arguments: [DevicePlatform.android, .ios])
    func cachedScreenHoldsGateAgainstLiveReads(platform: DevicePlatform) async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let record = TreeCacheRecord(
            platform: platform, device: "fake-device", command: "tap", writtenAt: now, treeReadAt: now.addingTimeInterval(-0.2),
            lastInputAt: now.addingTimeInterval(-0.1), treeRole: .preAction, roots: Self.liveTicker("$1.00", platform: platform).roots
        )
        let gate = try #require(SettleGate.after(try record.reloaded(), now: now))
        let script = Script()
        script.trees = (2...5).map { .success(Self.liveTicker("$\($0).00", platform: platform)) }
            + [.success(Self.liveTicker("$6.00", platform: platform, pushed: true))]
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true, gate: gate), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1.5, "the push lands on the fifth read, 1 s in, and a quiet window follows it")
    }

    /// The live-ticker screen as a live read gives it, with the native types a cached tree leaves out.
    private static func liveTicker(_ price: String, platform: DevicePlatform, pushed: Bool = false) -> UITree {
        let detail = FakeUI.node(.header, id: "live-ticker-detail", label: "Detail", frame: FakeUI.frame(0, 60, 402, 44))
        return FakeUI.live(FakeUI.tree(platform: platform, [
            FakeUI.node(.text, id: "live-ticker-price", label: price, frame: FakeUI.frame(300, 100, 80, 30)),
            FakeUI.node(.button, id: "live-ticker-open-detail", label: "Open Detail", frame: FakeUI.frame(20, 600, 350, 44)),
        ] + (pushed ? [detail] : [])))
    }

    @Test("another app in front is not yet met: the wait passes once the app returns, and says so once")
    func otherAppIsNotYetMet() async throws {
        let script = Script()
        script.trees = [.failure(OtherApp()), .failure(OtherApp()), .success(Self.screen()), .failure(OtherApp()), .success(Self.screen([Self.save]))]
        var notes = 0
        var sources = script.sources
        sources.onOtherApp = { notes += 1 }

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: sources)

        #expect(outcome.met)
        #expect(outcome.elapsed == 1)
        #expect(notes == 1)
    }

    @Test("another app still in front at the timeout fails with its refusal, even after a good read")
    func otherAppAtTimeoutRethrows() async throws {
        let script = Script()
        script.trees = [.success(Self.screen()), .failure(OtherApp())]
        await #expect(throws: OtherApp.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 1, interval: 0.25, sources: script.sources)
        }
        #expect(script.treeReads == 5, "it read until the timeout")
    }

    @Test("with no time to wait, as assert has, another app in front fails on the first read and says nothing else")
    func otherAppWithoutTimeout() async throws {
        let script = Script()
        script.trees = [.failure(OtherApp())]
        var notes = 0
        var sources = script.sources
        sources.onOtherApp = { notes += 1 }
        await #expect(throws: OtherApp.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 0, interval: 0, sources: sources)
        }
        #expect(script.treeReads == 1)
        #expect(notes == 0)
    }

    @Test("a refusal another app in front does not explain fails on the first read")
    func otherRefusalFailsAtOnce() async throws {
        let script = Script()
        script.trees = [.failure(OtherApp(isOtherAppInFront: false))]
        await #expect(throws: OtherApp.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: script.sources)
        }
        #expect(script.treeReads == 1)
    }

    @Test("--gone is not met while another app hides the screen")
    func goneWaitsOutOtherApp() async throws {
        let script = Script()
        script.trees = [.failure(OtherApp()), .failure(OtherApp()), .success(Self.screen([Self.save])), .success(Self.screen())]
        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: true, stableFor: 0), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 0.75)
    }

    @Test("--settled starts its quiet window again when the app returns, comparing nothing from before")
    func settledRestartsAfterOtherApp() async throws {
        let script = Script()
        script.trees = [.success(Self.screen([Self.save])), .failure(OtherApp()), .failure(OtherApp()), .success(Self.screen([Self.save]))]
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1.25, "two reads and a full window after the third")
    }

    @Test("--region --changed keeps its first capture across another app; --stable starts again")
    func regionAcrossOtherApp() async throws {
        let still = Self.fingerprint()
        let moved = Self.fingerprint(marked: [(x: 1, y: 1)])
        let reads: [Result<ImageFingerprint, Error>] = [.success(still), .failure(OtherApp()), .success(moved)]
        var read = 0
        var clock: TimeInterval = 0
        func sources() -> WaitSources {
            WaitSources(
                tree: { Self.screen() },
                fingerprint: {
                    defer { read += 1 }
                    return try reads[min(read, reads.count - 1)].get()
                },
                sleep: { clock += Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 },
                now: { clock }
            )
        }
        let changed = try await WaitLoop.run(.region(mode: .changed, quiet: 0.5, threshold: 0), timeout: 5, interval: 0.25, sources: sources())
        #expect(changed.met && changed.elapsed == 0.5)

        read = 0
        clock = 0
        let stable = try await WaitLoop.run(.region(mode: .stable, quiet: 0.5, threshold: 0), timeout: 5, interval: 0.25, sources: sources())
        #expect(stable.met && stable.elapsed == 1, "the capture before the other app is not compared with the one after")
    }

    /// A page whose `chart` group, with one bar, moves and resizes on every read, while the rest stays still.
    private static func chartScreen(_ tick: Int, chartID: String? = "chart") -> UITree {
        let bar = FakeUI.node(.other, label: "Bar", frame: FakeUI.frame(40, 240, 24, Double(60 + tick * 10)))
        var chart = FakeUI.node(.other, id: chartID, frame: FakeUI.frame(20, Double(200 + tick), 300, 280))
        chart.children = [bar]
        return FakeUI.tree(width: 402, height: 874, [chart, Self.save])
    }

    private static func chartScript() -> Script {
        let script = Script()
        script.trees = (0..<40).map { .success(Self.chartScreen($0 % 8)) }
        return script
    }

    @Test("a moving group keeps --settled from settling, and the timeout names the flag that leaves it out")
    func movingGroupNeverSettles() async throws {
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true), timeout: 2, interval: 0.25, sources: Self.chartScript().sources)
        #expect(!outcome.met)
        #expect(outcome.reason.contains("chart moved or resized"))
        #expect(outcome.movingPart == .id("chart"))
    }

    @Test("--ignore-id and --ignore-region leave the moving group out; anything else still counts", arguments: [
        SettleLeaveOut(ids: ["chart"]),
        SettleLeaveOut(regions: [PointRegion(x: 20, y: 200, width: 300, height: 280)]),
    ])
    func leaveOutSettles(leaveOut: SettleLeaveOut) async throws {
        let settled = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: leaveOut), timeout: 5, interval: 0.25, sources: Self.chartScript().sources)
        #expect(settled.met && settled.elapsed == 0.5)

        var moved = Self.save
        moved.frame = FakeUI.frame(20, 500, 350, 44)
        let script = Script()
        script.trees = [.success(Self.chartScreen(0)), .success(Self.chartScreen(1)), .success(FakeUI.tree(width: 402, height: 874, [Self.chartScreen(2).roots[0].children[0], moved]))]
        let restarted = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: leaveOut), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(restarted.elapsed == 1, "the button's move at 0.5 s restarts the window")
    }

    @Test("a screen whose moves stopped offers no flag")
    func oneOffMoveOffersNoFlag() async throws {
        let script = Script()
        script.trees = [.success(Self.chartScreen(0)), .success(Self.chartScreen(1)), .success(Self.chartScreen(1)), .success(Self.chartScreen(1))]
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 5, ignoreValues: true), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(!outcome.met)
        #expect(outcome.movingPart == nil)
    }

    /// Bars listed by height, as iOS lists a React Native chart: each place in the tree takes another bar's label and frame on each tick.
    private static func barsByHeight(_ tick: Int) -> UITree {
        let bars = (0..<4).map { bar -> (label: String, frame: UIFrame) in
            let height = Double(40 + ((bar + tick) % 4) * 40)
            return ("Bar \(bar)", FakeUI.frame(Double(20 + bar * 60), 400 - height, 40, height))
        }.sorted { $0.frame.y < $1.frame.y }
        var chart = FakeUI.node(.other, id: "chart", frame: FakeUI.frame(20, 200, 300, 200))
        chart.children = bars.map { FakeUI.node(.other, label: $0.label, frame: $0.frame) }
        return FakeUI.tree(width: 402, height: 874, [chart, Self.save])
    }

    @Test("bars that swap places in the tree as they move keep --ignore-values from settling, and the timeout names the flag")
    func barsListedByHeightNeverSettle() async throws {
        let script = Script()
        script.trees = (0..<40).map { .success(Self.barsByHeight($0)) }

        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true), timeout: 2, interval: 0.25, sources: script.sources)

        #expect(!outcome.met)
        #expect(!outcome.onlyTextMoved)
        #expect(outcome.movingPart == .id("chart"))

        let leftOut = Script()
        leftOut.trees = script.trees
        let settled = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, ignoreValues: true, leaveOut: SettleLeaveOut(ids: ["chart"])), timeout: 2, interval: 0.25, sources: leftOut.sources)
        #expect(settled.met)
    }

    @Test("a leave-out as big as the root or that names it refuses at once, since a pass would watch nothing", arguments: [
        (SettleLeaveOut(regions: [PointRegion(x: 0, y: 0, width: 402, height: 874)]), "--ignore-region"),
        (SettleLeaveOut(regions: [PointRegion(x: 0, y: 0, width: 1000, height: 1000)]), "--ignore-region"),
        (SettleLeaveOut(ids: ["root"]), "--ignore-id"),
    ])
    func leaveOutOfTheRootRefuses(leaveOut: SettleLeaveOut, flag: String) async throws {
        var tree = Self.chartScreen(0)
        tree.roots[0].id = "root"
        let script = Script()
        script.trees = [.success(tree)]

        await #expect(throws: WaitLeftNothingError(flag: flag)) {
            _ = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: leaveOut), timeout: 5, interval: 0.25, sources: script.sources)
        }
        #expect(script.treeReads == 1)
    }

    @Test("a leave-out holding everything under the root keeps reading, ends naming the flag, and passes once more arrives", arguments: [
        SettleLeaveOut(ids: ["all"]),
        SettleLeaveOut(regions: [PointRegion(x: 0, y: 0, width: 400, height: 800)]),
    ])
    func leaveOutOfEverythingUnderTheRoot(leaveOut: SettleLeaveOut) async throws {
        let splash = FakeUI.tree(width: 402, height: 874, [FakeUI.node(.other, id: "all", frame: FakeUI.frame(0, 0, 300, 300))])
        let never = Script()
        never.trees = [.success(splash)]
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: leaveOut), timeout: 1, interval: 0.25, sources: never.sources)
        #expect(!outcome.met)
        #expect(outcome.reason == "\(leaveOut.ids.isEmpty ? "--ignore-region" : "--ignore-id") leaves nothing to watch on this screen")

        let later = Script()
        later.trees = [.success(splash), .success(splash), .success(FakeUI.tree(width: 402, height: 874, [FakeUI.node(.button, id: "below", frame: FakeUI.frame(0, 810, 400, 44))]))]
        let settled = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: leaveOut), timeout: 5, interval: 0.25, sources: later.sources)
        #expect(settled.met)
    }

    @Test("the effect of an input inside a left-out group does not open the settle gate")
    func leftOutChangeIsNoEffect() async throws {
        let gate = try #require(SettleGate(sinceInput: 0.1, before: Self.chartScreen(0)))
        let script = Self.chartScript()
        let outcome = try await WaitLoop.run(
            .settled(by: .tree, quiet: 0.5, gate: gate, leaveOut: SettleLeaveOut(ids: ["chart"])), timeout: 5, interval: 0.25, sources: script.sources
        )
        #expect(outcome.met)
        #expect(outcome.elapsed == 2, "the gate opens by time at 2 s after the input, less the 0.1 s already gone, on a 0.25 s read")
    }

    private static let pushed = Self.screen([FakeUI.node(.header, id: "detail", label: "Detail", frame: FakeUI.frame(0, 60, 402, 44))])

    @Test("after an input that changed the tree, the draw hold waits for pixels that are still arriving")
    func drawHoldWaitsForPixels() async throws {
        let before = Self.screen([Self.save])
        let script = Script()
        script.trees = [.success(Self.pushed)]
        script.fingerprints = [Self.fingerprint(), Self.fingerprint(marked: [(x: 1, y: 1)]), Self.fingerprint(marked: [(x: 2, y: 2)])]
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1, "pixels last change at 0.5 s, then a full quiet window")
    }

    @Test("pixels that never hold still give up 2 s after the tree last changed, and the wait still passes")
    func drawHoldGivesUp() async throws {
        let before = Self.screen([Self.save])
        let script = Script()
        script.trees = [.success(Self.pushed)]
        script.fingerprints = (0..<16).map { Self.fingerprint(marked: [(x: $0, y: 0)]) }
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 10, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 2)
    }

    @Test("a deadline before the hold ends lets a still tree pass on its own")
    func drawHoldStopsAtTheDeadline() async throws {
        let before = Self.screen([Self.save])
        let script = Script()
        script.trees = [.success(Self.pushed)]
        script.fingerprints = (0..<16).map { Self.fingerprint(marked: [(x: $0, y: 0)]) }
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 1, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 1)
    }

    @Test("a capture that fails leaves the tree to decide; another app in front is still not yet met")
    func drawHoldSurvivesAFailedCapture() async throws {
        let gate = try #require(SettleGate(sinceInput: 0.1, before: Self.screen([Self.save])))
        var reads = 0
        var clock: TimeInterval = 0
        let sources = WaitSources(
            tree: { Self.pushed },
            fingerprint: {
                reads += 1
                throw Broken()
            },
            sleep: { clock += Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 },
            now: { clock }
        )
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 5, interval: 0.25, sources: sources)
        #expect(outcome.met)
        #expect(outcome.elapsed == 0.5)
        #expect(reads > 0)

        var refused = sources
        refused.fingerprint = { throw OtherApp() }
        await #expect(throws: OtherApp.self) {
            try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 1, interval: 0.25, sources: refused)
        }
    }

    @Test("the draw hold reads no pixels while the tree is still moving")
    func drawHoldSkipsCapturesDuringMoves() async throws {
        let before = Self.screen([Self.save])
        let script = Script()
        script.trees = [.success(Self.pushed), .success(Self.heartRate("1")), .success(Self.heartRate("2")), .success(Self.heartRate("2")), .success(Self.heartRate("2")), .success(Self.heartRate("2"))]
        script.fingerprints = [Self.fingerprint()]
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(script.fingerprintReads == 3, "the first read and the two quiet ones after the tree stopped, of \(script.treeReads) reads")
    }

    @Test("the draw hold starts again when the app returns from behind another app, rather than passing on its old clock")
    func drawHoldRestartsAfterOtherApp() async throws {
        let before = Self.screen([Self.save])
        let script = Script()
        script.trees = [.success(Self.pushed)] + Array(repeating: .failure(OtherApp()), count: 12) + [.success(Self.pushed)]
        script.fingerprints = [Self.fingerprint(), Self.fingerprint(marked: [(x: 1, y: 1)]), Self.fingerprint(marked: [(x: 2, y: 2)]), Self.fingerprint(marked: [(x: 2, y: 2)])]
        let gate = try #require(SettleGate(sinceInput: 0.1, before: before))
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: gate, drawHold: 2), timeout: 10, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
        #expect(outcome.elapsed >= 3.25 + 0.5, "back at 3.25 s, then pixels that move once and a full quiet window")
    }

    @Test("a UUID in --ignore-id matches as it does on the screen")
    func ignoreIDWithUUID() async throws {
        let id = "chart-00000000-0000-0000-0000-000000000001"
        let script = Script()
        script.trees = (0..<8).map { tick in
            .success(FakeUI.tree(width: 402, height: 874, [FakeUI.node(.other, id: id, frame: FakeUI.frame(20, Double(200 + tick), 300, 280)), Self.save]))
        }
        let outcome = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, leaveOut: SettleLeaveOut(ids: [id])), timeout: 2, interval: 0.25, sources: script.sources)
        #expect(outcome.met)
    }

    @Test("an input that changed nothing reads no pixels; with no read from before it, pixels are the only proof")
    func drawHoldReadsPixelsOnlyWhenTheyCanTell() async throws {
        let still = Self.screen([Self.save])
        let unchanged = Script()
        unchanged.trees = [.success(still)]
        unchanged.fingerprints = [Self.fingerprint()]
        let kept = try #require(SettleGate(sinceInput: 0.2, before: still))
        let quiet = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: kept, drawHold: 2), timeout: 5, interval: 0.25, sources: unchanged.sources)
        #expect(quiet.met)
        #expect(unchanged.fingerprintReads == 0)

        let unknown = Script()
        unknown.trees = [.success(still)]
        unknown.fingerprints = [Self.fingerprint()]
        let lost = try #require(SettleGate(sinceInput: 0.2, before: nil))
        let drawn = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5, gate: lost, drawHold: 2), timeout: 5, interval: 0.25, sources: unknown.sources)
        #expect(drawn.met)
        #expect(unknown.fingerprintReads > 0)
    }

    @Test("the gate follows the last input's record: none after a verified input or an old one, the tree before an unverified one")
    func gateFromRecord() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func record(_ role: TreeCacheRecord.TreeRole?, inputAgo: TimeInterval?) -> TreeCacheRecord {
            TreeCacheRecord(
                platform: .ios, device: "fake", command: "tap", writtenAt: now, treeReadAt: now.addingTimeInterval(-1),
                lastInputAt: inputAgo.map { now.addingTimeInterval(-$0) }, treeRole: role, roots: role == nil ? nil : Self.screen([Self.save]).roots
            )
        }
        #expect(SettleGate.after(record(.postAction, inputAgo: 0.3), now: now) == nil)
        #expect(SettleGate.after(record(.preAction, inputAgo: 2.5), now: now) == nil)
        #expect(SettleGate.after(record(.read, inputAgo: nil), now: now) == nil)
        #expect(SettleGate.after(nil, now: now) == nil)
        #expect(SettleGate.after(record(.preAction, inputAgo: 0.3), now: now)?.before != nil)
        #expect(SettleGate.after(record(.preAction, inputAgo: 0.3), now: now)?.limit == SettleGate.hold)
        #expect(SettleGate.after(record(nil, inputAgo: 0.3), now: now)?.limit == SettleGate.floor)
        #expect(SettleGate.after(record(nil, inputAgo: 1.2), now: now) == nil)
    }

    @Test("a screen that keeps changing never settles and says so")
    func screenStillChanging() async throws {
        let script = Script()
        script.fingerprints = (0..<10).map { Self.fingerprint(marked: [(x: $0, y: 0)]) }

        let outcome = try await WaitLoop.run(.settled(by: .screen, quiet: 0.5), timeout: 1, interval: 0.25, sources: script.sources)

        #expect(outcome == WaitOutcome(met: false, elapsed: 1, reason: "screen still changing"))
        #expect(script.treeReads == 0)
    }

    @Test("region changed fires against the first capture")
    func regionChangedAgainstBaseline() async throws {
        let script = Script()
        let still = Self.fingerprint()
        script.fingerprints = [still, still, Self.fingerprint(marked: [(x: 1, y: 1)])]

        let outcome = try await WaitLoop.run(.region(mode: .changed, quiet: 0.5, threshold: 0), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(outcome.elapsed == 0.5)
        #expect(outcome.reason.hasPrefix("Changed: 1 of 16 tiles"))
    }

    @Test("region changes within the threshold do not count")
    func regionChangeWithinThreshold() async throws {
        let script = Script()
        script.fingerprints = [Self.fingerprint(), Self.fingerprint(marked: [(x: 1, y: 1)])]

        let outcome = try await WaitLoop.run(.region(mode: .changed, quiet: 0.5, threshold: 0.1), timeout: 0.5, interval: 0.25, sources: script.sources)

        #expect(outcome == WaitOutcome(met: false, elapsed: 0.5, reason: "region unchanged"))
    }

    @Test("region stable waits for a quiet window after the last change")
    func regionStableWaitsForQuiet() async throws {
        let script = Script()
        let settledFrame = Self.fingerprint(marked: [(x: 9, y: 9)])
        script.fingerprints = [Self.fingerprint(), settledFrame]

        let outcome = try await WaitLoop.run(.region(mode: .stable, quiet: 0.5, threshold: 0), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome == WaitOutcome(met: true, elapsed: 0.75, reason: "region stable"))
    }

    @Test("a duration is always met after sleeping, with no reads")
    func durationAlwaysMet() async throws {
        let script = Script()

        let outcome = try await WaitLoop.run(.duration(2), timeout: 0, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(outcome.elapsed == 2)
        #expect(script.treeReads == 0 && script.fingerprintReads == 0)
    }

    @Test("seconds print whole numbers bare and others to one decimal")
    func secondsFormatting() {
        #expect(WaitLoop.seconds(10) == "10 s")
        #expect(WaitLoop.seconds(1.24) == "1.2 s")
        #expect(WaitLoop.seconds(0.96) == "1 s")
    }

    @Test("the report is one compact object with the unique match or null")
    func reportShape() {
        let missed = WaitReport(WaitOutcome(met: false, elapsed: 10.0004, reason: "not found")).jsonLine()
        #expect(missed == #"{"ok":false,"met":false,"elapsedMs":10000,"reason":"not found","error":{"reason":"condition_not_met","message":"not found","hint":null,"dispatched":null,"candidates":[]},"match":null,"matched":null,"nearest":[],"leaveOut":null,"sparse":false,"maskUnprovable":false,"untrusted":["error.message"]}"#)

        let found = WaitReport(WaitOutcome(met: true, elapsed: 1.2, reason: "on screen", match: Self.save)).jsonLine()
        #expect(found.hasPrefix(#"{"ok":true,"met":true,"elapsedMs":1200,"reason":"on screen","error":null,"match":{"role":"button","id":"save","label":"Save","#))
        #expect(!found.contains("children"))
    }
}

@Suite("Wait loop: reads that prove nothing")
@MainActor
struct WaitLoopBlindReadTests {
    private final class Script {
        var now: TimeInterval = 0
        var treeReads = 0
        var trees: [UITree] = []

        var sources: WaitSources {
            WaitSources(
                tree: { [self] in
                    defer { treeReads += 1 }
                    return trees[min(treeReads, trees.count - 1)]
                },
                fingerprint: { throw CancellationError() },
                sleep: { [self] duration in
                    now += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
                },
                now: { [self] in now }
            )
        }
    }

    private static let save = FakeUI.node(.button, id: "save", label: "Save", frame: FakeUI.frame(20, 600, 350, 44))
    private static let childless = UITree(platform: .ios, device: "fake-device", roots: [FakeUI.node(.application, label: "Playground")])

    private static func screen(_ children: [UINode] = []) -> UITree {
        FakeUI.tree([FakeUI.node(.text, label: "Title", frame: FakeUI.frame(0, 0, 100, 20))] + children)
    }

    private static func cut(_ tree: UITree, source: Bool) -> UITree {
        var cut = tree
        if source { cut.sourceTruncated = true } else { cut.truncated = UITreeTruncation(nodes: true) }
        return cut
    }

    private static func probe(_ tree: UITree) -> ElementProbe {
        let match = tree.roots.flatMap { $0.flattened() }.first { $0.id == "save" }
        return match.map { .present($0) } ?? .absent(reason: ElementProbe.notFound)
    }

    @Test("--gone over a present element then a childless root is not met: the screen read empty")
    func goneOverEmptyReadsNotMet() async throws {
        let script = Script()
        script.trees = [Self.screen([Self.save]), Self.childless]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: true, stableFor: 0.5), timeout: 2, interval: 0.25, sources: script.sources)

        #expect(!outcome.met)
        #expect(outcome.reason == ElementProbe.readEmpty)
    }

    @Test("--gone on one childless read, as assert reads, throws tree_read_failed naming doctor")
    func goneOnOnlyEmptyReadThrows() async throws {
        let script = Script()
        script.trees = [Self.childless]

        let error = await #expect(throws: WaitUnreadableError.self) {
            try await WaitLoop.run(.element(probe: Self.probe, gone: true), timeout: 0, interval: 0, sources: script.sources)
        }
        #expect(error?.reason == .treeReadFailed)
        #expect(error?.message == "Could not confirm gone: the screen read empty.")
        #expect(error?.hint == "offsider doctor --device fake-device")
    }

    @Test("--gone over a childless read then real trees without the element is met only after the real reads hold")
    func goneAfterEmptyThenRealMet() async throws {
        let script = Script()
        script.trees = [Self.childless, Self.screen()]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: true, stableFor: 0.5), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
        #expect(outcome.elapsed == 0.75)
    }

    @Test("a wait for an element, not --gone, still reads past a childless root until it appears")
    func presentWaitIgnoresEmptyRule() async throws {
        let script = Script()
        script.trees = [Self.childless, Self.screen([Self.save])]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 5, interval: 0.25, sources: script.sources)

        #expect(outcome.met)
    }

    @Test("--gone on a cut read without a match is not met, and with a match is still on screen", arguments: [true, false])
    func goneOnCutRead(source: Bool) async throws {
        let missing = Script()
        missing.trees = [Self.cut(Self.screen(), source: source)]
        let unmet = try await WaitLoop.run(.element(probe: Self.probe, gone: true), timeout: 0, interval: 0, sources: missing.sources)
        #expect(!unmet.met)
        #expect(unmet.reason == ElementProbe.readCut)

        let present = Script()
        present.trees = [Self.cut(Self.screen([Self.save]), source: source)]
        let still = try await WaitLoop.run(.element(probe: Self.probe, gone: true), timeout: 0, interval: 0, sources: present.sources)
        #expect(!still.met)
        #expect(still.reason == "still on screen")
    }

    @Test("a cut read still finds an element it holds")
    func cutReadStillMatches() async throws {
        let script = Script()
        script.trees = [Self.cut(Self.screen([Self.save]), source: true)]

        let outcome = try await WaitLoop.run(.element(probe: Self.probe, gone: false), timeout: 0, interval: 0, sources: script.sources)

        #expect(outcome.met)
    }

    @Test("--settled on a tree of three elements marks the pass sparse; on forty it does not")
    func settledSparse() async throws {
        let few = Script()
        few.trees = [FakeUI.tree([FakeUI.node(.image, frame: FakeUI.frame(100, 300, 200, 200)), FakeUI.node(.text, label: "Loading")])]
        let sparse = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 5, interval: 0.25, sources: few.sources)
        #expect(sparse.met && sparse.sparse)
        #expect(WaitReport(sparse).jsonLine().hasSuffix(#""sparse":true,"maskUnprovable":false}"#))

        let many = Script()
        many.trees = [FakeUI.tree((0..<40).map { FakeUI.node(.button, id: "row-\($0)", label: "Row \($0)", frame: FakeUI.frame(0, Double($0) * 20, 300, 20)) })]
        let full = try await WaitLoop.run(.settled(by: .tree, quiet: 0.5), timeout: 5, interval: 0.25, sources: many.sources)
        #expect(full.met && !full.sparse)
        #expect(WaitReport(full).jsonLine().hasSuffix(#""sparse":false,"maskUnprovable":false}"#))
    }
}

extension WaitLoopTests {
    private static func toasted(_ texts: [String], ageMs: Int = 100) -> UITree {
        var tree = screen()
        tree.toasts = texts.enumerated().map { UIToast(key: "1-\($0.offset)", text: $0.element, package: "com.mpalmes.offsider.playground.rn", ageMs: ageMs) }
        return tree
    }

    @Test("--toast never passes on a toast that left the screen before the wait began, and does on one a long toast's 3.5 s could still show", arguments: [
        (20_000, false), (3_600, false), (3_400, true), (0, true),
    ])
    func toastWaitAge(ageMs: Int, met: Bool) async throws {
        let script = Script()
        script.trees = [.success(Self.toasted(["Draft saved"], ageMs: ageMs))]
        let outcome = try await WaitLoop.run(.toast(text: "Draft saved"), timeout: 0, interval: 0.25, sources: script.sources)
        #expect(outcome.met == met)
        if !met { #expect(outcome.reason == "the matching toast is \(ageMs / 1000) s old, from before the wait began") }
    }

    @Test("a toast raised during the wait passes however long the wait has run")
    func toastRaisedDuringWait() async throws {
        let script = Script()
        script.trees = Array(repeating: .success(Self.toasted([])), count: 20) + [.success(Self.toasted(["Draft saved"], ageMs: 200))]
        let outcome = try await WaitLoop.run(.toast(text: "Draft saved"), timeout: 10, interval: 0.25, sources: script.sources)
        #expect(outcome.met && outcome.elapsed == 5)
    }

    @Test("--toast is met by the first read that lists the toast, and its misses name counts, never another toast's text")
    func toastWait() async throws {
        let script = Script()
        script.trees = [.success(Self.toasted([])), .success(Self.toasted(["Sent"])), .success(Self.toasted(["Sent", "Draft saved"]))]
        let met = try await WaitLoop.run(.toast(text: "Draft saved"), timeout: 5, interval: 0.25, sources: script.sources)
        #expect(met.met && met.reason == "toast shown")
        #expect(script.treeReads == 3)
        #expect(met.elapsed == 0.5)

        let missed = Script()
        missed.trees = [.success(Self.toasted(["Your code is 482913"]))]
        let outcome = try await WaitLoop.run(.toast(text: "Draft saved"), timeout: 1, interval: 0.25, sources: missed.sources)
        #expect(!outcome.met && outcome.elapsed >= 1)
        #expect(outcome.reason == "1 other toast, none matching")
    }
}
