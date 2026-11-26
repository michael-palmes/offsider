import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// A target's own content never covers it, a view that draws nothing never hides drawn text, a cover shows only inside its scroll view, and a wait holds under a full-screen view a hit-test finds on top.
@Suite("Cover judge: own content, undrawn views, clipping and veils")
@MainActor
struct CoverOwnContentTests {
    static let ios = DeviceID(rawValue: "fake-device", platform: .ios)
    static let android = DeviceID(rawValue: "emulator-5554", platform: .android)

    static func androidNode(
        _ role: UIRole, id: String? = nil, label: String? = nil, text: String? = nil, className: String = "android.view.ViewGroup", _ frame: UIFrame, order: Int,
        children: [UINode] = []
    ) -> UINode {
        var node = FakeUI.node(role, id: id, label: label, frame: frame, platform: .android, drawingOrder: order, children: children)
        if case .android(var attributes) = node.native {
            attributes.className = className
            attributes.text = text
            node.native = .android(attributes)
        }
        return node
    }

    static func wait(_ arguments: [String], tree: UITree, device: DeviceID, backend: FakeDeviceBackend? = nil) async throws -> WaitOutcome {
        let route = DeviceRouter.Route(backend: backend ?? FakeDeviceBackend(platform: device.platform, trees: [tree]), device: device)
        return try await Wait.parse(arguments + ["--timeout", "0", "--device", device.rawValue]).evaluate(on: route, logger: OffsiderLogger(), clock: ScriptedClock().poll)
    }

    // MARK: Own content beside the target

    /// A card as a simulator lists a React Native one: its group childless, its text flat beside it, filling it.
    static func flatCard(badge: Bool = false) -> UITree {
        FakeUI.tree([
            FakeUI.node(.group, id: "promo-card", frame: FakeUI.frame(16, 150, 370, 98)),
            FakeUI.node(.text, label: "Finish setting up", frame: FakeUI.frame(16, 150, 370, 35)),
            FakeUI.node(.text, label: "Add a photo and a short note", frame: FakeUI.frame(16, 185, 370, 63)),
        ] + (badge ? [FakeUI.node(.text, id: "badge", label: "New", frame: FakeUI.frame(180, 190, 40, 18))] : []))
    }

