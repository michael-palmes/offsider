import CoreGraphics
import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid

/// The strip above an Android keyboard's keys, where an autofill chip can show an email the tree does not describe.
@Suite("Keyboard strip")
@MainActor
struct KeyboardStripTests {
    nonisolated static let gboard = KeyboardText.gboardPackage
    nonisolated static let portrait = UIFrame(x: 0, y: 0, width: 390, height: 844)
    nonisolated static let docked = UIFrame(x: 0, y: 590, width: 390, height: 254)

    static func view(
        _ description: String? = nil, text: String? = nil, id: String? = nil, className: String = "android.widget.FrameLayout", role: UIRole = .button,
        _ frame: UIFrame, children: [UINode] = []
    ) -> UINode {
        UINode(
            role: role, id: id, label: description ?? text, frame: frame,
            native: .android(AndroidNativeAttributes(className: className, resourceId: id, text: text, contentDescription: description)), children: children
        )
    }

    static func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> UIFrame {
        UIFrame(x: x, y: y, width: width, height: height)
    }

    /// Gboard's two rows of keys across `columns`, the first at `y`.
    static func keys(y: Double, columns: [Double] = [10, 60, 110, 160, 210, 260, 310, 350]) -> [UINode] {
        zip(columns, ["q", "w", "e", "r", "t", "y", "u", "i"]).enumerated().map { index, key in
            view(key.1, id: "\(gboard):id/key_pos_0_\(index)", frame(key.0, y, 30, 40))
        } + [view("Shift", id: "\(gboard):id/key_pos_shift", frame(columns[0], y + 60, 30, 40))]
    }

    static func root(_ children: [UINode], window: UIFrame, layer: Int = 2, package: String? = gboard) -> UINode {
        KeyboardText.hiding(UINode(
            role: .keyboard, label: "Keyboard", frame: UIFrame.union(of: children.compactMap(\.frame)) ?? window,
            native: .android(AndroidNativeAttributes(className: "android.widget.FrameLayout", package: package, windowLayer: layer)), children: children
        ))
    }

    /// The playground filling `screen` with a keyboard in `window`.
    static func tree(_ children: [UINode], window: UIFrame = docked, screen: UIFrame = portrait, package: String? = gboard) -> UITree {
        let app = UINode(role: .application, label: "OffsiderPlaygroundRN", frame: screen, native: .android(AndroidNativeAttributes(windowLayer: 1)))
        var tree = UITree(platform: .android, device: "emulator-5556", screen: KeyboardTextTests.screen, roots: [app, root(children, window: window, package: package)])
        tree.windows = [info("application", layer: 1, app.frame), info("inputMethod", layer: 2, window)]
        return tree
    }

    static func info(_ kind: String, layer: Int, _ bounds: UIFrame?) -> UIWindowInfo {
        UIWindowInfo(id: layer, kind: kind, layer: layer, title: kind == "application" ? "OffsiderPlaygroundRN" : "Keyboard", active: kind == "application", focused: kind == "application", package: nil, bounds: bounds)
    }

    static func masked(_ tree: UITree) throws -> ScreenCapture.MaskResult {
        try ScreenCapture.masking(try KeyboardTextTests.capture(), plan: MaskPlan(secure: true), tree: tree)
    }

    static func isBlack(_ result: ScreenCapture.MaskResult, _ x: Double, _ y: Double) -> Bool {
        ScreenshotMaskTests.point(result.capture.image, x, y) == ScreenshotMaskTests.black
    }

    // MARK: - A docked keyboard

    @Test("a chip listed with no text, or not listed at all, is painted with the whole strip, and the keys and the app stay", arguments: [true, false])
    func chipWithoutText(listed: Bool) throws {
        let chip = Self.view(nil, Self.frame(120, 598, 150, 28))
        let result = try Self.masked(Self.tree((listed ? [chip] : []) + Self.keys(y: 640)))

        #expect(result.painted[.keyboard] == 1)
        #expect(result.unproven == nil)
        for x in [2.0, 195, 387] {
            #expect(Self.isBlack(result, x, 592) && Self.isBlack(result, x, 637), "x \(x)")
            #expect(!Self.isBlack(result, x, 580), "the app above the keyboard, x \(x)")
        }
        #expect(!Self.isBlack(result, 25, 660) && !Self.isBlack(result, 25, 720))
    }

