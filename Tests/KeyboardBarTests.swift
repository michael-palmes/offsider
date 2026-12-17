import CoreGraphics
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// The bar iOS draws beside the keys, in the shapes read from iOS 27.2 simulators (an iPhone in portrait and landscape, an iPad docked and floating); every suggestion is invented.
@Suite("iOS keyboard bar", .personOutput)
@MainActor
struct KeyboardBarTests {
    static let suggestions = ["Avery Example", "avery@example.com", "0400 000 000"]

    /// One element in the key set idb and the device runner send.
    static func element(
        _ type: String, id: String? = nil, label: String? = nil, value: String? = nil,
        _ frame: (x: Double, y: Double, width: Double, height: Double), focused: Bool = false, _ children: [[String: Any]] = []
    ) -> [String: Any] {
        var element: [String: Any] = [
            "type": type, "frame": ["x": frame.x, "y": frame.y, "width": frame.width, "height": frame.height], "children": children,
        ]
        if let id { element["AXUniqueId"] = id }
        if let label { element["AXLabel"] = label }
        if let value { element["AXValue"] = value }
        if focused { element["focused"] = true }
        return element
    }

    static func tree(width: Double, height: Double, _ children: [[String: Any]]) throws -> UITree {
        let app = element("Application", label: "Playground", (0, 0, width, height), children)
        let data = try JSONSerialization.data(withJSONObject: [app])
        return UITree(platform: .ios, device: "IOS-UDID", roots: try IOSAccessibilityMapping.tree(fromJSON: data).roots)
    }

    static func field(_ frame: (x: Double, y: Double, width: Double, height: Double), focused: Bool = true) -> [String: Any] {
        element("TextField", id: "note-field", value: "Dear Av", frame, focused: focused)
    }

    /// The bar as a simulator lists it: a page that scrolls taller than the screen, then one cell per suggestion.
    static func bar(_ frame: (x: Double, y: Double, width: Double, height: Double), cells: [String] = suggestions) -> [String: Any] {
        let cell = frame.width / Double(max(cells.count, 1))
        return element("Group", id: "SystemInputAssistantView", frame, [
            element("Group", id: "CenterPageView", frame, [
                element("Group", (frame.x, -35, frame.width, 1244), [element("ScrollArea", frame)]),
                element("Group", label: "Typing Predictions", frame, cells.enumerated().map { index, text in
                    element("Button", label: text, (frame.x + Double(index) * cell, frame.y, cell, frame.height))
                }),
            ]),
        ])
    }

    /// The keys group of an iOS 27 simulator: no Keyboard element, buttons for keys, the Return key reading `returnKey` and named for it, as iOS 27.2 names `Done` and `Search`.
    static func keys(_ frame: (x: Double, y: Double, width: Double, height: Double), returnKey: String = "return", returnID: String? = nil) -> [String: Any] {
        element("Group", id: "UIKeyboardLayoutStar Preview", frame, [
            element("Button", label: "q", (frame.x + 4, frame.y + 7, 41, 56)),
            element("Button", id: "shift", label: "shift", (frame.x + 4, frame.y + 119, 53, 56)),
            element("Button", id: returnID ?? returnKey.trimmingCharacters(in: .whitespaces).capitalized, label: returnKey, (frame.x + frame.width - 106, frame.y + 175, 103, 56)),
        ])
    }

    static func area(_ frame: (x: Double, y: Double, width: Double, height: Double)) -> [String: Any] {
        element("Group", id: "inputView", frame)
    }

    static func portrait(bar shown: Bool = true, returnKey: String = "return") throws -> UITree {
        try tree(width: 420, height: 912, [
            field((16, 180, 388, 34)),
            area(shown ? (0, 565, 420, 347) : (0, 592, 420, 320)),
        ] + (shown ? [bar((0, 565, 420, 44))] : []) + [keys((0, 609, 420, 245), returnKey: returnKey)])
    }

    /// Every string the tree carries, as output, selectors and the cache could read it.
    static func texts(_ tree: UITree) -> [String] {
        tree.roots.flatMap { $0.flattened() }.flatMap { node -> [String?] in
            guard case .ios(let attributes) = node.native else { return [node.label, node.value] }
            return [node.label, node.value, attributes.title, attributes.help, attributes.hint]
        }.compactMap { $0 }
    }

