import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

/// An iPhone that folds stands Back and the tab bar upright along one side and lists a screen-sized `Toolbar` group for each, recorded from the playground on the Duo simulator: none covers the list beside them, while a real modal or alert over the same screen still does.
@Suite("Bar groups on a foldable")
@MainActor
struct FoldableBarGroupTests {
    enum Screen: String, CaseIterable, CustomTestStringConvertible {
        case closed = "duo-toolbar-cover-closed"
        case closedLeft = "duo-toolbar-cover-closed-left"
        case closedRight = "duo-toolbar-cover-closed-right"
        case open = "duo-toolbar-cover-open"

        var testDescription: String { rawValue }

        /// The strips each of its `Toolbar` groups draws, in tree order: Back, the tab bar, then the app's own bar.
        var strips: [[UIFrame]] {
            switch self {
            case .closed:
                let rail = FakeUI.frame(394, 0, 72, 678)
                return [[rail], [rail], [FakeUI.frame(0, 0, 466, 134.3), FakeUI.frame(0, 543.7, 466, 134.3)]]
            case .closedLeft:
                let rail = FakeUI.frame(0, 0, 72, 466)
                return [[rail], [rail], [FakeUI.frame(560.7, 0, 117.3, 466)]]
            case .closedRight:
                return [[FakeUI.frame(0, 0, 678, 72)], [FakeUI.frame(606, 0, 72, 466)], [FakeUI.frame(560.7, 0, 117.3, 466)]]
            case .open:
                let rail = FakeUI.frame(879, 0, 72, 669)
                return [[rail], [rail], [FakeUI.frame(0, 0, 951, 134.3), FakeUI.frame(833.7, 0, 117.3, 669)]]
            }
        }
    }

    static func recorded(_ name: String) throws -> UITree {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json")
        var tree = try UITree(jsonData: Data(contentsOf: url))
        // As the simulator's backend marks its live reads.
        tree.isBeyondHitTest = tree.screen?.display?.id == "inner"
        return tree
    }

    static func nodes(_ tree: UITree) -> [UINode] {
        tree.roots.flatMap { $0.flattened() }
    }

    static func toolbars(_ tree: UITree) -> [UINode] {
        nodes(tree).filter { $0.id == "Toolbar" }
    }

    static func node(_ id: String, in tree: UITree) throws -> UINode {
        try #require(nodes(tree).first { $0.id == id })
    }

    /// `tree` with `child` drawn over everything in the app.
    static func covering(_ tree: UITree, with child: UINode) -> UITree {
        var covered = tree
        covered.roots[0].children.append(child)
        return covered
    }

    /// A full-screen modal over the list, with something between its bars.
    static func modal(over tree: UITree) throws -> UINode {
        let viewport = try #require(tree.viewport)
        return FakeUI.node(.group, id: "compose-modal", frame: viewport, children: [
            FakeUI.node(.header, label: "Compose", frame: FakeUI.frame(140, 60, 122, 24)),
            FakeUI.node(.text, label: "Draft saved", frame: FakeUI.frame(16, viewport.height * 0.5, 300, 20)),
            FakeUI.node(.button, id: "compose-send", label: "Send", frame: FakeUI.frame(16, viewport.height - 60, 300, 44)),
        ])
    }

    static func popover(over tree: UITree) throws -> UINode {
        let viewport = try #require(tree.viewport)
        let box = FakeUI.frame(viewport.width / 2 - 150, viewport.height / 2 - 90, 300, 180)
        return FakeUI.node(.group, id: "discard-popover", label: "Discard note?", frame: box, children: [
            FakeUI.node(.button, label: "Discard", frame: FakeUI.frame(box.x + 10, box.y + 120, 280, 48)),
        ])
    }

