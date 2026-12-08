import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// SwiftUI lists a navigation bar and a tab bar in one screen-sized `Toolbar` group beside the screen's content: it draws only those bars, so it is no page and covers nothing between them, while a real modal over the content still does.
@Suite("Bar group cover")
@MainActor
struct BarGroupCoverTests {
    static let ios = DeviceID(rawValue: "fake-device", platform: .ios)
    static let viewport = FakeUI.frame(0, 0, 402, 874)
    static let rowFrame = FakeUI.frame(0, 300, 402, 44)
    static let lowRowFrame = FakeUI.frame(0, 800, 402, 44)

    /// A tab's list with a field, as a simulator on iOS 27 lists it: the screen first, then the Toolbar group spanning it with the bars' items.
    static func toolbarScreen(noteFocused: Bool = false, over: UINode? = nil) -> UITree {
        var note = FakeUI.node(.textField, id: "toolbar-cover-note", label: "Note", frame: FakeUI.frame(16, 160, 370, 44))
        note.state.focused = noteFocused ? true : nil
        let content = FakeUI.node(.group, id: "toolbar-cover-screen", frame: viewport, children: [
            FakeUI.node(.list, frame: viewport, children: [
                note,
                FakeUI.node(.button, id: "toolbar-cover-row-1", label: "Row 1", frame: FakeUI.frame(0, 250, 402, 44)),
                FakeUI.node(.button, id: "toolbar-cover-row-2", label: "Row 2", frame: rowFrame),
                FakeUI.node(.button, id: "toolbar-cover-row-12", label: "Row 12", frame: lowRowFrame),
            ]),
        ])
        return FakeUI.tree([content, toolbar()] + (over.map { [$0] } ?? []))
    }

    static func toolbar() -> UINode {
        FakeUI.node(.group, id: "Toolbar", label: "Toolbar", frame: viewport, children: [
            FakeUI.node(.button, id: "toolbar-cover-close", label: "Close", frame: FakeUI.frame(16, 62, 60, 44)),
            FakeUI.node(.header, label: "Rows", frame: FakeUI.frame(160, 72, 82, 24)),
            FakeUI.node(.button, id: "toolbar-cover-add", label: "Add", frame: FakeUI.frame(330, 62, 56, 44)),
            FakeUI.node(.button, label: "Rows Tab", frame: FakeUI.frame(24, 791, 170, 50)),
            FakeUI.node(.button, label: "Settings Tab", frame: FakeUI.frame(208, 791, 170, 50)),
        ])
    }

    /// A full-screen modal over the list, with something between its bars.
    static func modal() -> UINode {
        FakeUI.node(.group, id: "compose-modal", frame: viewport, children: [
            FakeUI.node(.header, label: "Compose", frame: FakeUI.frame(140, 72, 122, 24)),
            FakeUI.node(.text, label: "Draft saved", frame: FakeUI.frame(16, 420, 370, 20)),
            FakeUI.node(.button, id: "compose-send", label: "Send", frame: FakeUI.frame(16, 790, 370, 50)),
        ])
    }

    static func node(_ id: String, in tree: UITree) throws -> UINode {
        try #require(tree.roots.flatMap { $0.flattened() }.first { $0.id == id })
    }

    static func inBars(_ point: UIPoint) -> Bool {
        point.y <= 106 || point.y >= 791
    }

    static func hit(_ tree: UITree, answering answer: @escaping (UIPoint) -> UINode?) -> HitTestingFakeBackend {
        let backend = HitTestingFakeBackend(trees: [tree])
        backend.hits = answer
        return backend
    }

    // MARK: The group itself

    @Test("the Toolbar group draws only its top and bottom bars, each from its edge to its items")
    func strips() throws {
        let strips = try #require(BarGroup.strips(of: Self.toolbar(), viewport: Self.viewport))
        #expect(strips == [FakeUI.frame(0, 0, 402, 106), FakeUI.frame(0, 791, 402, 83)])

        var wrapped = Self.toolbar()
        wrapped.children = [FakeUI.node(.group, frame: Self.viewport, children: wrapped.children)]
        #expect(BarGroup.strips(of: wrapped, viewport: Self.viewport) == strips)
        wrapped.children = [FakeUI.node(.group, frame: Self.viewport)]
        #expect(BarGroup.strips(of: wrapped, viewport: Self.viewport) == nil, "an empty wrapper holds no bar")

        var backdrop = Self.toolbar()
        backdrop.children.append(FakeUI.node(.image, frame: Self.viewport))
        #expect(BarGroup.strips(of: backdrop, viewport: Self.viewport) == nil, "an empty screen-sized view may be an opaque backdrop")
    }