    @Test("recorded keyboards are painted from the window's top to the first row of keys, across the window, strip buttons included", arguments: [
        ("gboard-clipboard-chip.json", UIFrame(x: 0, y: 1372, width: 2076, height: 127)),
        ("samsung-keyboard-every-view.json", UIFrame(x: 0, y: 1360, width: 1080, height: 117)),
    ])
    func recorded(name: String, pixels: UIFrame) throws {
        let scale = Double(try KeyboardTextTests.dump(name).display.densityDpi) / 160
        let placement = KeyboardStrip.placement(in: try KeyboardTextTests.tree(name))
        let strip = try #require(placement.frames.first ?? nil)

        #expect(placement.frames.count == 1 && !placement.unplaced)
        #expect(abs(strip.x * scale - pixels.x) <= 1 && abs(strip.width * scale - pixels.width) <= 1, "\(strip)")
        #expect(abs(strip.y * scale - pixels.y) <= 1 && abs(strip.height * scale - pixels.height) <= 1, "\(strip)")
    }

    @Test("a keyboard whose keys start at its window's top has no strip, so nothing is painted and nothing is unproven")
    func noStrip() throws {
        let golden = try TreeGoldens.tree(of: TreeGoldens.Golden(platform: .android, screen: "text-input@keyboard"))
        #expect(KeyboardStrip.placement(in: golden) == KeyboardBar.Placement())

        let result = try Self.masked(Self.tree(Self.keys(y: 590)))
        #expect((result.painted[.keyboard] ?? 0) == 0)
        #expect(result.unproven == nil)
        #expect(!Self.isBlack(result, 25, 600))
    }

    @Test("a split keyboard's strip runs across the gap between its halves")
    func split() throws {
        let strip = KeyboardStrip.placement(in: Self.tree(Self.keys(y: 640, columns: [5, 40, 75, 110, 250, 285, 320, 355])))
        #expect(strip == KeyboardBar.Placement(frames: [Self.frame(0, 590, 390, 50)]))
    }

    @Test("a one-handed keyboard's strip runs across its whole window, past the keys")
    func oneHanded() {
        let strip = KeyboardStrip.placement(in: Self.tree(Self.keys(y: 640, columns: [5, 40, 75, 110, 145, 180, 215, 245])))
        #expect(strip == KeyboardBar.Placement(frames: [Self.frame(0, 590, 390, 50)]))
    }

    @Test("outside Gboard, one-character suggestions are never taken for the first row of keys", arguments: [["I"], ["I", "a", "A"]])
    func oneLetterSuggestions(words: [String]) {
        let suggestions = words.enumerated().map { Self.view($0.element, Self.frame(20 + Double($0.offset) * 120, 590, 100, 40)) }
        let strip = KeyboardStrip.placement(in: Self.tree(suggestions + Self.keys(y: 640), package: "com.example.keyboard"))
        #expect(strip == KeyboardBar.Placement(frames: [Self.frame(0, 590, 390, 50)]))
    }

    @Test("three one-letter suggestions each listed twice, as a wrapper and its text, are still not a row of keys")
    func suggestionsListedTwice() {
        let suggestions = ["a", "A", "à"].enumerated().map { index, word in
            let frame = Self.frame(20 + Double(index) * 120, 590, 100, 40)
            return Self.view(word, frame, children: [Self.view(text: word, className: "android.widget.TextView", role: .text, frame)])
        }
        let strip = KeyboardStrip.placement(in: Self.tree(suggestions + Self.keys(y: 640), package: "com.example.keyboard"))
        #expect(strip == KeyboardBar.Placement(frames: [Self.frame(0, 590, 390, 50)]))
    }

    @Test("outside Gboard, a number pad's first row of three stays visible")
    func numberPad() {
        let pad = ["1", "2", "3", "4", "5", "6"].enumerated().map { index, key in
            Self.view(key, Self.frame(10 + Double(index % 3) * 125, 640 + Double(index / 3) * 50, 115, 45))
        }
        let strip = KeyboardStrip.placement(in: Self.tree(pad, package: "com.example.keyboard"))
        #expect(strip == KeyboardBar.Placement(frames: [Self.frame(0, 590, 390, 50)]))
    }

    @Test("in landscape the strip follows the keyboard's window")
    func landscape() throws {
        let tree = Self.tree(
            Self.keys(y: 200, columns: [20, 120, 220, 320, 420, 520, 620, 760]), window: Self.frame(0, 150, 844, 240), screen: Self.frame(0, 0, 844, 390)
        )
        #expect(KeyboardStrip.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(0, 150, 844, 50)]))
    }

    // MARK: - A window that spans the screen

    nonisolated static let panel: [Double] = [80, 110, 140, 170, 200, 230, 260, 290]