    /// `tree` with a system alert up as the simulator lists one: a small card typed `Sheet` in an unnamed layer of the app's own window, or in a window of its own over it, as React Native shows one.
    static func alerting(_ tree: UITree, card: UIFrame, ownWindow: Bool = false) throws -> UITree {
        var tree = tree
        let viewport = try #require(tree.viewport)
        var alert = FakeUI.node(.other, label: "Discard note?", frame: card, children: [
            FakeUI.node(.button, label: "Keep", frame: FakeUI.frame(card.x + 16, card.y + 62, card.width - 32, 48)),
        ])
        alert.native = .ios(IOSNativeAttributes(type: "Sheet"))
        let layer = FakeUI.node(.group, frame: viewport, children: [alert])
        if ownWindow {
            tree.roots[0].children.append(FakeUI.node(.group, frame: viewport, children: [layer]))
        } else {
            tree.roots[0].children[0].children.append(layer)
        }
        return tree
    }

    /// What a hit-test gives beside a card: the alert's own unnamed layer, or, unfolded, the cover display's.
    static func layer(of tree: UITree) throws -> UINode {
        let viewport = try #require(tree.viewport)
        return FakeUI.node(.group, frame: tree.screen?.display?.id == "inner" ? FakeUI.frame(0, 0, 1398, 2034) : viewport)
    }

    // MARK: The groups

    @Test("each Toolbar group draws only its own bars, upright along the side they stand on", arguments: Screen.allCases)
    func strips(screen: Screen) throws {
        let tree = try Self.recorded(screen.rawValue)
        let viewport = try #require(tree.viewport)
        let groups = Self.toolbars(tree)
        try #require(groups.count == screen.strips.count)
        for (group, expected) in zip(groups, screen.strips) {
            let strips = try #require(BarGroup.strips(of: group, viewport: viewport))
            #expect(strips.count == expected.count && zip(strips, expected).allSatisfy { $0.isWithinTolerance(of: $1) }, "\(strips.map(\.summary)) is not \(expected.map(\.summary))")
        }
    }

    static let nearlySquare = FakeUI.frame(0, 0, 466, 678)

    static func toolbar(on viewport: UIFrame, _ items: [UINode]) -> UINode {
        FakeUI.node(.group, id: "Toolbar", label: "Toolbar", frame: viewport, children: items)
    }

    static let back = FakeUI.node(.other, id: "BackButton", label: "", frame: FakeUI.frame(399, 179, 38, 38))

    @Test("a group with an item on each side, or anything between the bars, is a page and still covers")
    func notUprightBars() {
        let left = FakeUI.node(.button, label: "Undo", frame: FakeUI.frame(16, 300, 44, 44))
        let middle = FakeUI.node(.text, label: "Draft saved", frame: FakeUI.frame(120, 300, 200, 20))
        #expect(BarGroup.strips(of: Self.toolbar(on: Self.nearlySquare, [Self.back]), viewport: Self.nearlySquare) != nil)
        #expect(BarGroup.strips(of: Self.toolbar(on: Self.nearlySquare, [Self.back, left]), viewport: Self.nearlySquare) == nil)
        #expect(BarGroup.strips(of: Self.toolbar(on: Self.nearlySquare, [Self.back, middle]), viewport: Self.nearlySquare) == nil)
        let backdrop = FakeUI.node(.image, frame: Self.nearlySquare)
        #expect(BarGroup.strips(of: Self.toolbar(on: Self.nearlySquare, [Self.back, backdrop]), viewport: Self.nearlySquare) == nil)
        var page = Self.toolbar(on: Self.nearlySquare, [Self.back])
        (page.id, page.label) = ("details", nil)
        #expect(BarGroup.strips(of: page, viewport: Self.nearlySquare) == nil, "only a group named a toolbar is one")
    }

    @Test("an ordinary iPhone, upright or turned, stands no bar on its side", arguments: [FakeUI.frame(0, 0, 402, 874), FakeUI.frame(0, 0, 874, 402), FakeUI.frame(0, 0, 375, 667)])
    func ordinaryScreens(viewport: UIFrame) {
        let item = FakeUI.node(.button, label: "Add", frame: FakeUI.frame(viewport.width - 60, viewport.height * 0.45, 44, 44))
        #expect(BarGroup.strips(of: Self.toolbar(on: viewport, [item]), viewport: viewport) == nil)
    }

    // MARK: What lies beside them