    @Test("a labelled card's own text is no cover candidate, so it costs no hit-test; other text in its place, or a narrow label, still is")
    func labelledCardCandidates() throws {
        func candidates(_ extra: UINode?) throws -> [String?] {
            var tree = Self.flatCard()
            tree.roots[0].children[0].label = "Finish setting up. Add a photo and a short note"
            if let extra { tree.roots[0].children.append(extra) }
            let index = TreeIndex(roots: tree.roots)
            let card = try #require(index.nodes.first { $0.id == "promo-card" })
            return AccessibilityTargetResolver.coverCandidates(of: card, matched: card, at: UIPoint(x: 200, y: 199), viewport: try #require(tree.viewport), in: index)
                .map(\.label)
        }
        #expect(try candidates(nil).isEmpty)
        #expect(try candidates(FakeUI.node(.text, id: "badge", label: "New", frame: FakeUI.frame(180, 190, 40, 18))) == ["New"])
        #expect(try candidates(FakeUI.node(.text, label: "Something else entirely", frame: FakeUI.frame(16, 185, 370, 63))) == ["Something else entirely"])
    }

    @Test("a field's own wrapper button, in the field's own frame, is no cover on either platform")
    func ownWrapper() async throws {
        let ios = FakeUI.tree([
            FakeUI.node(.textField, id: "amount", frame: FakeUI.frame(16, 260, 370, 52)),
            FakeUI.node(.button, label: "NZ$, 0.00", frame: FakeUI.frame(16, 260, 370, 52)),
        ])
        let wrapper = FakeUI.node(.button, label: "NZ$, 0.00", frame: FakeUI.frame(16, 260, 370, 52))
        #expect(try TapCoverTests.judge(ios, target: "amount", hit: wrapper) == nil)

        let android = FakeUI.tree(platform: .android, width: 400, height: 800, [
            Self.androidNode(.textField, id: "amount", className: "android.widget.EditText", FakeUI.frame(16, 260, 370, 52), order: 1),
            Self.androidNode(.button, label: "NZ$, 0.00", FakeUI.frame(16, 260, 370, 52), order: 2),
        ])
        #expect(try await Self.wait(["--id", "amount"], tree: android, device: Self.android).met)
    }

    @Test("a full-screen scrim over a screen-sized group is a cover, not the group's wrapper")
    func scrimIsNoWrapper() throws {
        let tree = FakeUI.tree([
            FakeUI.node(.group, id: "screen-root", frame: FakeUI.frame(0, 0, 402, 874)),
            FakeUI.node(.button, id: "scrim", label: "Dismiss", frame: FakeUI.frame(0, 0, 402, 874)),
        ])
        let index = TreeIndex(roots: tree.roots)
        let root = try #require(index.nodes.first { $0.id == "screen-root" })
        let scrim = try #require(index.nodes.first { $0.id == "scrim" })
        #expect(!OwnContent.isOwn(scrim, of: root, in: index, stack: ScreenStack.build(index, viewport: try #require(tree.viewport))))
    }

    @Test("a control of another size over a field is still a cover, and so is another field in its place")
    func notAWrapper() throws {
        let bigger = FakeUI.tree([
            FakeUI.node(.textField, id: "amount", frame: FakeUI.frame(16, 260, 370, 52)),
            FakeUI.node(.button, label: "Dismiss", frame: FakeUI.frame(0, 200, 402, 200)),
        ])
        #expect(try TapCoverTests.judge(bigger, target: "amount", hit: FakeUI.node(.button, label: "Dismiss", frame: FakeUI.frame(0, 200, 402, 200)))?.isConfident == true)
        let field = FakeUI.tree([
            FakeUI.node(.textField, id: "amount", frame: FakeUI.frame(16, 260, 370, 52)),
            FakeUI.node(.textField, id: "next-amount", label: "Amount", frame: FakeUI.frame(16, 260, 370, 52)),
        ])
        let next = FakeUI.node(.textField, id: "next-amount", label: "Amount", frame: FakeUI.frame(16, 260, 370, 52))
        #expect(try TapCoverTests.judge(field, target: "amount", hit: next) != nil)
    }

    // MARK: A view that draws nothing

    /// An amount's error text with a larger empty touch area named only for accessibility drawn over it, as React Native lists a transparent `Pressable`.
    static func ghostOverError(ghostText: String? = nil, ghostClass: String = "android.widget.Button") -> UITree {
        FakeUI.tree(platform: .android, width: 400, height: 800, [
            Self.androidNode(.text, id: "amount-error", label: "The smallest amount is 10", text: "The smallest amount is 10", className: "android.widget.TextView",
                             FakeUI.frame(16, 324, 380, 24), order: 1),
            Self.androidNode(.button, id: "ghost", label: "Amount help", text: ghostText, className: ghostClass, FakeUI.frame(0, 310, 400, 52), order: 2),
        ])
    }

    @Test("drawn text under a view that draws nothing is on screen for wait and assert; a tap there still meets the view")
    func undrawnViewOverText() async throws {
        for ghostClass in ["android.widget.Button", "android.view.ViewGroup"] {
            let waited = try await Self.wait(["--id", "amount-error"], tree: Self.ghostOverError(ghostClass: ghostClass), device: Self.android)
            #expect(waited.met, "\(ghostClass): \(waited.reason)")
        }
        #expect(try await !Self.wait(["--id", "amount-error"], tree: Self.ghostOverError(ghostClass: "android.widget.ImageButton"), device: Self.android).met)
        let gone = try await Self.wait(["--id", "amount-error", "--gone"], tree: Self.ghostOverError(), device: Self.android)
        #expect(!gone.met, "the text shows, so it is not gone")

        let backend = FakeDeviceBackend(platform: .android, trees: [Self.ghostOverError()])
        let error = await #expect(throws: CLIError.self) {
            try await TypeIntoTests.quiet {
                try await Tap.parse(["--id", "amount-error", "--no-settle", "--device", Self.android.rawValue])
                    .execute(on: DeviceRouter.Route(backend: backend, device: Self.android), progress: nil, logger: OffsiderLogger())
            }
        }
        #expect(error?.reason == .targetCovered && error?.coveredBy?.id == "ghost")
    }