    @Test("a floating keyboard in a window over the whole screen gets a band above its keys alone, reported as unproven")
    func floating() throws {
        let result = try Self.masked(Self.tree(Self.keys(y: 400, columns: Self.panel), window: Self.portrait))

        #expect(result.painted[.keyboard] == 1)
        #expect(result.unproven == "keyboard")
        #expect(Self.isBlack(result, 195, 340) && Self.isBlack(result, 195, 397) && Self.isBlack(result, 74, 370))
        #expect(!Self.isBlack(result, 195, 330) && !Self.isBlack(result, 60, 370) && !Self.isBlack(result, 340, 370))
        #expect(!Self.isBlack(result, 85, 420))
    }

    @Test("a floating keyboard that lists a button above its keys is painted from there, and proven")
    func floatingWithHeader() {
        let menu = Self.view("Open features menu", id: "\(Self.gboard):id/key_pos_header_access_points_menu", Self.frame(80, 320, 30, 30))
        let placement = KeyboardStrip.placement(in: Self.tree([menu] + Self.keys(y: 400, columns: Self.panel), window: Self.portrait))
        #expect(placement == KeyboardBar.Placement(frames: [Self.frame(72, 320, 256, 80)]))
    }

    @Test("a taller key in a floating keyboard's first row does not pass its band as proven")
    func floatingTallKey() {
        let tab = Self.view("Tab", Self.frame(80, 398, 30, 44))
        let row = Self.keys(y: 400, columns: Self.panel).dropFirst()
        let placement = KeyboardStrip.placement(in: Self.tree([tab] + row, window: Self.portrait))
        #expect(placement == KeyboardBar.Placement(frames: [Self.frame(72, 336, 256, 64)], unplaced: true))
    }

    @Test("Android's back button at the screen's edge never widens a floating keyboard's band")
    func floatingBackButton() {
        let back = Self.view("Back", id: "android:id/input_method_nav_back", Self.frame(0, 800, 40, 40))
        let placement = KeyboardStrip.placement(in: Self.tree(Self.keys(y: 400, columns: Self.panel) + [back], window: Self.portrait))
        #expect(placement == KeyboardBar.Placement(frames: [Self.frame(72, 336, 256, 64)], unplaced: true))
    }

    @Test("Gboard's stylus toolbar, with no keys to measure from, is painted alone, and the app beside it stays, reported as unproven")
    func toolbar() throws {
        let tree = try TreeGoldens.tree(of: TreeGoldens.Golden(platform: .android, screen: "batch-login-flow"))
        let placement = KeyboardStrip.placement(in: tree)
        let strip = try #require(placement.frames.first ?? nil)
        #expect(placement.frames.count == 1 && placement.unplaced)
        #expect(strip.x + strip.width < 80 && strip.height < 300, "\(strip)")
    }

    // MARK: - A keyboard that names nothing

    @Test("a keyboard that lists only containers, or only Android's back button, is painted whole")
    func namesNothing() throws {
        let containers = [Self.view(role: .group, Self.docked, children: [Self.view(role: .group, Self.frame(0, 590, 390, 40))])]
        let back = [Self.view("Back", id: "android:id/input_method_nav_back", Self.frame(10, 810, 40, 30))]
        for children in [containers, back, []] {
            #expect(KeyboardStrip.unread(in: Self.tree(children)) == [Self.docked])
        }
        #expect(Self.isBlack(try Self.masked(Self.tree(containers)), 195, 800))
    }

    @Test("a keyboard window over the whole screen that names nothing never blacks out the app: what it draws is painted, and the rest is unproven")
    func screenWideNamesNothing() throws {
        let back = Self.view("Back", id: "android:id/input_method_nav_back", Self.frame(10, 810, 40, 30))
        let panel = Self.view(role: .group, Self.frame(80, 400, 230, 200))
        let tree = Self.tree([Self.view(role: .group, Self.portrait, children: [panel]), back], window: Self.portrait)
        let result = try Self.masked(tree)

        #expect(result.painted[.keyboard] == 1 && result.unproven == "keyboard")
        #expect(Self.isBlack(result, 195, 500))
        #expect(!Self.isBlack(result, 195, 300) && !Self.isBlack(result, 25, 825))
    }

    @Test("an empty keyboard window over the whole screen beside one that was read leaves the app and the keys visible, reported as unproven")
    func emptyOverlay() throws {
        var tree = Self.tree(Self.keys(y: 640))
        tree.windows?.append(Self.info("inputMethod", layer: 3, Self.portrait))
        let result = try Self.masked(tree)

        #expect(result.unproven == "keyboard")
        #expect(Self.isBlack(result, 195, 610))
        #expect(!Self.isBlack(result, 195, 300) && !Self.isBlack(result, 25, 660))
    }