    @Test("a group with anything between its bars, a page with a label low on it, one short of the screen's edges or an Android view is no bar group")
    func notBarGroups() {
        #expect(BarGroup.strips(of: Self.modal(), viewport: Self.viewport) == nil)
        let sparsePage = FakeUI.node(.group, id: "details", frame: Self.viewport, children: [
            FakeUI.node(.header, label: "Details", frame: FakeUI.frame(60, 70, 282, 22)),
            FakeUI.node(.text, label: "Ready", frame: FakeUI.frame(16, 600, 370, 22)),
        ])
        #expect(BarGroup.strips(of: sparsePage, viewport: Self.viewport) == nil)
        var short = Self.toolbar()
        short.frame = FakeUI.frame(0, 100, 402, 774)
        #expect(BarGroup.strips(of: short, viewport: Self.viewport) == nil)
        let android = FakeUI.node(.group, frame: Self.viewport, platform: .android, drawingOrder: 2, children: [
            FakeUI.node(.button, label: "Close", frame: FakeUI.frame(16, 62, 60, 44), platform: .android, drawingOrder: 1),
            FakeUI.node(.button, label: "Home", frame: FakeUI.frame(24, 791, 170, 50), platform: .android, drawingOrder: 2),
        ])
        #expect(BarGroup.strips(of: android, viewport: Self.viewport) == nil)
        var empty = Self.toolbar()
        empty.children = []
        #expect(BarGroup.strips(of: empty, viewport: Self.viewport) == nil)
    }

    @Test("a page shaped like the Toolbar group, a title on top and a button at the bottom, is still a page unless it is named a toolbar")
    func confirmPageStaysPage() throws {
        var confirm = Self.toolbar()
        confirm.id = "confirm-page"
        confirm.label = nil
        #expect(BarGroup.strips(of: confirm, viewport: Self.viewport) == nil)
        let tree = Self.toolbarScreen(over: confirm)
        let stack = ScreenStack.build(roots: tree.roots, viewport: tree.viewport)
        #expect(stack.isBeneath(try Self.node("toolbar-cover-row-2", in: tree), in: tree.roots))

        var typed = confirm
        typed.native = .ios(IOSNativeAttributes(type: "Toolbar"))
        #expect(BarGroup.strips(of: typed, viewport: Self.viewport) != nil)
    }

    // MARK: Pages beneath

    @Test("the Toolbar group is no page, so the list is on the front: nothing is beneath and focus in its field takes text")
    func noPage() throws {
        let tree = Self.toolbarScreen(noteFocused: true)
        let stack = ScreenStack.build(roots: tree.roots, viewport: tree.viewport)
        #expect(stack.pages.isEmpty && stack.beneath.isEmpty)
        #expect(!stack.isBeneath(try Self.node("toolbar-cover-row-2", in: tree), in: tree.roots))
        #expect(TextFocus.read(tree) == .field(try Self.node("toolbar-cover-note", in: tree)))
    }

    @Test("a full-screen modal with something between its bars still covers the list and folds it beneath, and focus there stays covered")
    func modalStillCovers() throws {
        let tree = Self.toolbarScreen(noteFocused: true, over: Self.modal())
        let stack = ScreenStack.build(roots: tree.roots, viewport: tree.viewport)
        #expect(stack.beneath.map(\.under) == ["compose-modal"])
        #expect(stack.isBeneath(try Self.node("toolbar-cover-row-2", in: tree), in: tree.roots))
        #expect(TextFocus.read(tree) == .beneath(try Self.node("toolbar-cover-note", in: tree)))
    }

    @Test("describe-ui --summary lists the rows under the Toolbar group and folds the list only under a real modal")
    func summary() async throws {
        let rowHit: (UIPoint) -> UINode? = { _ in FakeUI.node(.button, id: "toolbar-cover-row-2", label: "Row 2", frame: Self.rowFrame) }
        let shown = try await OnScreenRuleTests.describe(["--summary"], on: Self.hit(Self.toolbarScreen(), answering: rowHit), device: Self.ios)
        #expect(!shown.contains("# beneath:"), "\(shown)")
        #expect(shown.contains("toolbar-cover-row-2"), "\(shown)")

        let folded = try await OnScreenRuleTests.describe(["--summary"], on: Self.hit(Self.toolbarScreen(over: Self.modal()), answering: { _ in Self.modal() }), device: Self.ios)
        #expect(folded.contains("# beneath:"), "\(folded)")
        #expect(folded.contains("under \"compose-modal\""), "\(folded)")
    }