    @Test("a view that draws its own text over the error still covers it")
    func drawnViewOverText() async throws {
        let waited = try await Self.wait(["--id", "amount-error"], tree: Self.ghostOverError(ghostText: "Help"), device: Self.android)
        #expect(!waited.met)
    }

    // MARK: Clipping to scroll views

    /// A sheet's close button in its header, and a list beside it whose row, scrolled past the list's edge, Android reports unclipped over the button.
    static func scrolledRowOverHeader(horizontal: Bool) -> UITree {
        let list = horizontal ? FakeUI.frame(0, 80, 300, 60) : FakeUI.frame(0, 140, 400, 600)
        let row = horizontal ? FakeUI.frame(280, 80, 120, 60) : FakeUI.frame(0, 60, 400, 100)
        let close = horizontal ? FakeUI.frame(320, 92, 64, 36) : FakeUI.frame(320, 92, 64, 36)
        return FakeUI.tree(platform: .android, width: 400, height: 800, [
            Self.androidNode(.button, id: "sheet-close", label: "Close", FakeUI.frame(close.x, close.y, close.width, close.height), order: 1),
            Self.androidNode(.scrollView, id: "asset-list", className: "android.widget.ScrollView", list, order: 2, children: [
                Self.androidNode(.checkbox, id: "asset-1", label: "Asset 1", className: "android.widget.CheckBox", row, order: 1),
            ]),
        ])
    }

    @Test("a row scrolled past its list's edge, up or sideways, does not cover a button outside the list", arguments: [false, true])
    func scrolledRowDoesNotCover(horizontal: Bool) async throws {
        let tree = Self.scrolledRowOverHeader(horizontal: horizontal)
        let waited = try await Self.wait(["--id", "sheet-close"], tree: tree, device: Self.android)
        #expect(waited.met, "\(waited.reason)")
        let index = TreeIndex(roots: tree.roots)
        let close = try #require(index.nodes.first { $0.id == "sheet-close" })
        let viewport = try #require(tree.viewport)
        let point = try #require(close.frame?.center)
        #expect(AccessibilityTargetResolver.coverCandidates(of: close, matched: close, at: point, viewport: viewport, in: index).isEmpty)
    }

    // MARK: A full-screen view over the target

    /// A first screen under the app's splash, as a simulator lists a React Native one: the splash's group childless and screen-sized, its text flat beside it.
    static func underSplash(splash: Bool) -> UITree {
        FakeUI.tree([
            FakeUI.node(.button, id: "welcome-start", label: "Get started", frame: FakeUI.frame(16, 700, 370, 50)),
        ] + (splash ? [
            FakeUI.node(.group, id: "app-splash", frame: FakeUI.frame(0, 0, 402, 874)),
            FakeUI.node(.text, label: "Getting things ready", frame: FakeUI.frame(100, 430, 202, 20)),
        ] : []))
    }

    @Test("on a simulator a wait holds while a hit-test finds the app's full-screen view over the element, and passes once it goes")
    func waitHoldsUnderSplash() async throws {
        let covered = HitTestingFakeBackend(trees: [Self.underSplash(splash: true)])
        let splash = FakeUI.node(.group, id: "app-splash", frame: FakeUI.frame(0, 0, 402, 874))
        covered.hits = { _ in splash }
        let waited = try await Self.wait(["--id", "welcome-start"], tree: Self.underSplash(splash: true), device: Self.ios, backend: covered)
        #expect(!waited.met)
        #expect(covered.hitTests >= 1)

        let clear = HitTestingFakeBackend(trees: [Self.underSplash(splash: false)])
        #expect(try await Self.wait(["--id", "welcome-start"], tree: Self.underSplash(splash: false), device: Self.ios, backend: clear).met)
        #expect(clear.hitTests == 0, "a screen with no full-screen view costs no hit-test")
    }

    @Test("a hit-test that finds the element itself under such a view lets the wait pass")
    func waitPassesWhenHitFindsTarget() async throws {
        let backend = HitTestingFakeBackend(trees: [Self.underSplash(splash: true)])
        backend.hits = { _ in FakeUI.node(.button, id: "welcome-start", label: "Get started", frame: FakeUI.frame(16, 700, 370, 50)) }
        #expect(try await Self.wait(["--id", "welcome-start"], tree: Self.underSplash(splash: true), device: Self.ios, backend: backend).met)
    }
}