    @Test("the list is on the front, and nothing may cover a row beside the bars", arguments: Screen.allCases)
    func rowBesideTheBars(screen: Screen) throws {
        let tree = try Self.recorded(screen.rawValue)
        let viewport = try #require(tree.viewport)
        let row = try Self.node("toolbar-cover-row-1", in: tree)
        let stack = ScreenStack.build(roots: tree.roots, viewport: viewport)
        #expect(!stack.isBeneath(row, in: tree.roots), "\(stack.beneath.map { "\($0.name) under \($0.under)" })")
        #expect(!stack.isBeneath(try Self.node("BackButton", in: tree), in: tree.roots), "\(stack.beneath.map { "\($0.name) under \($0.under)" })")
        let point = try #require(row.frame?.center)
        let candidates = AccessibilityTargetResolver.coverCandidates(of: row, matched: row, at: point, viewport: viewport, in: TreeIndex(roots: tree.roots))
        #expect(candidates.map(\.id).isEmpty)
    }

    @Test("read whole, no Toolbar group reads as beneath the list a hit-test finds in its gap", arguments: Screen.allCases)
    func nothingReadsBeneath(screen: Screen) async throws {
        var tree = try Self.recorded(screen.rawValue)
        let nodes = Self.nodes(tree)
        let backend = BarGroupCoverTests.hit(tree) { point in
            nodes.last { $0.id?.hasPrefix("toolbar-cover-row-") == true && $0.frame?.contains(point) == true } ?? nodes[0]
        }
        await FrontJudge.read(nodes.indices, in: &tree, backend: backend, device: BarGroupCoverTests.ios)
        let beneath = ScreenStack.beneath(of: tree.roots, viewport: tree.viewport, front: tree.front)
        #expect(beneath.isEmpty, "\(beneath.map { "\($0.name) (\($0.elements)) under \($0.under)" })")
    }

    @Test("a tap and a wait on a row beside the bars pass, whichever Toolbar group a hit-test answers with", arguments: Screen.allCases)
    func tapAndWaitBesideTheBars(screen: Screen) async throws {
        let tree = try Self.recorded(screen.rawValue)
        let toolbar = try #require(Self.toolbars(tree).first)
        let backend = BarGroupCoverTests.hit(tree) { _ in toolbar }
        try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-1"], on: backend)
        #expect(backend.session.calls.count == 1)
        #expect(try await CoverOwnContentTests.wait(["--id", "toolbar-cover-row-1"], tree: tree, device: BarGroupCoverTests.ios, backend: backend).met)
    }