    static func frame(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> UIFrame {
        UIFrame(x: x, y: y, width: width, height: height)
    }

    // MARK: - Trees

    @Test("a mapped tree holds no suggestion: the bar's cells read as hidden, keys and the app's own text stay")
    func mappingHidesSuggestions() throws {
        let tree = try Self.portrait()
        let texts = Self.texts(tree)

        #expect(!texts.contains { text in Self.suggestions.contains { text.contains($0) } })
        #expect(texts.contains("Dear Av"))
        #expect(texts.contains("q") && texts.contains("return"))
        let bar = try #require(tree.roots[0].flattened().first { $0.id == "SystemInputAssistantView" })
        #expect(bar.frame == Self.frame(0, 565, 420, 44))
        let cells = bar.flattened().filter { $0.role == .button }
        #expect(cells.map(\.label) == [KeyboardText.marker, KeyboardText.marker, KeyboardText.marker])
        #expect(cells.map(\.frame?.x) == [0, 140, 280])
    }

    @Test("describe-ui counts the hidden cells once each, and the cache copy holds none of their text")
    func countsAndCache() throws {
        let tree = try Self.portrait()

        #expect(tree.redacted().redaction?.keyboard == 3)
        let cached = tree.redacted(scope: .cache)
        #expect(!Self.texts(cached).contains { text in Self.suggestions.contains { text.contains($0) } })
    }

    @Test("a tree with no bar is left as it was read")
    func noBarNoChange() throws {
        let tree = try Self.portrait(bar: false)

        #expect(!Self.texts(tree).contains(KeyboardText.marker))
        #expect(tree.redacted().redaction?.keyboard == 0)
    }

    @Test("a point read's answer has no parents, so it is hidden by where the last whole read put the bar")
    func pointAnswer() throws {
        let tree = try Self.portrait()
        let bars = KeyboardBar.frames(in: tree.roots)
        let cell = FakeUI.node(.button, label: "Avery Example", frame: Self.frame(0, 565, 140, 44))
        let key = FakeUI.node(.button, label: "q", frame: Self.frame(4, 616, 41, 56))

        #expect(bars == [Self.frame(0, 565, 420, 44)])
        #expect(KeyboardBar.hiding(cell, inside: bars).label == KeyboardText.marker)
        #expect(KeyboardBar.hiding(key, inside: bars).label == "q")
        #expect(KeyboardBar.hiding(cell, inside: []).label == "Avery Example")
    }

    /// The keyboard as the XCUITest runner's snapshot lists it (read from the runner on an iOS 27.2 simulator): the bar under the same id, and a Keyboard element that starts below it.
    static func runnerKeyboard(bar shown: Bool, returnKey: String = "return") -> [[String: Any]] {
        let rows = element("Keyboard", (0, 609, 420, 245), [
            element("Other", id: "UIKeyboardLayoutStar Preview", (0, 609, 420, 245), [
                element("Key", label: "Padding-Left", (0, 609, 0, 0)),
                element("Key", label: "q", (4, 616, 41, 56)),
                element("Button", id: "shift", label: "shift", (4, 728, 53, 56)),
                element("Button", id: "Return", label: returnKey, (314, 784, 103, 56)),
            ]),
        ])
        let cells = element("Other", id: "SystemInputAssistantView", (0, 565, 420, 44), [
            element("Other", label: "Typing Predictions", (0, 565, 420, 44), suggestions.enumerated().map { index, text in
                element("Button", label: text, (Double(index) * 140, 565, 140, 44))
            }),
        ])
        return [
            element("Other", id: "inputView", shown ? (0, 565, 420, 347) : (0, 592, 420, 320)),
            element("Other", (0, 565, 420, 347), (shown ? [cells] : []) + [rows]),
            element("Other", (0, 609, 420, 303), [element("Button", label: "Emoji", (2, 843, 80, 68))]),
        ]
    }

    @Test("the runner's snapshot, as a device sends it, hides the same bar, keeps keys and buttons, and paints the bar alone")
    func runnerSnapshot() throws {
        let tree = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34))] + Self.runnerKeyboard(bar: true))
        let labels = tree.roots[0].flattened().compactMap(\.label)

        #expect(labels == ["Playground", KeyboardText.marker, KeyboardText.marker, KeyboardText.marker, KeyboardText.marker, "Padding-Left", "q", "shift", "return", "Emoji"])
        #expect(KeyboardBar.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(0, 565, 420, 44)]))
        #expect(tree.redacted().redaction?.keyboard == 3)
    }

    @Test("the runner's snapshot of a keyboard with no bar paints nothing and hides nothing")
    func runnerSnapshotNoBar() throws {
        let tree = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34))] + Self.runnerKeyboard(bar: false))

        #expect(KeyboardBar.placement(in: tree).isEmpty)
        #expect(!Self.texts(tree).contains(KeyboardText.marker))
    }

    @Test("a keyboard element that spans a bar it does not name hides what it holds above its keys, and all of it when it lists no keys")
    func wholeKeyboard() throws {
        let cells = Self.element("Other", label: "Typing Predictions", (0, 500, 390, 45), Self.suggestions.enumerated().map { index, text in
            Self.element("Other", label: text, (Double(index) * 130, 500, 130, 45))
        })
        let rows = [
            Self.element("Key", label: "q", (4, 552, 36, 46)),
            Self.element("Button", id: "shift", label: "shift", (4, 660, 46, 46)),
            Self.element("Button", label: "Dictate", (330, 790, 50, 50)),
        ]
        let standard = try Self.tree(width: 390, height: 844, [Self.element("Keyboard", (0, 500, 390, 344), [cells] + rows)])
        let foreign = try Self.tree(width: 390, height: 844, [Self.element("Keyboard", (0, 500, 390, 344), [
            Self.element("Button", label: "Avery Example", (0, 500, 130, 45)), Self.element("Button", label: "q", (4, 552, 36, 46)),
        ])])

        let labels = standard.roots[0].flattened().compactMap(\.label)
        #expect(labels == ["Playground", KeyboardText.marker, KeyboardText.marker, KeyboardText.marker, KeyboardText.marker, "q", "shift", "Dictate"])
        #expect(KeyboardBar.placement(in: standard) == KeyboardBar.Placement(frames: [Self.frame(0, 500, 390, 52)], unplaced: true))
        #expect(foreign.roots[0].flattened().compactMap(\.label) == ["Playground", KeyboardText.marker, KeyboardText.marker])
        #expect(KeyboardBar.placement(in: foreign) == KeyboardBar.Placement(frames: [Self.frame(0, 500, 390, 344)]))
    }

    // MARK: - Placement

    @Test("a listed bar is painted where it is: portrait, landscape, an iPad docked and floating")
    func listedBar() throws {
        let landscape = try Self.tree(width: 912, height: 420, [
            Self.field((84, 127, 744, 36)), Self.area((0, 196, 912, 224)), Self.bar((117, 196, 678, 44)), Self.keys((117, 240, 678, 177)),
        ])
        let docked = try Self.tree(width: 820, height: 1180, [
            Self.field((16, 229, 788, 36)), Self.area((0, 843, 820, 337)), Self.bar((0, 843, 820, 55)), Self.keys((0, 898, 820, 279)),
        ])
        let floating = try Self.tree(width: 820, height: 1180, [
            Self.field((16, 229, 788, 36)), Self.bar((250, 683, 320, 44)), Self.keys((250, 727, 320, 225)),
        ])

        #expect(KeyboardBar.placement(in: try Self.portrait()) == KeyboardBar.Placement(frames: [Self.frame(0, 565, 420, 44)]))
        #expect(KeyboardBar.placement(in: landscape) == KeyboardBar.Placement(frames: [Self.frame(117, 196, 678, 44)]))
        #expect(KeyboardBar.placement(in: docked) == KeyboardBar.Placement(frames: [Self.frame(0, 843, 820, 55)]))
        #expect(KeyboardBar.placement(in: floating) == KeyboardBar.Placement(frames: [Self.frame(250, 683, 320, 44)]))
    }

    @Test("a bar with no suggestions yet is painted too, as one can arrive between the read and the capture")
    func emptyBar() throws {
        let tree = try Self.tree(width: 420, height: 912, [
            Self.field((16, 180, 388, 34)), Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44), cells: []), Self.keys((0, 609, 420, 245)),
        ])

        #expect(KeyboardBar.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(0, 565, 420, 44)]))
    }

    @Test("keys with no bar, and a keyboard area that leaves no room for one, paint nothing")
    func provenAbsent() throws {
        #expect(KeyboardBar.placement(in: try Self.portrait(bar: false)).isEmpty)
    }

    @Test("a keyboard area that reaches a bar's height above the keys with no bar listed is painted as a band, unplaced")
    func bandInsideArea() throws {
        let tree = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34)), Self.area((0, 565, 420, 347)), Self.keys((0, 609, 420, 245))])

        #expect(KeyboardBar.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(0, 565, 420, 44)], unplaced: true))
    }

    @Test("keys with neither a bar nor a keyboard area, as a floating keyboard lists them, get a band above the keys, unplaced")
    func bandAboveKeys() throws {
        let floating = try Self.tree(width: 820, height: 1180, [Self.field((16, 229, 788, 36)), Self.keys((250, 727, 320, 225))])
        let atTop = try Self.tree(width: 912, height: 420, [Self.keys((117, 40, 678, 177))])

        #expect(KeyboardBar.placement(in: floating) == KeyboardBar.Placement(frames: [Self.frame(250, 663, 320, 64)], unplaced: true))
        #expect(KeyboardBar.placement(in: atTop) == KeyboardBar.Placement(frames: [Self.frame(117, 0, 678, 40)], unplaced: true))
    }

    @Test("a text field still in focus with no keys on screen paints nothing: after the keyboard went, keys parked below; a bar listed with no frame still gets a band")
    func focusWithoutKeys() throws {
        let none = try Self.tree(width: 820, height: 1180, [Self.field((16, 229, 788, 36))])
        let belowScreen = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34)), Self.keys((0, 912, 420, 245))])
        let unframedBar = FakeUI.tree(width: 420, height: 912, [
            FakeUI.node(.textField, id: "note-field", frame: Self.frame(16, 180, 388, 34), state: UIState(focused: true)),
            FakeUI.node(.group, id: "SystemInputAssistantView", frame: nil),
        ])

        #expect(KeyboardBar.placement(in: none).isEmpty)
        #expect(KeyboardBar.placement(in: belowScreen).isEmpty)
        #expect(KeyboardBar.placement(in: unframedBar) == KeyboardBar.Placement(frames: [Self.frame(0, 816, 420, 96)], unplaced: true))
    }

    @Test("a hardware keyboard's bar that is listed is painted where it is, not as a band")
    func hardwareBarListed() throws {
        let tree = try Self.tree(width: 820, height: 1180, [Self.field((16, 229, 788, 36)), Self.bar((150, 1110, 520, 55))])

        #expect(KeyboardBar.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(150, 1110, 520, 55)]))
    }

    @Test("no keyboard and no field in focus paints nothing: a bar left below the screen, a field without focus, an Android tree")
    func nothingToPaint() throws {
        let parked = try Self.tree(width: 420, height: 912, [
            Self.field((16, 180, 388, 34), focused: false), Self.bar((0, 912, 420, 44)), Self.keys((0, 956, 420, 245)),
        ])
        let android = FakeUI.tree(platform: .android, [
            FakeUI.node(.textField, id: "note-field", frame: Self.frame(16, 180, 388, 34), state: UIState(focused: true), platform: .android),
        ])

        #expect(KeyboardBar.placement(in: parked).isEmpty)
        #expect(KeyboardBar.placement(in: android).isEmpty)
    }

    @Test("a field in focus on a screen with no size and no keys paints nothing and withholds nothing")
    func noViewport() {
        let field = FakeUI.node(.textField, id: "note-field", frame: Self.frame(16, 180, 388, 34), state: UIState(focused: true))
        let tree = UITree(platform: .ios, device: "IOS-UDID", roots: [field])

        #expect(KeyboardBar.placement(in: tree).isEmpty)
    }

    // MARK: - Captures

    static func fakeBar(cells: [String] = suggestions) -> UINode {
        FakeUI.node(.group, id: "SystemInputAssistantView", frame: frame(0, 500, 390, 44), children: cells.enumerated().map { index, text in
            FakeUI.node(.button, label: text, frame: frame(Double(index) * 130, 500, 130, 44))
        })
    }

    static func fakeKeys() -> UINode {
        FakeUI.node(.keyboard, id: "UIKeyboardLayoutStar Preview", frame: frame(0, 544, 390, 245), children: [
            FakeUI.node(.button, label: "q", frame: frame(4, 551, 36, 56)),
        ])
    }

    @Test("screenshot paints the whole bar as one keyboard mask and leaves the keys and the app's own bar above it")
    func screenshotPaintsBar() async throws {
        let done = FakeUI.node(.button, id: "form-done", label: "Done", frame: Self.frame(320, 460, 60, 36))
        let backend = try ScreenshotMaskTests.backend([done, Self.fakeBar(), Self.fakeKeys()])
        let shot = try await ScreenshotMaskTests.capture(["--json"], on: backend, environment: [:])
        defer { try? FileManager.default.removeItem(atPath: shot.path) }

        #expect(shot.report.maskedBy?[.keyboard] == 1)
        #expect(shot.report.maskUnproven == nil)
        #expect(ScreenshotMaskTests.point(shot.image, 5, 502) == ScreenshotMaskTests.black)
        #expect(ScreenshotMaskTests.point(shot.image, 385, 542) == ScreenshotMaskTests.black)
        #expect(ScreenshotMaskTests.point(shot.image, 350, 478) == ScreenshotMaskTests.white)
        #expect(ScreenshotMaskTests.point(shot.image, 20, 580) == ScreenshotMaskTests.white)
        #expect(backend.treeReads == 1)
    }

    @Test("a keyboard with no bar listed and no keyboard area gets a band, reported as maskUnproven keyboard with one warning")
    func screenshotBand() async throws {
        let backend = try ScreenshotMaskTests.backend([Self.fakeKeys()])
        let capture = ConsoleCapture()
        let shot = try await Console.$current.withValue(AgentOutputTests.agentConsole(capture)) {
            try await ScreenshotMaskTests.capture(["--json"], on: backend, environment: [:])
        }
        defer { try? FileManager.default.removeItem(atPath: shot.path) }

        #expect(shot.report.maskedBy?[.keyboard] == 1)
        #expect(shot.report.maskUnproven == "keyboard")
        #expect(shot.report.jsonLine().contains(#""maskUnproven":"keyboard""#))
        #expect(ScreenshotMaskTests.point(shot.image, 195, 500) == ScreenshotMaskTests.black)
        #expect(ScreenshotMaskTests.point(shot.image, 195, 470) == ScreenshotMaskTests.white)
        let warnings = capture.err.split(separator: "\n").filter { $0.contains("(maskUnproven)") }
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("a band was painted") == true && warnings.first?.contains("offsider keyboard hide") == true, "\(capture.err)")
    }

    @Test("with password masking turned off the bar is not painted, as on Android")
    func screenshotUnmasked() async throws {
        let backend = try ScreenshotMaskTests.backend([Self.fakeBar(), Self.fakeKeys()])
        let shot = try await ScreenshotMaskTests.capture(["--json"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: shot.path) }

        #expect(shot.report.maskedBy == nil)
        #expect(ScreenshotMaskTests.point(shot.image, 5, 502) == ScreenshotMaskTests.white)
    }

    @Test("a field left in focus after the keyboard went leaves the button at the bottom unpainted, with no maskUnproven")
    func focusAfterKeyboardWent() async throws {
        let field = FakeUI.node(.textField, id: "note-field", value: "Dear Av", frame: Self.frame(16, 200, 358, 44), state: UIState(focused: true))
        let next = FakeUI.node(.button, id: "next-button", label: "Next", frame: Self.frame(16, 780, 358, 50))
        let backend = try ScreenshotMaskTests.backend([field, next])
        let capture = ConsoleCapture()
        let shot = try await Console.$current.withValue(AgentOutputTests.agentConsole(capture)) {
            try await ScreenshotMaskTests.capture(["--json"], on: backend, environment: [:])
        }
        defer { try? FileManager.default.removeItem(atPath: shot.path) }

        #expect(shot.report.maskedBy?[.keyboard] == nil)
        #expect(shot.report.maskUnproven == nil)
        #expect(ScreenshotMaskTests.point(shot.image, 195, 805) == ScreenshotMaskTests.white)
        #expect(!capture.err.contains("maskUnproven"))
    }

    @Test("a capture with no keyboard up reads the tree once and paints nothing for it")
    func noKeyboardNoCost() async throws {
        let label = FakeUI.node(.text, label: "Welcome", frame: Self.frame(20, 100, 200, 20))
        let backend = try ScreenshotMaskTests.backend([label])
        let shot = try await ScreenshotMaskTests.capture(["--json"], on: backend, environment: [:])
        defer { try? FileManager.default.removeItem(atPath: shot.path) }

        #expect(shot.report.maskedBy?[.keyboard] == nil)
        #expect(shot.report.maskUnproven == nil)
        #expect(backend.treeReads == 1)
    }

    // MARK: - Video

    @Test("video refuses while the bar shows, with suggestions or none, and names a keyboard it cannot place")
    func videoRefuses() throws {
        let shown = FakeUI.tree(width: 390, height: 844, [Self.fakeBar(), Self.fakeKeys()])
        let empty = FakeUI.tree(width: 390, height: 844, [Self.fakeBar(cells: []), Self.fakeKeys()])
        let unplaced = FakeUI.tree(width: 390, height: 844, [Self.fakeKeys()])
        let none = FakeUI.tree(width: 390, height: 844, [FakeUI.node(.text, label: "Welcome", frame: Self.frame(20, 100, 200, 20))])

        #expect(VideoMaskPolicy.keyboardTextRefusal(command: "record-video", in: shown)?.contains("shows suggestions") == true)
        #expect(VideoMaskPolicy.keyboardTextRefusal(command: "record-video", in: empty)?.contains("shows suggestions") == true)
        #expect(VideoMaskPolicy.keyboardTextRefusal(command: "record-video", in: unplaced)?.contains("cannot be placed") == true)
        #expect(VideoMaskPolicy.keyboardTextRefusal(command: "record-video", in: none) == nil)
    }

    // MARK: - Hiding the keyboard

    @Test("the keyboard's own way out is found in an app's Done bar that rides above the suggestions, never in Return")
    func doneAboveSuggestions() throws {
        let done = Self.element("Button", id: "form-done", label: "Done", (331, 523, 63, 36))
        let withBar = try Self.tree(width: 420, height: 912, [
            Self.field((16, 180, 388, 34)), done, Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245)),
        ])
        let lowDone = Self.element("Button", id: "form-done", label: "Done", (331, 550, 63, 36))
        let withoutBar = try Self.tree(width: 420, height: 912, [
            Self.field((16, 180, 388, 34)), lowDone, Self.area((0, 592, 420, 320)), Self.keys((0, 609, 420, 245)),
        ])

        #expect(KeyboardHide.step(in: withBar) == .control(UIPoint(x: 362.5, y: 541)))
        #expect(KeyboardHide.step(in: withoutBar) == .control(UIPoint(x: 362.5, y: 568)))
        #expect(KeyboardHide.step(in: try Self.portrait()) == .noWayOut)
    }

    @Test("an iPad's hide key is the way out; Android sends Back only over docked keys; no keyboard sends nothing")
    func steps() throws {
        let hideKey = FakeUI.node(.button, label: "Hide keyboard", frame: Self.frame(720, 1096, 98, 63))
        let pad = FakeUI.tree(width: 820, height: 1180, [
            FakeUI.node(.keyboard, id: "UIKeyboardLayoutStar Preview", frame: Self.frame(0, 898, 820, 279), children: [hideKey]),
        ])
        let docked = UITree(platform: .android, device: "emulator-5554", roots: [
            FakeUI.node(.application, frame: Self.frame(0, 0, 411, 914), platform: .android),
            FakeUI.node(.keyboard, frame: Self.frame(0, 600, 411, 314), platform: .android, children: [
                FakeUI.node(.button, label: "q", frame: Self.frame(4, 620, 400, 280), platform: .android),
            ]),
        ])
        let toolbar = UITree(platform: .android, device: "emulator-5554", roots: [
            FakeUI.node(.application, frame: Self.frame(0, 0, 411, 914), platform: .android),
            FakeUI.node(.keyboard, frame: Self.frame(300, 860, 100, 40), platform: .android, children: [
                FakeUI.node(.button, label: "Open features menu", frame: Self.frame(300, 860, 40, 40), platform: .android),
            ]),
        ])

        #expect(KeyboardHide.step(in: pad) == .control(UIPoint(x: 769, y: 1127.5)))
        #expect(KeyboardHide.step(in: docked) == .back)
        #expect(KeyboardHide.step(in: toolbar) == .absent)
        #expect(KeyboardHide.step(in: FakeUI.tree([])) == .absent)
    }

    @Test("empty space can be offered beside a bar whose page scrolls taller than the screen")
    func outsidePointPastBar() throws {
        let tree = try Self.portrait()
        let point = try #require(KeyboardHide.outsidePoint(in: tree, tried: []))

        #expect(point.y < 565)
        #expect(!Self.frame(16, 180, 388, 34).contains(point))
    }

    /// What `Keyboard.hide` sent over scripted trees, and what it reported.
    struct HideRun {
        var outcome: Result<Keyboard.Outcome, Error>
        var sent: [String]
        var taps: [UIPoint]
        var drags: [KeyboardHide.Drag]
        var reads: Int
        var seconds: TimeInterval
        var details: InputDetails

        var failure: CLIError? {
            if case .failure(let error) = outcome { return error as? CLIError }
            return nil
        }
    }

    /// Runs `Keyboard.hide` over scripted trees: `after` is read once something was sent. Time passes only in its sleeps, and each read costs `readCost` seconds.
    static func hide(before: UITree, after: UITree, tapOutside: Bool = false, readCost: TimeInterval = 0) async throws -> HideRun {
        try await hide(tapOutside: tapOutside, readCost: readCost) { $0.isEmpty ? before : after }
    }

    /// Runs `Keyboard.hide` with `screen` giving the tree each read finds, from what was sent so far (`own`, `tap`, `drag`).
    static func hide(tapOutside: Bool = false, readCost: TimeInterval = 0, lands: ((UIPoint, UITree) async -> Bool)? = nil, screen: ([String]) -> UITree) async throws -> HideRun {
        var sent: [String] = []
        var taps: [UIPoint] = []
        var drags: [KeyboardHide.Drag] = []
        var reads = 0
        var spent: TimeInterval = 0
        let details = InputDetails()
        let scripted = ScriptedClock()
        let clock = PollClock(now: { scripted.now + spent }, sleep: scripted.poll.sleep)
        let outcome: Result<Keyboard.Outcome, Error>
        do {
            outcome = .success(try await Keyboard.hide(
                tapOutside: tapOutside, device: "IOS-UDID",
                read: {
                    reads += 1
                    spent += readCost
                    return screen(sent)
                },
                ownWayOut: { _ in sent.append("own") },
                tap: { point, _ in
                    sent.append("tap")
                    taps.append(point)
                },
                drag: { path, _ in
                    sent.append("drag")
                    drags.append(path)
                },
                lands: lands,
                details: details,
                clock: clock
            ))
        } catch {
            outcome = .failure(error)
        }
        return HideRun(outcome: outcome, sent: sent, taps: taps, drags: drags, reads: reads, seconds: scripted.now + spent, details: details)
    }

    @Test("on a simulator, keys with no way out of their own get a tap on empty space a hit-test proves clear, never one that lands on something")
    func simulatorFallsBackToSafeTaps() async throws {
        let up = try Self.portrait()
        let down = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34))])
        var checked: [UIPoint] = []
        let run = try await Self.hide(lands: { point, _ in
            checked.append(point)
            return checked.count > 1
        }) { $0.isEmpty ? up : down }

        #expect((try? run.outcome.get()) == .hidden(.tap, after: []))
        #expect(run.sent == ["tap"] && run.drags.isEmpty, "the drag stays behind --tap-outside")
        #expect(checked.count == 2 && run.taps == [checked[1]], "the spot that landed on something got no tap")
    }

    @Test("on a simulator with no spot clear of every control, nothing is sent and the error names --tap-outside")
    func simulatorWithNoSafeSpotSendsNothing() async throws {
        let up = try Self.portrait()
        let run = try await Self.hide(lands: { _, _ in false }) { _ in up }

        #expect(run.sent.isEmpty)
        let failure = try #require(run.failure)
        #expect(failure.reason == .stateNotReached)
        #expect(failure.hint?.contains("--tap-outside") == true)
    }

    @Test("with no hit-test, as on an iPhone, keys with no way out still send nothing without --tap-outside")
    func noHitTestNoFallback() async throws {
        let up = try Self.portrait()
        let run = try await Self.hide { _ in up }

        #expect(run.sent.isEmpty)
        #expect(run.failure?.reason == .stateNotReached)
    }

    @Test("--tap-outside on a simulator skips a spot that lands on something too")
    func tapOutsideHitTests() async throws {
        let up = try Self.portrait()
        let run = try await Self.hide(tapOutside: true, lands: { _, _ in false }) { _ in up }

        #expect(run.taps.isEmpty)
    }

    @Test("a hit lands on nothing only on the window or an unlabelled layer")
    func landsOnNothing() {
        #expect(KeyboardHide.landsOnNothing(FakeUI.node(.window, frame: Self.frame(0, 0, 420, 912))))
        #expect(KeyboardHide.landsOnNothing(FakeUI.node(.group, frame: Self.frame(0, 0, 420, 400))))
        #expect(!KeyboardHide.landsOnNothing(nil))
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.button, label: "Country", frame: Self.frame(16, 300, 388, 44))))
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.text, label: "Country", frame: Self.frame(16, 300, 388, 44))), "a row's text can open a picker")
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "row-3", frame: Self.frame(16, 300, 388, 44))))

        let screen = Self.frame(0, 0, 420, 912)
        #expect(KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "keyboard-bar-screen", frame: Self.frame(0, 116, 420, 479)), viewport: screen), "a screen's root with an id is empty space")
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "keyboard-bar-screen", frame: Self.frame(0, 116, 420, 479))), "with no screen size, an id still refuses")
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "row-3", frame: Self.frame(16, 300, 388, 44)), viewport: screen))
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "card", frame: Self.frame(0, 300, 420, 160)), viewport: screen), "a full-width card is not a screen")
        #expect(!KeyboardHide.landsOnNothing(FakeUI.node(.group, id: "panel", label: "Filters", frame: Self.frame(0, 116, 420, 479)), viewport: screen), "a labelled panel can act")
    }

    /// A form under SwiftUI's screen-sized `Toolbar` group, as a simulator lists it: the hit-test answers the group anywhere between its bars.
    static func toolbarForm() throws -> UITree {
        try tree(width: 420, height: 912, [
            element("Group", id: "toolbar-form-screen", (0, 0, 420, 912), [
                field((16, 180, 388, 34)),
                element("StaticText", label: "Delivery notes", (16, 400, 388, 30)),
                element("Group", id: "toolbar-form-row", (0, 450, 420, 60), [element("Group", (0, 450, 420, 60))]),
            ]),
            element("Group", id: "Toolbar", label: "Toolbar", (0, 0, 420, 912), [
                element("Button", id: "toolbar-form-close", label: "Close", (16, 62, 44, 44)),
                element("Heading", label: "Form", (170, 72, 80, 24)),
                element("Button", label: "Form Tab", (24, 862, 170, 50)),
            ]),
            area((0, 565, 420, 347)),
            keys((0, 609, 420, 245)),
        ])
    }

    static func toolbarGroup(in tree: UITree) throws -> UINode {
        try #require(tree.roots.flatMap { $0.flattened() }.first { $0.id == "Toolbar" })
    }

    @Test("a hit on a Toolbar group between its bars is judged by what lies beneath it; on a bar, or over text, it is not empty space")
    func toolbarGapLandsOnWhatIsBeneath() throws {
        let tree = try Self.toolbarForm()
        let toolbar = try Self.toolbarGroup(in: tree)

        #expect(KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 210, y: 300), in: tree), "the screen's own root lies beneath")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 210, y: 410), in: tree), "the text beneath can open something")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 210, y: 80), in: tree), "the top bar draws there")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 210, y: 880), in: tree), "the tab bar draws there")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 38, y: 195), in: tree), "the field beneath takes the touch")
        #expect(!KeyboardHide.landsOnNothing(toolbar, at: UIPoint(x: 210, y: 480), in: tree), "an empty layer inside a row is still the row")

        var unknown = toolbar
        unknown.frame = Self.frame(0, 0, 420, 600)
        #expect(!KeyboardHide.landsOnNothing(unknown, at: UIPoint(x: 210, y: 300), in: tree), "a labelled group the tree does not hold still refuses")
        #expect(!KeyboardHide.landsOnNothing(nil, at: UIPoint(x: 210, y: 300), in: tree))
    }

    @Test("keys with no way out under a Toolbar group get a tap between its bars, clear of the text beneath")
    func toolbarFormGetsATap() async throws {
        let up = try Self.toolbarForm()
        let toolbar = try Self.toolbarGroup(in: up)
        let down = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34), focused: false)])
        var checked: [UIPoint] = []
        let run = try await Self.hide(lands: { point, tree in
            checked.append(point)
            return KeyboardHide.landsOnNothing(toolbar, at: point, in: tree)
        }) { $0.isEmpty ? up : down }

        #expect((try? run.outcome.get()) == .hidden(.tap, after: []))
        let tap = try #require(run.taps.first)
        #expect(tap.y > 106 && tap.y < 565, "between the bars and above the keys")
        #expect(!Self.frame(16, 400, 388, 30).contains(tap))
        #expect(checked.last == tap)
    }

    @Test("keyboard hide sends nothing with no keyboard, and reports hidden once its own way out worked")
    func hideOutcomes() async throws {
        let none = FakeUI.tree([])
        let done = Self.element("Button", id: "form-done", label: "Done", (331, 523, 63, 36))
        let up = try Self.tree(width: 420, height: 912, [done, Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245))])

        let absent = try await Self.hide(before: none, after: none)
        #expect(try absent.outcome.get() == .absent)
        #expect(absent.sent.isEmpty)
        #expect(absent.details.value == "absent" && absent.details.tried.isEmpty)
        let hidden = try await Self.hide(before: up, after: none)
        #expect(try hidden.outcome.get() == .hidden(.doneBar, after: []))
        #expect(hidden.sent == ["own"])
        #expect(hidden.details.value == "hidden" && hidden.details.tried == ["done-bar"] && hidden.details.worked == "done-bar")
    }

    @Test("keyboard hide fails with state_not_reached and sends nothing when the keyboard has no way out, unless --tap-outside")
    func hideWithoutWayOut() async throws {
        let up = try Self.portrait()

        let refused = try await Self.hide(before: up, after: FakeUI.tree([]))
        #expect(refused.sent.isEmpty)
        let failure = try #require(refused.failure)
        #expect(failure.reason == .stateNotReached)
        #expect(failure.hint == "offsider keyboard hide --tap-outside --device IOS-UDID")
        #expect(failure.userFacingDescription.contains("no hide key or Done bar, so nothing was sent"))
        #expect(refused.details.tried.isEmpty)

        let tapped = try await Self.hide(before: up, after: FakeUI.tree([]), tapOutside: true)
        #expect(try tapped.outcome.get() == .hidden(.tap, after: []))
        #expect(tapped.sent == ["tap"])
    }

    @Test("--tap-outside never spends a try on the hide key the own way out already pressed")
    func tapOutsideSkipsTheHideKey() async throws {
        let hideKey = FakeUI.node(.button, label: "Hide keyboard", frame: Self.frame(720, 1096, 98, 63))
        let pad = FakeUI.tree(width: 820, height: 1180, [
            FakeUI.node(.keyboard, id: "UIKeyboardLayoutStar Preview", frame: Self.frame(0, 898, 820, 279), children: [hideKey]),
        ])
        var taps: [UIPoint] = []
        _ = try? await Keyboard.hide(
            tapOutside: true, device: "IOS-UDID", read: { pad }, ownWayOut: { _ in }, tap: { point, _ in taps.append(point) }, drag: { _, _ in }, clock: ScriptedClock().poll
        )

        #expect(taps.count == 3)
        #expect(taps.allSatisfy { !Self.frame(720, 1096, 98, 63).contains($0) }, "\(taps)")
    }

    @Test("a tap the iOS keyboard covers names keyboard hide when the keyboard has a way out, and only then")
    func tapHintNamesKeyboardHide() throws {
        let device = DeviceID(rawValue: "IOS-UDID", platform: .ios)
        let done = Self.element("Button", id: "form-done", label: "Done", (331, 523, 63, 36))
        let withDone = try Self.tree(width: 420, height: 912, [done, Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245))])

        let offered = Tap.keyboardCoverError(selector: "id=save", at: (x: 200, y: 700), device: device, tree: withDone)
        let plain = Tap.keyboardCoverError(selector: "id=save", at: (x: 200, y: 700), device: device, tree: try Self.portrait())

        #expect(offered.hint == "offsider keyboard hide --device IOS-UDID")
        #expect(offered.userFacingDescription.contains("`offsider keyboard hide`"))
        #expect(plain.hint == "offsider describe-ui --summary --device IOS-UDID")
        #expect(!plain.userFacingDescription.contains("keyboard hide"))

        let doneKey = try Self.tree(width: 420, height: 912, [
            Self.field((16, 180, 388, 34)), Self.area((0, 592, 420, 320)),
            Self.element("Group", id: "UIKeyboardLayoutStar Preview", (0, 609, 420, 245), [Self.element("Button", id: "Return", label: "done", (314, 784, 103, 56))]),
        ])
        #expect(Tap.keyboardCoverError(selector: "id=save", at: (x: 200, y: 700), device: device, tree: doneKey).hint == "offsider describe-ui --summary --device IOS-UDID")
    }

    @Test("a bar inside a device's keyboard element is found for point answers too")
    func nestedBarFrames() throws {
        let tree = try Self.tree(width: 390, height: 844, [Self.element("Keyboard", (0, 500, 390, 344), [
            Self.bar((0, 500, 390, 45)), Self.element("Key", label: "q", (4, 552, 36, 46)),
        ])])

        #expect(KeyboardBar.frames(in: tree.roots) == [Self.frame(0, 500, 390, 45)])
        #expect(KeyboardBar.placement(in: tree) == KeyboardBar.Placement(frames: [Self.frame(0, 500, 390, 45)]))
    }

    @Test("the wait for the keys to go is 1.5 s by the clock, however fast or slow a read is")
    func waitIsOnAClock() async throws {
        let done = Self.element("Button", id: "form-done", label: "Done", (331, 523, 63, 36))
        let up = try Self.tree(width: 420, height: 912, [done, Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245))])

        let instant = try await Self.hide(before: up, after: up)
        let slow = try await Self.hide(before: up, after: up, readCost: 0.7)

        // One read to judge, then reads until the deadline: every 0.25 s when a read is free, every 0.95 s when it costs 0.7 s.
        #expect(instant.reads == 1 + 7)
        #expect(instant.seconds == 1.5)
        #expect(slow.reads == 1 + 2)
        #expect(slow.seconds < 0.7 + 1.5 + 0.7 + 0.25)
        #expect(instant.sent == ["own"] && slow.sent == ["own"])
    }

    @Test("--tap-outside stops after three taps that leave the keyboard up")
    func tapOutsideGivesUp() async throws {
        let up = try Self.portrait()

        let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
        #expect(stuck.sent == ["tap", "tap", "tap"])
        let failure = try #require(stuck.failure)
        #expect(failure.reason == .stateNotReached)
        #expect(failure.userFacingDescription.contains("still up after 3 taps on empty space. Close it in the app."))
        #expect(failure.hint == "offsider describe-ui --summary --device IOS-UDID")
    }

    // MARK: - Return keys, the order of tries and the drag

    /// The Return key in `keys((0, 609, 420, 245))` and in the runner's keyboard.
    static let returnFrame = frame(314, 784, 103, 56)

    @Test("a Return key that reads done, in any case, is never pressed, on a simulator's keys or a device's")
    func doneKeyNeverPressed() async throws {
        for label in ["done", "Done", " DONE "] {
            let simulator = try Self.portrait(returnKey: label)
            let device = try Self.tree(width: 420, height: 912, [Self.field((16, 180, 388, 34))] + Self.runnerKeyboard(bar: true, returnKey: label))
            for up in [simulator, device] {
                #expect(KeyboardHide.step(in: up) == .noWayOut)
                let refused = try await Self.hide(before: up, after: FakeUI.tree([]))
                #expect(refused.sent.isEmpty, "\(label)")
                #expect(refused.failure?.reason == .stateNotReached)
                let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
                #expect(stuck.taps.allSatisfy { !Self.returnFrame.contains($0) }, "\(label): \(stuck.taps)")
            }
        }
    }

    @Test("a Return key that reads search, go, send, join, next, continue, route or return is never pressed, whatever its case")
    func otherReturnKeysNeverPressed() async throws {
        for label in ["search", "Search", "GO", "send", "Join", "next", "Continue", "ROUTE", "return", "Return", "emergency call"] {
            let up = try Self.portrait(returnKey: label)

            let refused = try await Self.hide(before: up, after: FakeUI.tree([]))
            #expect(refused.sent.isEmpty, "\(label)")
            #expect(refused.failure?.reason == .stateNotReached)

            let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
            #expect(!stuck.taps.isEmpty && stuck.taps.allSatisfy { !Self.returnFrame.contains($0) }, "\(label): \(stuck.taps)")
        }
    }

    @Test("a Done outside the keys and the app's bar is never pressed: in the form, in a header, behind the keys, or a key with another id")
    func doneElsewhereNeverPressed() async throws {
        let keys = Self.element("Group", id: "UIKeyboardLayoutStar Preview", (0, 609, 420, 245), [
            Self.element("Button", label: "q", (4, 616, 41, 56)),
            Self.element("Button", id: "toolbar-done", label: "done", (150, 784, 100, 56)),
            Self.element("Button", id: "Return", label: "go", (314, 784, 103, 56)),
        ])
        let up = try Self.tree(width: 420, height: 912, [
            Self.element("Button", id: "header-done", label: "Done", (340, 50, 60, 44)),
            Self.field((16, 180, 388, 34)),
            Self.element("Button", label: "Done", (16, 300, 120, 44)),
            Self.element("Button", label: "Done", (16, 700, 120, 44)),
            Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), keys,
        ])

        #expect(KeyboardHide.step(in: up) == .noWayOut)
        let run = try await Self.hide(before: up, after: FakeUI.tree([]))
        #expect(run.sent.isEmpty)
    }

    /// A form that scrolls, as React Native lays one out: the scroll view runs under the keys and holds the field in focus, a second field and a button; an app's Done bar rides above the keys when `doneBar`.
    static func form(doneBar: Bool = true, returnKey: String = "done") throws -> UITree {
        try tree(width: 420, height: 912, [
            element("ScrollView", id: "form-scroll", (0, 100, 420, 812), [
                element("TextField", id: "name-field", (16, 140, 388, 34), focused: true),
                element("TextField", id: "code-field", (16, 200, 388, 34)),
                element("Button", id: "continue", label: "Continue", (16, 400, 388, 48)),
            ]),
        ] + (doneBar ? [element("Button", id: "form-done", label: "Done", (331, 523, 63, 36))] : [])
            + [area((0, 565, 420, 347)), bar((0, 565, 420, 44)), keys((0, 609, 420, 245), returnKey: returnKey)])
    }

    @Test("tries go in order, the own way out, taps, then one drag, never the done Return key, and the result lists each one tried")
    func orderOfTries() async throws {
        let up = try Self.form()
        let none = FakeUI.tree([])

        let refused = try await Self.hide(before: up, after: up)
        #expect(refused.sent == ["own"] && refused.taps.isEmpty)
        #expect(refused.details.tried == ["done-bar"] && refused.details.worked == nil)
        #expect(refused.failure?.userFacingDescription.contains("still up after its Done bar. Pass --tap-outside to try empty space and a drag") == true)
        #expect(refused.failure?.hint == "offsider keyboard hide --tap-outside --device IOS-UDID")

        let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
        #expect(stuck.sent == ["own", "tap", "tap", "tap", "drag"])
        #expect(stuck.details.tried == ["done-bar", "tap", "tap", "tap", "drag"] && stuck.details.worked == nil)
        #expect(Set(stuck.taps.map { "\($0.x),\($0.y)" }).count == 3, "\(stuck.taps)")
        #expect(stuck.taps.allSatisfy { !Self.returnFrame.contains($0) }, "\(stuck.taps)")
        #expect(stuck.failure?.userFacingDescription.contains(
            "still up after its Done bar, 3 taps on empty space and a drag up on the form. Close it in the app."
        ) == true, "\(String(describing: stuck.failure?.userFacingDescription))")
        #expect(stuck.failure?.hint == "offsider describe-ui --summary --device IOS-UDID")

        let dragged = try await Self.hide(tapOutside: true) { $0.last == "drag" ? none : up }
        #expect(try dragged.outcome.get() == .hidden(.drag(.form), after: [.doneBar, .tap, .tap, .tap]))
        #expect(dragged.details.tried.last == "drag" && dragged.details.worked == "drag")
        #expect(KeyboardHide.hidden(by: .drag(.form), after: [.doneBar, .tap, .tap, .tap])
            == "dragged up on the form, after its Done bar and 3 taps on empty space; the form may have scrolled")
    }

    @Test("--tap-outside ends with one slow drag up on the scroll view that holds the field, clear of fields, controls and keys, over a larger one")
    func dragOnTheFieldsScrollView() async throws {
        let up = try Self.tree(width: 420, height: 912, [
            Self.element("ScrollView", id: "promo-scroll", (0, 0, 420, 290), [Self.element("Image", label: "Banner", (0, 0, 420, 290))]),
            Self.element("ScrollView", id: "form-scroll", (0, 300, 420, 612), [
                Self.field((16, 330, 388, 34)),
                Self.element("Button", id: "next", label: "Next", (16, 520, 388, 44)),
            ]),
            Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245)),
        ])

        let path = try #require(KeyboardHide.drag(in: up))
        #expect(path.surface == .form)
        #expect(Self.frame(0, 300, 420, 265).contains(path.start), "\(path)")
        #expect(!Self.frame(0, 314, 420, 66).contains(path.start) && !Self.frame(16, 520, 388, 44).contains(path.start), "\(path)")
        #expect(path.end.x == path.start.x && path.start.y - path.end.y == 120)

        let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
        #expect(stuck.drags == [path])
        #expect(stuck.sent.last == "drag" && stuck.sent.filter { $0 == "drag" }.count == 1)
    }

    @Test("with no scroll view holding the field, the drag goes on the largest list above the keys, below its rows; with none on screen there is no drag")
    func dragOnTheList() async throws {
        let results = Self.element("Table", id: "results", (0, 110, 420, 802), [
            Self.element("Cell", label: "Result one", (0, 110, 420, 44)),
            Self.element("Cell", label: "Result two", (0, 154, 420, 44)),
        ])
        let up = try Self.tree(width: 420, height: 912, [
            Self.element("SearchField", id: "search", (16, 60, 388, 36), focused: true), results,
            Self.area((0, 565, 420, 347)), Self.bar((0, 565, 420, 44)), Self.keys((0, 609, 420, 245), returnKey: "search"),
        ])

        let path = try #require(KeyboardHide.drag(in: up))
        #expect(path.surface == .list)
        #expect(path.start.y > 198 && path.start.y < 565, "\(path)")
        let stuck = try await Self.hide(before: up, after: up, tapOutside: true)
        #expect(stuck.details.tried.last == "drag")
        #expect(stuck.failure?.userFacingDescription.contains("and a drag up on the list. Close it in the app.") == true)

        #expect(KeyboardHide.drag(in: try Self.portrait()) == nil)
        let plain = try await Self.hide(before: try Self.portrait(), after: try Self.portrait(), tapOutside: true)
        #expect(plain.drags.isEmpty)
    }

    @Test("a React Native search list drags through the empty layers listed over the whole screen, as the keyboard's window is")
    func dragThroughLayers() async throws {
        let list = Self.element("Group", id: "results-list", (0, 155, 390, 689), [
            Self.element("ScrollView", (0, 155, 390, 689), [
                Self.element("StaticText", label: "Alpha Row", (16, 155, 358, 45)),
                Self.element("Slider", label: "Vertical scroll bar, 1 page", (357, 155, 30, 641)),
            ]),
        ])
        let keyboardWindow = Self.element("Group", (0, 0, 390, 844), [
            Self.area((0, 543, 390, 301)),
            Self.keys((0, 560, 390, 226), returnKey: "search"),
        ])
        let up = try Self.tree(width: 390, height: 844, [
            Self.element("TextField", id: "search-field", value: "alp", (16, 107, 358, 40), focused: true), list, keyboardWindow,
        ])

        let path = try #require(KeyboardHide.drag(in: up))
        #expect(path.surface == .list)
        #expect(path.start.y > 200 && path.start.y < 543, "\(path)")
    }

    @Test("the drag moves slowly and holds still before it lifts, so a list stops rather than flings")
    func dragStopsBeforeLift() throws {
        let event = try Keyboard.dragEvent(from: (210, 505), to: (210, 385))
        guard case .composite(let events) = event else {
            Issue.record("not a composite: \(event)")
            return
        }
        var moves: [(y: Double, after: TimeInterval)] = []
        var pause: TimeInterval = 0
        for step in events {
            switch step {
            case .delay(let seconds): pause += seconds
            case .touch(.down, _, let y):
                moves.append((y, pause))
                pause = 0
            default: break
            }
        }
        #expect(events.first == .touch(direction: .down, x: 210, y: 505) && events.last == .touch(direction: .up, x: 210, y: 385))
        #expect(moves.map(\.after).reduce(0, +) >= 0.5)
        let last = try #require(moves.last), previous = moves[moves.count - 2]
        #expect(abs(last.y - previous.y) / last.after < 50)
        #expect(pause >= 0.1)
    }

    @Test("Android is unchanged: Back over docked keys, then taps with --tap-outside, never a done key or a drag")
    func androidUnchanged() async throws {
        let docked = UITree(platform: .android, device: "emulator-5554", roots: [
            FakeUI.node(.application, frame: Self.frame(0, 0, 411, 914), platform: .android, children: [
                FakeUI.node(.scrollView, frame: Self.frame(0, 80, 411, 834), platform: .android, children: [
                    FakeUI.node(.textField, id: "name-field", frame: Self.frame(16, 120, 379, 48), state: UIState(focused: true), platform: .android),
                ]),
            ]),
            FakeUI.node(.keyboard, frame: Self.frame(0, 600, 411, 314), platform: .android, children: [
                FakeUI.node(.button, label: "q", frame: Self.frame(4, 620, 300, 280), platform: .android),
                FakeUI.node(.button, label: "Done", frame: Self.frame(310, 840, 97, 60), platform: .android),
            ]),
        ])
        let gone = UITree(platform: .android, device: "emulator-5554", roots: [FakeUI.node(.application, frame: Self.frame(0, 0, 411, 914), platform: .android)])

        #expect(KeyboardHide.drag(in: docked) == nil)
        let hidden = try await Self.hide(before: docked, after: gone)
        #expect(try hidden.outcome.get() == .hidden(.back, after: []) && hidden.sent == ["own"])
        let refused = try await Self.hide(before: docked, after: docked)
        #expect(refused.sent == ["own"] && refused.details.tried == ["back"])
        #expect(refused.failure?.userFacingDescription.contains("still up after Back. Pass --tap-outside to try empty space, or") == true)
        let stuck = try await Self.hide(before: docked, after: docked, tapOutside: true)
        #expect(stuck.sent.first == "own" && stuck.sent.dropFirst().allSatisfy { $0 == "tap" } && stuck.drags.isEmpty)
        #expect(stuck.taps.allSatisfy { !Self.frame(310, 840, 97, 60).contains($0) })
    }

    @Test("--json lists each way tried in order and the one that worked, and a failure still lists what was tried")
    func hideJSON() async throws {
        let line = InputReport(command: "keyboard", target: "hide", dispatched: .yes, value: "hidden", tried: ["done-bar", "tap"], worked: "tap").jsonLine()
        #expect(line.contains(#""value":"hidden","tried":["done-bar","tap"],"worked":"tap","elapsedMs""#), "\(line)")
        #expect(!InputReport(command: "keyboard", target: "hide", dispatched: .no, value: "absent").jsonLine().contains("tried"))

        let up = try Self.portrait()
        let (capture, error) = await InputJSONTests.reporting(json: true) { details in
            _ = try await Keyboard.hide(
                tapOutside: true, device: "IOS-UDID", read: { up }, ownWayOut: { _ in }, tap: { _, _ in }, drag: { _, _ in }, details: details, clock: ScriptedClock().poll
            )
        }
        #expect(error is ReportedFailure)
        let json = try InputJSONTests.object(capture.out.trimmingCharacters(in: .newlines))
        #expect(json["tried"] as? [String] == ["tap", "tap", "tap"])
        #expect(json["worked"] == nil && json["ok"] as? Bool == false)
    }
}