    // MARK: Covers

    @Test("no candidate covers a row between the bars, while the Toolbar group still may over a row in its tab bar's strip")
    func candidates() throws {
        let tree = Self.toolbarScreen()
        let index = TreeIndex(roots: tree.roots)
        func candidates(_ id: String) throws -> [String?] {
            let row = try Self.node(id, in: tree)
            let point = try #require(row.frame?.center)
            return AccessibilityTargetResolver.coverCandidates(of: row, matched: row, at: point, viewport: Self.viewport, in: index).map(\.id)
        }
        #expect(try candidates("toolbar-cover-row-2").isEmpty)
        #expect(try candidates("toolbar-cover-row-12") == ["Toolbar"])
    }

    @Test("a tap on a row between the bars is sent, and one in the tab bar's strip where the hit-test finds the bar is refused")
    func taps() async throws {
        let toolbar = Self.toolbar()
        let backend = Self.hit(Self.toolbarScreen()) { point in
            Self.inBars(point) ? toolbar : FakeUI.node(.button, id: "toolbar-cover-row-2", label: "Row 2", frame: Self.rowFrame)
        }
        try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-2"], on: backend)
        #expect(backend.session.calls.count == 1)
        #expect(backend.hitTests == 0, "nothing drawn between the bars costs a hit-test")

        await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-12", "--fail-if-covered"], on: backend)
        }
        #expect(backend.session.calls.count == 1)
    }

    @Test("a hit-test answering with the Toolbar group between its bars says nothing, while in its tab bar's strip it is the cover")
    func hitOnGroup() throws {
        let tree = Self.toolbarScreen()
        let toolbar = Self.toolbar()
        #expect(try TapCoverTests.judge(tree, target: "toolbar-cover-row-2", hit: toolbar) == nil)
        let verdict = try #require(try TapCoverTests.judge(tree, target: "toolbar-cover-row-12", hit: toolbar))
        #expect(verdict.cover.id == "Toolbar" && verdict.isConfident && verdict.evidence == .hitTest)
        #expect(verdict.touchFrame == FakeUI.frame(0, 791, 402, 83))
    }

    @Test("a row half under the tab bar is tapped on the part above the bar, once a hit-test there finds it")
    func rowHalfUnderTabBar() async throws {
        var tree = Self.toolbarScreen()
        tree.roots[0].children[0].children[0].children[3].frame = FakeUI.frame(0, 770, 402, 44)
        let toolbar = Self.toolbar()
        let backend = Self.hit(tree) { point in
            Self.inBars(point) ? toolbar : FakeUI.node(.button, id: "toolbar-cover-row-12", label: "Row 12", frame: FakeUI.frame(0, 770, 402, 44))
        }
        try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-12"], on: backend)
        #expect(backend.session.calls.count == 1)
        #expect(backend.hitPoints.last == UIPoint(x: 201, y: 780.5))
    }

    @Test("a tap on a row under a real modal is refused, the hit-test finding the modal")
    func modalRefusesTap() async throws {
        let modal = Self.modal()
        let backend = Self.hit(Self.toolbarScreen(over: modal)) { _ in modal }
        let error = await #expect(throws: CLIError.self) {
            try await OnScreenRuleTests.tap(["--id", "toolbar-cover-row-2"], on: backend)
        }
        #expect(error?.reason == .targetCovered)
        #expect(backend.session.calls.isEmpty)
    }

    @Test("wait --id passes on a row between the bars, and holds on one under a real modal")
    func waits() async throws {
        let rowHit: (UIPoint) -> UINode? = { _ in FakeUI.node(.button, id: "toolbar-cover-row-2", label: "Row 2", frame: Self.rowFrame) }
        let clear = Self.hit(Self.toolbarScreen(), answering: rowHit)
        #expect(try await CoverOwnContentTests.wait(["--id", "toolbar-cover-row-2"], tree: Self.toolbarScreen(), device: Self.ios, backend: clear).met)

        let modal = Self.modal()
        let covered = Self.hit(Self.toolbarScreen(over: modal)) { _ in modal }
        #expect(try await !CoverOwnContentTests.wait(["--id", "toolbar-cover-row-2"], tree: Self.toolbarScreen(over: modal), device: Self.ios, backend: covered).met)
    }
}