    @Test("a row under a real modal or popover on the same screen is still refused and not yet there", arguments: Screen.allCases, [true, false])
    func realCovers(screen: Screen, isModal: Bool) async throws {
        let bare = try Self.recorded(screen.rawValue)
        let cover = try isModal ? Self.modal(over: bare) : Self.popover(over: bare)
        let tree = Self.covering(bare, with: cover)
        let row = try #require(Self.nodes(tree).first { node in
            node.id?.hasPrefix("toolbar-cover-row-") == true && node.frame.flatMap { frame in cover.frame.map { $0.contains(frame.center) } } == true
        }?.id)
        let backend = BarGroupCoverTests.hit(tree) { _ in cover }
        let error = await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", row], on: backend)
        }
        #expect(error?.reason == .targetCovered)
        #expect(backend.session.calls.isEmpty)
        #expect(try await !CoverOwnContentTests.wait(["--id", row], tree: tree, device: BarGroupCoverTests.ios, backend: backend).met)
    }

    @Test("with an alert up a tap on the screen behind it is refused, beside the card as on it, though a hit-test finds no card, and its own button still takes one", arguments: Screen.allCases, [false, true])
    func alertTakesEveryTouch(screen: Screen, ownWindow: Bool) async throws {
        let bare = try Self.recorded(screen.rawValue)
        let row = try #require(Self.node("toolbar-cover-row-1", in: bare).frame)
        let viewport = try #require(bare.viewport)
        let layer = try Self.layer(of: bare)
        let beside = FakeUI.frame(viewport.width / 2 - 160, viewport.height - 130, 320, 126)
        let over = FakeUI.frame(row.center.x - 160, row.center.y - 20, 320, 126)
        #expect(over.contains(row.center) && !beside.contains(row.center))

        for card in [beside, over] {
            let tree = try Self.alerting(bare, card: card, ownWindow: ownWindow)
            let backend = BarGroupCoverTests.hit(tree) { _ in layer }
            let error = await #expect(throws: CLIError.self) {
                try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-1"], on: backend)
            }
            #expect(error?.reason == .targetCovered)
            #expect(error?.coveredBy?.label == "Discard note?" && error?.coveredBy?.evidence == .alert)
            #expect(backend.session.calls.isEmpty)
            #expect(try await CoverOwnContentTests.wait(["--id", "toolbar-cover-row-1"], tree: tree, device: BarGroupCoverTests.ios, backend: backend).met == (card == beside), "beside the card the row still shows")

            try await OnScreenRuleTests.tap(["--label", "Keep"], on: backend)
            #expect(backend.session.calls.count == 1)
            try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-1", "--allow-covered"], on: backend)
            #expect(backend.session.calls.count == 2)
        }
    }

    @Test("an alert blocks its own window and the ones listed before it, never the system keyboard or a window over it, and on an ordinary iPhone the hit-test alone still says what its card covers")
    func alertsReach() throws {
        let viewport = Self.nearlySquare
        let card = FakeUI.frame(73, 276, 320, 126)
        let row = FakeUI.node(.button, id: "row", label: "Row", frame: FakeUI.frame(0, 100, 390, 52))
        let key = FakeUI.node(.button, id: "key", label: "Q", frame: FakeUI.frame(0, 600, 40, 40))
        let toast = FakeUI.node(.button, id: "toast", label: "Saved", frame: FakeUI.frame(10, 620, 446, 48))
        func window(_ child: UINode) -> UINode { FakeUI.node(.group, frame: viewport, children: [child]) }
        let app = window(row), keys = window(FakeUI.node(.keyboard, frame: FakeUI.frame(0, 418, 466, 245), children: [key])), over = window(toast)

        for ownWindow in [false, true] {
            var tree = try Self.alerting(FakeUI.tree(width: 466, height: 678, [app, keys]), card: card, ownWindow: ownWindow)
            tree.roots[0].children.append(over)
            let ground = CoverGround(roots: tree.roots, viewport: viewport, stack: ScreenStack.build(roots: tree.roots, viewport: viewport))
            #expect(ground.alert(blocking: try Self.node("row", in: tree))?.label == "Discard note?")
            #expect(ground.alert(blocking: try Self.node("key", in: tree)) == nil, "the keyboard lies over every alert")
            #expect(ground.alert(blocking: try Self.node("toast", in: tree)) == nil, "listed after the alert, it lies over it")
            #expect((ground.alert(blocking: tree.roots[0].children[0]) == nil) == !ownWindow, "a window that holds the alert is not behind it")
        }

        let left = FakeUI.node(.group, frame: FakeUI.frame(0, 0, 233, 678), children: [FakeUI.node(.button, id: "row", label: "Row", frame: FakeUI.frame(0, 100, 233, 52))])
        var beside = try Self.alerting(FakeUI.tree(width: 466, height: 678, [left]), card: FakeUI.frame(243, 276, 213, 126), ownWindow: true)
        beside.roots[0].children[1].frame = FakeUI.frame(233, 0, 233, 678)
        let split = CoverGround(roots: beside.roots, viewport: viewport, stack: ScreenStack.build(roots: beside.roots, viewport: viewport))
        #expect(split.alert(blocking: try Self.node("row", in: beside)) == nil, "a window beside the alert's still takes touches")

        let tall = FakeUI.frame(0, 0, 402, 874)
        let ordinary = try Self.alerting(FakeUI.tree([FakeUI.node(.group, frame: tall, children: [row])]), card: FakeUI.frame(41, 374, 320, 126))
        let plain = CoverGround(roots: ordinary.roots, viewport: tall, stack: ScreenStack.build(roots: ordinary.roots, viewport: tall))
        #expect(plain.alert(blocking: try Self.node("row", in: ordinary)) == nil)
    }

    @Test("React Native's own alert, in a window over the app's, refuses a tap on the button behind it, and its buttons still take one")
    func reactNativeAlert() async throws {
        let tree = try Self.recorded("duo-rn-alert-open")
        let layer = try Self.layer(of: tree)
        let backend = BarGroupCoverTests.hit(tree) { _ in layer }
        let error = await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", "alert-test-show-alert"], on: backend)
        }
        #expect(error?.reason == .targetCovered)
        #expect(error?.coveredBy?.label == "Delete Draft?" && error?.coveredBy?.evidence == .alert)
        #expect(backend.session.calls.isEmpty)
        try await OnScreenRuleTests.tap(["--label", "Cancel"], on: backend)
        #expect(backend.session.calls.count == 1)
    }

    // MARK: Another process's prompt, unfolded

    @Test("unfolded, a tap under another process's prompt is refused with no hit-test, as only the prompt's empty window says it is up, and --allow-covered still taps")
    func promptUnfolded() async throws {
        let tree = try Self.recorded("duo-rn-prompt-open")
        let layer = try Self.layer(of: tree)
        let backend = BarGroupCoverTests.hit(tree) { _ in layer }
        let error = await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", "user-switch-test-sign-out"], on: backend)
        }
        #expect(error?.reason == .targetCovered && error?.coveredBy?.evidence == .otherProcess)
        #expect(error?.userFacingDescription.contains("is under what looks like a system prompt from another process") == true)
        #expect(backend.session.calls.isEmpty && backend.hitTests == 0)

        try await OnScreenRuleTests.tap(["--id", "user-switch-test-sign-out", "--allow-covered"], on: backend)
        #expect(backend.session.calls.count == 1)
    }

    @Test("unfolded, neither the window a keyboard leaves behind nor SpringBoard's own empty windows are a prompt")
    func noPromptUnfolded() async throws {
        var leftover = try Self.recorded("duo-rn-alert-open")
        leftover.roots[0].children.removeLast()
        #expect(leftover.roots[0].children.count == 2)
        let after = BarGroupCoverTests.hit(leftover) { _ in nil }
        try await OnScreenRuleTests.tap(["--id", "alert-test-show-alert"], on: after)
        #expect(after.session.calls.count == 1)

        // As one laid out before the phone was unfolded or turned can be: taller than the screen it is on now.
        leftover.roots[0].children[1].children.append(FakeUI.node(.group, frame: FakeUI.frame(0, 0, 466, 678)))
        try await OnScreenRuleTests.tap(["--id", "alert-test-show-alert"], on: BarGroupCoverTests.hit(leftover) { _ in nil })

        var home = try Self.recorded("duo-rn-prompt-open")
        home.isSpringBoard = true
        let springBoard = BarGroupCoverTests.hit(home) { _ in nil }
        try await OnScreenRuleTests.tap(["--id", "user-switch-test-sign-out"], on: springBoard)
        #expect(springBoard.session.calls.count == 1)
    }

    @Test("folded with a prompt up, its host stays no larger than the screen, and the hit-test still names the prompt a tap would reach")
    func promptCarriedAcrossTheFold() async throws {
        var tree = try Self.recorded("duo-rn-prompt-open")
        #expect(SystemPrompt.hosts(in: tree).isEmpty, "unfolded, no hit-test may be asked about it")
        tree.isBeyondHitTest = false
        #expect(SystemPrompt.hosts(in: tree).map(\.index) == [1])
        let title = FakeUI.node(.text, label: "Save Password?", frame: FakeUI.frame(300, 300, 351, 40), pid: SystemPromptCoverTests.promptPID)
        let backend = BarGroupCoverTests.hit(tree) { _ in title }
        backend.processNames = [SystemPromptCoverTests.promptPID: "SafariViewService"]
        let error = await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", "user-switch-test-sign-out"], on: backend)
        }
        #expect(error?.reason == .targetCovered && error?.coveredBy?.process == "SafariViewService" && error?.coveredBy?.screen == "Save Password?")
        #expect(backend.session.calls.isEmpty)
    }

    @Test("a hit on a Toolbar group where the tab bar stands is a cover, though Back's own group lists first and draws nothing there")
    func alikeGroups() throws {
        let tabs = FakeUI.node(.button, label: "Rows", frame: FakeUI.frame(394, 460, 48, 112))
        let row = FakeUI.node(.button, id: "wide-row", label: "Wide row", frame: FakeUI.frame(330, 490, 136, 52))
        let top = FakeUI.node(.button, label: "Close", frame: FakeUI.frame(16, 20, 44, 44))
        let groups = [Self.toolbar(on: Self.nearlySquare, [top]), Self.toolbar(on: Self.nearlySquare, [tabs])]
        let tree = FakeUI.tree(width: 466, height: 678, [row] + groups)

        let verdict = try #require(try TapCoverTests.judge(tree, target: "wide-row", hit: groups[0]))
        #expect(verdict.cover.id == "Toolbar" && verdict.isConfident)
        #expect(verdict.touchFrame == FakeUI.frame(394, 0, 72, 678))

        var page = groups[1]
        page.children.append(FakeUI.node(.text, label: "Draft saved", frame: FakeUI.frame(120, 300, 200, 20)))
        let content = FakeUI.node(.button, id: "row", label: "Row", frame: FakeUI.frame(0, 280, 390, 52))
        let paged = FakeUI.tree(width: 466, height: 678, [content, groups[0], page])
        #expect(try TapCoverTests.judge(paged, target: "row", hit: groups[0]) != nil, "one alike is a page, so a gap in the other clears nothing")
    }

    // MARK: keyboard hide

    @Test("keyboard hide taps the screen's own empty space beside the bars, never the side the bars stand on", arguments: ["duo-keyboard-bar-closed", "duo-keyboard-bar-closed-left", "duo-keyboard-bar-open"])
    func keyboardHide(name: String) async throws {
        let up = try Self.recorded(name)
        let viewport = try #require(up.viewport)
        let toolbar = try #require(Self.toolbars(up).first)
        let rail = try #require(BarGroup.strips(of: toolbar, viewport: viewport)?.first)
        #expect(rail.width == 72 && rail.height == viewport.height)
        let down = FakeUI.tree(width: viewport.width, height: viewport.height)
        let run = try await KeyboardBarTests.hide(lands: { KeyboardHide.landsOnNothing(toolbar, at: $0, in: $1) }) { $0.isEmpty ? up : down }

        #expect((try? run.outcome.get()) == .hidden(.tap, after: []))
        let tap = try #require(run.taps.first)
        #expect(!rail.contains(tap))
        #expect(try Self.node("keyboard-bar-screen", in: up).frame?.contains(tap) == true)
        let drawn = Self.nodes(up).filter { $0.role.isTextInput || $0.role == .text || KeyboardBar.isBar($0) }.compactMap(\.frame)
        #expect(drawn.count >= 4 && !drawn.contains { $0.contains(tap) })
        let next = try #require(KeyboardHide.outsidePoint(in: up, tried: [tap]))
        let bar = try #require(Self.nodes(up).filter { KeyboardBar.isBar($0) }.compactMap(\.frame?.y).min())
        #expect(!drawn.contains { $0.contains(next) } && next.y < bar, "beside the keys and their bar is the keyboard's own window")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: rail.center, in: up), "the bars' side takes its own touches")
    }

    @Test("unfolded, where a hit-test reads the cover display, keyboard hide asks for none and taps only where the tree lists nothing to press or read")
    func keyboardHideUnfolded() async throws {
        var asked = 0
        func lands(_ point: UIPoint, _ tree: UITree) async -> Bool {
            await KeyboardHide.landsOnNothing(at: point, in: tree) { _ in
                asked += 1
                return FakeUI.node(.group, frame: FakeUI.frame(0, 0, 1398, 2034))
            }
        }
        let open = try Self.recorded("duo-keyboard-bar-open")
        let down = FakeUI.tree(width: 951, height: 669)
        let run = try await KeyboardBarTests.hide(lands: lands) { $0.isEmpty ? open : down }
        #expect((try? run.outcome.get()) == .hidden(.tap, after: []))
        let tap = try #require(run.taps.first)
        #expect(await lands(tap, open))
        for id in ["keyboard-suggest-field", "keyboard-bar-note", "BackButton"] {
            #expect(await !lands(try #require(Self.node(id, in: open).frame?.center), open), "\(id) is no empty space")
        }
        #expect(asked == 0)

        // Turned, the screen lists a `Toolbar` group with nothing in it over everything.
        let turned = try Self.recorded("duo-keyboard-bar-open-left")
        let turnedDown = FakeUI.tree(width: 669, height: 951)
        let again = try await KeyboardBarTests.hide(lands: lands) { $0.isEmpty ? turned : turnedDown }
        #expect((try? again.outcome.get()) == .hidden(.tap, after: []))
        var titled = turned
        let empty = try #require(Self.toolbars(turned).last)
        titled.roots[0].children.append(FakeUI.node(.group, id: "Toolbar", label: "Toolbar", frame: empty.frame, children: [
            FakeUI.node(.text, label: "Draft saved", frame: FakeUI.frame(16, 700, 300, 20)),
        ]))
        #expect(await !lands(try #require(again.taps.first), titled), "with anything in it, it may be a page")
        #expect(asked == 0)

        var prompted = open
        prompted.roots[0].children.append(try #require(Self.recorded("duo-rn-prompt-open").roots[0].children.last))
        #expect(await !lands(tap, prompted), "another process's prompt may have a button there")
        #expect(asked == 0)

        let folded = try Self.recorded("duo-keyboard-bar-closed")
        #expect(await lands(UIPoint(x: 40, y: 230), folded))
        #expect(asked == 1, "folded, the hit-test answers")
    }

    @Test("keyboard hide never tries the corner a foldable draws its time and battery in, where a tap opens Control Center", arguments: [(466.0, 678.0), (951.0, 669.0), (669.0, 951.0)])
    func statusCorner(width: Double, height: Double) throws {
        let viewport = FakeUI.frame(0, 0, width, height)
        let tree = FakeUI.tree(width: width, height: height, [
            FakeUI.node(.group, frame: viewport, children: [
                FakeUI.node(.button, id: "BackButton", label: "Back", frame: FakeUI.frame(8, 0, 44, 44)),
                FakeUI.node(.header, label: "Sign in", frame: FakeUI.frame(60, 12, width - 120, 20)),
                FakeUI.node(.text, label: "Signed out", frame: FakeUI.frame(16, 60, width - 200, 20)),
                FakeUI.node(.textField, id: "email", label: "Email", frame: FakeUI.frame(16, height * 0.4, width - 32, 44)),
            ]),
            FakeUI.node(.group, frame: viewport, children: [FakeUI.node(.keyboard, frame: FakeUI.frame(0, height * 0.6, width, height * 0.4))]),
        ])
        var tried: [UIPoint] = []
        while let next = KeyboardHide.outsidePoint(in: tree, tried: tried) { tried.append(next) }
        #expect(tried.count >= 2)
        // Where a tap opened Control Center on the simulator: 76 pt in and 155 pt down folded, 99 pt in and 60 pt down unfolded and turned.
        let opens = [FakeUI.frame(width - 76, 0, 76, 156), FakeUI.frame(width - 100, 0, 100, 61)]
        #expect(!tried.contains { point in opens.contains { $0.contains(point) } }, "\(tried)")
    }

    @Test("beside upright bars a screen's root is a little narrower than the screen, and a card with a margin on both sides is still a card")
    func rootBesideTheBars() {
        func lands(_ frame: UIFrame, on viewport: UIFrame) -> Bool {
            KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "form", frame: frame), viewport: viewport)
        }
        #expect(lands(FakeUI.frame(0, 82, 382, 292), on: Self.nearlySquare))
        #expect(lands(FakeUI.frame(84, 50, 594, 219), on: FakeUI.frame(0, 0, 678, 466)))
        #expect(!lands(FakeUI.frame(42, 82, 382, 292), on: Self.nearlySquare), "a card")
        #expect(!lands(FakeUI.frame(0, 82, 300, 292), on: Self.nearlySquare), "a drawer")
        #expect(!lands(FakeUI.frame(0, 82, 330, 400), on: FakeUI.frame(0, 0, 402, 874)), "an ordinary iPhone has no side bar")
    }
}