    @Test("a keyboard window over the whole screen with no views at all is painted whole, as before")
    func screenWideNoViews() {
        #expect(KeyboardStrip.unread(in: Self.tree([], window: Self.portrait)) == [Self.portrait])
    }

    @Test("of two keyboard windows, the one read keeps its keys and the one not read is painted whole")
    func twoKeyboards() {
        var tree = Self.tree(Self.keys(y: 640))
        let other = Self.frame(0, 100, 390, 60)
        tree.windows?.append(Self.info("inputMethod", layer: 3, other))
        #expect(KeyboardStrip.unread(in: tree) == [other])
        #expect(KeyboardStrip.placement(in: tree).frames == [Self.frame(0, 590, 390, 50)])
    }

    @Test("outside Gboard a key has a name of one character, never an emoji suggestion or a button's name")
    func rowKeys() {
        let rule = KeyboardText.Rule(Self.root([], window: Self.docked, package: "com.example.keyboard"))
        let isKey = { (name: String) in KeyboardStrip.isRowKey(Self.view(name, Self.frame(0, 0, 30, 40)), rule: rule) }
        #expect(isKey("q") && isKey("1") && isKey("é"))
        #expect(!isKey("🌟") && !isKey("Close") && !isKey(KeyboardText.marker))
    }

    // MARK: - Video

    static func refusal(_ children: [UINode], package: String? = gboard) -> String? {
        VideoMaskPolicy.keyboardTextRefusal(command: "record-video", in: tree(children, package: package))
    }

    @Test("an unnamed touch view beside a toolbar's named buttons, as Samsung Keyboard lists over a number pad, does not stop video")
    func videoStartsOverToolbar() throws {
        let buttons = ["Emojis", "Translation", "Clipboard", "Settings", "Expand toolbar"].enumerated().map { index, name in
            let frame = Self.frame(10 + Double(index) * 76, 595, 66, 40)
            return Self.view(role: .group, frame, children: [Self.view(name, frame)])
        }
        let touch = Self.view(nil, Self.frame(0, 590, 390, 50))
        let pad = ["1", "2", "3", "4", "5", "6"].enumerated().map { index, key in
            Self.view(key, Self.frame(10 + Double(index % 3) * 125, 640 + Double(index / 3) * 50, 115, 45))
        }
        #expect(Self.refusal(buttons + [touch] + pad, package: "com.example.keyboard") == nil)
        #expect(Self.isBlack(try Self.masked(Self.tree(buttons + [touch] + pad, package: "com.example.keyboard")), 195, 610))
    }

    @Test("known limit: video starts over a chip with no text in the tree, a touch target or a surface another process draws, which a screenshot paints")
    func videoStartsOverUnnamedChip() throws {
        let chip = Self.view(nil, Self.frame(120, 598, 150, 28))
        let surface = Self.view(className: "android.view.SurfaceView", role: .group, Self.frame(120, 598, 150, 28))
        for beside in [chip, surface] {
            #expect(Self.refusal([beside] + Self.keys(y: 640)) == nil)
            #expect(Self.isBlack(try Self.masked(Self.tree([beside] + Self.keys(y: 640))), 195, 610))
        }
    }

    @Test("known limit: video refuses over a keyboard with no views at all, and starts over one that lists only containers, which a screenshot paints whole")
    func videoOverKeyboardThatNamesNothing() {
        let containers = Self.view(role: .group, Self.docked, children: [Self.view(role: .group, Self.frame(0, 590, 390, 40))])
        #expect(Self.refusal([])?.contains("Close the keyboard") == true)
        #expect(Self.refusal([containers]) == nil)
    }

    @Test("video still starts over keys alone, an empty strip and a strip of named buttons, and an unnamed key among the rows does not stop it")
    func videoStartsOverPlainKeyboard() {
        let menu = Self.view("Open features menu", id: "\(Self.gboard):id/key_pos_header_access_points_menu", Self.frame(10, 595, 40, 40))
        let holder = Self.view(className: "android.widget.HorizontalScrollView", role: .scrollView, Self.frame(60, 595, 250, 40))
        let named = Self.view(nil, Self.frame(0, 595, 390, 40), children: [Self.view("Close", Self.frame(10, 595, 40, 40))])
        let unnamedKey = Self.view(nil, Self.frame(100, 700, 60, 40))
        #expect(Self.refusal(Self.keys(y: 590)) == nil)
        #expect(Self.refusal(Self.keys(y: 640)) == nil)
        #expect(Self.refusal([menu, holder] + Self.keys(y: 640) + [unnamedKey]) == nil)
        #expect(Self.refusal([named] + Self.keys(y: 640).map { Self.view($0.label, $0.frame!) }, package: "com.example.keyboard") == nil)
    }
}
