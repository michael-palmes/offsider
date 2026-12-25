import CoreGraphics
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Screenshot masks", .personOutput)
@MainActor
struct ScreenshotMaskTests {
    static let device = DeviceID(rawValue: "fake-device", platform: .ios)
    static let screen = UIScreenInfo(width: 390, height: 844, scale: 3, rotation: .portrait)
    static let black: [UInt8] = [0, 0, 0]
    static let white: [UInt8] = [255, 255, 255]

    static func whitePNG() throws -> Data {
        try ScreenImage.encode(TestImages.make(width: 1170, height: 2532, background: 255), as: .png)
    }

    nonisolated static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        }
        return Array(bytes.prefix(3))
    }

    /// The pixel at a point of the 390 x 844 pt screen, captured at 3x.
    static func point(_ image: CGImage, _ x: Double, _ y: Double) -> [UInt8] {
        pixel(image, Int(x * 3), Int(y * 3))
    }

    static func temporaryPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("offsider-mask-\(UUID().uuidString).png").path
    }

    static func backend(_ children: [UINode]) throws -> FakeDeviceBackend {
        FakeDeviceBackend(trees: [FakeUI.tree(width: 390, height: 844, children)], screenshots: [try whitePNG()], screen: screen)
    }

    /// Runs `screenshot` with `arguments`, returning the report and the written image.
    /// Password masking is off unless `environment` leaves it on, so each test sees only the masks it is about.
    static func capture(
        _ arguments: [String], on backend: FakeDeviceBackend, environment: [String: String] = ["OFFSIDER_MASK_SECURE": "0"]
    ) async throws -> (report: ScreenshotReport, image: CGImage, path: String) {
        let path = temporaryPath()
        let command = try Screenshot.parse(["--output", path, "--device", device.rawValue] + arguments)
        let report = try await command.take(try command.request(), on: DeviceRouter.Route(backend: backend, device: device), masks: try command.maskPlan(environment: environment))
        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        return (report, image, path)
    }

    // MARK: - Painting

    @Test("masking paints rectangles opaque black, rounded outward")
    func paintsBlack() throws {
        let image = TestImages.make(width: 1170, height: 2532, background: 255)
        let masked = try ScreenImage.masked(image, pixelRects: [CGRect(x: 10.4, y: 20.6, width: 5, height: 5)])

        #expect(Self.pixel(masked, 10, 20) == Self.black)
        #expect(Self.pixel(masked, 15, 25) == Self.black)
        #expect(Self.pixel(masked, 9, 19) == Self.white)
    }

    @Test("--mask-secure blacks out a secure field at device scale")
    func secureMasks() async throws {
        let backend = try Self.backend([SecureTextTests.passwordField()])
        let result = try await Self.capture(["--mask-secure"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.masked == 1)
        #expect(result.report.jsonLine().contains(#""masked":1,"maskedBy":{"secure":1}"#))
        #expect(Self.pixel(result.image, 600, 870) == Self.black)
        #expect(Self.pixel(result.image, 600, 720) == Self.white)
        #expect(backend.treeReads == 1)
    }

    @Test("--mask-id paints every element with that id")
    func everyIDMatch() async throws {
        let backend = try Self.backend([
            FakeUI.node(.text, id: "profile-email", label: "a", frame: FakeUI.frame(16, 100, 200, 40)),
            FakeUI.node(.text, id: "profile-email", label: "b", frame: FakeUI.frame(16, 300, 200, 40)),
            FakeUI.node(.text, id: "other", label: "c", frame: FakeUI.frame(16, 500, 200, 40)),
        ])
        let result = try await Self.capture(["--mask-id", "profile-email"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.maskedBy == [.rules: 2])
        #expect(Self.point(result.image, 116, 120) == Self.black)
        #expect(Self.point(result.image, 116, 320) == Self.black)
        #expect(Self.point(result.image, 116, 520) == Self.white)
    }

    @Test("--mask-label matches after folding quotes, as --label does")
    func foldedLabel() async throws {
        let backend = try Self.backend([FakeUI.node(.button, label: "Don\u{2019}t Allow", frame: FakeUI.frame(16, 100, 200, 40))])
        let result = try await Self.capture(["--mask-label", "Don't Allow"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.maskedBy == [.rules: 1])
        #expect(Self.point(result.image, 116, 120) == Self.black)
    }

    @Test("--mask-emails paints the field showing the address, not the row around it")
    func emailLeafNotParent() async throws {
        let field = FakeUI.node(.textField, id: "email", value: "e2e@example.com", frame: FakeUI.frame(16, 120, 200, 30))
        let row = FakeUI.node(.other, label: "Signed in as e2e@example.com", frame: FakeUI.frame(0, 100, 390, 200), children: [field])
        let result = try await Self.capture(["--mask-emails"], on: try Self.backend([row]))
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.maskedBy == [.rules: 1])
        #expect(Self.point(result.image, 116, 135) == Self.black)
        #expect(Self.point(result.image, 300, 250) == Self.white)
    }

    @Test("--mask-secure paints a React Native password field the iPhone runner reports as a text field of dots")
    func maskDotsFieldIsPainted() async throws {
        let field = IOSAccessibilityMapping.node(from: [
            "type": "TextField", "AXUniqueId": "password", "AXValue": "••••••", "placeholder": "Password",
            "frame": ["x": 20, "y": 280, "width": 350, "height": 44],
        ])
        let result = try await Self.capture(["--mask-secure"], on: try Self.backend([field]))
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.masked == 1)
        #expect(Self.point(result.image, 195, 302) == Self.black)
    }

    @Test("--mask-text reads an iPhone field's placeholder")
    func textReadsIOSPlaceholder() throws {
        var hinted = FakeUI.node(.textField, frame: FakeUI.frame(0, 0, 10, 10))
        hinted.native = .ios(IOSNativeAttributes(type: "TextField", hint: "Search people"))
        let targets = try MaskPlan(texts: ["search"]).textTargets(in: FakeUI.tree(label: nil, [hinted]))
        #expect(targets.frames[.text]?.count == 1)
    }

    @Test("--mask-text reads Android hints and content descriptions, case-insensitively")
    func textReadsHints() throws {
        var hinted = FakeUI.node(.textField, frame: FakeUI.frame(0, 0, 10, 10), platform: .android)
        hinted.native = .android(AndroidNativeAttributes(hint: "Search people"))
        var described = FakeUI.node(.image, frame: FakeUI.frame(0, 20, 10, 10), platform: .android)
        described.native = .android(AndroidNativeAttributes(contentDescription: "Photo of SEARCH results"))
        let tree = FakeUI.tree(platform: .android, label: nil, [hinted, described])

        let targets = try MaskPlan(texts: ["search"]).textTargets(in: tree)
        #expect(targets.frames[.text]?.count == 2)
        #expect(targets.unmatched.isEmpty)
    }

    @Test("a secure field's value is never searched")
    func secureValueNeverSearched() throws {
        let secure = UINode(role: .secureTextField, value: "secret@example.com", frame: FakeUI.frame(0, 0, 10, 10), native: .ios(IOSNativeAttributes()))
        let targets = try MaskPlan(texts: ["secret"], emails: true).textTargets(in: FakeUI.tree(label: nil, [secure]))

        #expect(targets.frames[.emails] == [])
        #expect(targets.unmatched == ["--mask-text secret"])
    }

    @Test("email addresses are found, and version strings and bare @ are not", arguments: [
        ("e2e@example.com", true), ("first.last+tag@mail.co.uk", true),
        ("react-native@0.81.0", false), ("https://x.com/a@b", false), ("@handle", false),
        ("expo-dev-client@6.0.0-canary.rc", false), ("user@localhost.local", true), ("a@163.com", true), ("pkg@1.2.3-beta.rc", false),
    ])
    func emailPattern(text: String, found: Bool) throws {
        let regex = try MaskPlan.compile(PersonalData.emailPattern)
        #expect((regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil) == found)
    }

    @Test("--mask-region reads no tree and paints before the --region crop")
    func regionBeforeCrop() async throws {
        let backend = try Self.backend([SecureTextTests.passwordField()])
        let result = try await Self.capture(["--mask-region", "100,100,50,50", "--region", "100,100,100,100"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(backend.treeReads == 0)
        #expect(result.report.maskedBy == [.region: 1])
        #expect(result.image.width == 300)
        #expect(Self.pixel(result.image, 10, 10) == Self.black)
        #expect(Self.pixel(result.image, 200, 200) == Self.white)
    }

    @Test("--mask-text boxes land on their elements inside a --region crop, at native scale and in points", arguments: [false, true])
    func textMaskInsideRegion(points: Bool) async throws {
        let figure = FakeUI.node(.text, id: "figure", label: "1,234.50", frame: FakeUI.frame(40, 150, 220, 48))
        let delta = FakeUI.node(.text, id: "delta", label: "+12.30", frame: FakeUI.frame(40, 204, 80, 20))
        let badge = FakeUI.node(.text, id: "badge", label: "1.2%", frame: FakeUI.frame(130, 204, 50, 20))
        let header = FakeUI.node(.text, id: "header", label: "Market", frame: FakeUI.frame(16, 70, 120, 30))
        let backend = try Self.backend([header, figure, delta, badge])
        let result = try await Self.capture(["--region", "0,60,390,460", "--mask-text", "[0-9]"] + (points ? ["--scale", "points"] : []), on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        let scale = points ? 1.0 : 3.0
        func shown(_ x: Double, _ y: Double) -> [UInt8] { Self.pixel(result.image, Int(x * scale), Int((y - 60) * scale)) }
        #expect(result.report.maskedBy == [.rules: 3])
        #expect(shown(42, 152) == Self.black && shown(258, 196) == Self.black)
        #expect(shown(60, 214) == Self.black && shown(155, 214) == Self.black)
        #expect(shown(30, 152) == Self.white && shown(265, 174) == Self.white && shown(40, 140) == Self.white)
        #expect(shown(20, 80) == Self.white)
    }

    @Test("a --mask-region far past the screen is clamped to the image instead of trapping", arguments: ["0,0,1e19,40", "0,0,40,1e300", "1e19,0,40,40"])
    func hugeRegionIsClamped(region: String) async throws {
        let backend = try Self.backend([])
        let result = try await Self.capture(["--mask-region", region], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        let painted = region.hasPrefix("1e19") ? 0 : 1
        #expect(result.report.maskedBy == [.region: painted])
        if painted == 1 {
            #expect(Self.point(result.image, 10, 10) == Self.black)
        }
        #expect(Self.point(result.image, 200, 400) == Self.white)
    }

    @Test("tree frames that are huge, infinite or NaN are clamped or withheld, never converted unchecked")
    func extremeTreeFrames() throws {
        let rects = try SecureMask.pixelRects(
            frames: [UIFrame(x: 0, y: 0, width: .infinity, height: 1e308), UIFrame(x: -1e308, y: -.infinity, width: 1e308, height: 10)],
            pixelsPerPoint: 3, imageWidth: 1170, imageHeight: 2532
        )
        #expect(rects == [CGRect(x: 0, y: 0, width: 1170, height: 2532)])
        #expect(throws: MaskUnproven.self) {
            try SecureMask.pixelRects(frames: [UIFrame(x: .nan, y: 0, width: 10, height: 10)], pixelsPerPoint: 3, imageWidth: 1170, imageHeight: 2532)
        }
    }

    /// The Android stack-test@full golden, a full page over a mounted stack, with `edit` applied to every node.
    static func stackTree(_ edit: (UINode) -> UINode = { $0 }) throws -> UITree {
        func walk(_ node: UINode) -> UINode {
            var copy = edit(node)
            copy.children = copy.children.map(walk)
            return copy
        }
        var tree = try TreeGoldens.tree(of: TreeGoldens.Golden(platform: .android, screen: "stack-test@full"))
        tree.roots = tree.roots.map(walk)
        return tree
    }

    static let stackDevice = DeviceID(rawValue: "emulator-5554", platform: .android)

    /// `tree` over a white 1080 x 2424 capture at 2.625 pixels per point.
    static func stackBackend(_ tree: UITree) throws -> FakeDeviceBackend {
        FakeDeviceBackend(
            platform: .android, trees: [tree],
            screenshots: [try ScreenImage.encode(TestImages.make(width: 1080, height: 2424, background: 255), as: .png)],
            screen: UIScreenInfo(width: 411.4, height: 923.4, scale: 2.625, rotation: .portrait)
        )
    }

    /// Runs `screenshot` with `arguments` on `tree`, with `environment` for OFFSIDER_MASK_SECURE.
    static func stackCapture(_ arguments: [String], tree: UITree, environment: [String: String] = ["OFFSIDER_MASK_SECURE": "0"]) async throws -> (report: ScreenshotReport, image: CGImage, backend: FakeDeviceBackend) {
        let backend = try stackBackend(tree)
        let path = Self.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let command = try Screenshot.parse(arguments + ["--output", path, "--device", stackDevice.rawValue])
        let report = try await command.take(try command.request(), on: DeviceRouter.Route(backend: backend, device: stackDevice), masks: try command.maskPlan(environment: environment))
        return (report, try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path))), backend)
    }

    /// The tree with stack-test-state, beneath the page, as a password field.
    static func secureBeneathTree() throws -> UITree {
        try stackTree { node in
            var copy = node
            if node.id == "stack-test-state" { copy.role = .secureTextField }
            return copy
        }
    }

    /// The tree with the page holding an element identical to stack-test-depth beneath it, frame included.
    static func stackTreeWithPageCopy() throws -> UITree {
        let depth = try #require(try stackTree().roots.flatMap { $0.flattened() }.first { $0.id == "stack-test-depth" })
        return try stackTree { node in
            var copy = node
            if node.id == "stack-test-full-page-1" { copy.children.append(depth) }
            return copy
        }
    }

    @Test("a label on both a covered screen and the page over it is painted on both, and the covered one is counted in maskedBeneath")
    func masksBeneathAPage() async throws {
        let tree = try Self.stackTree { node in
            var copy = node
            if node.id == "stack-test-full-close-later" { copy.label = "Stack Depth: 1" }
            return copy
        }
        let (report, image, _) = try await Self.stackCapture(["--mask-label", "Stack Depth: 1"], tree: tree)

        #expect(report.maskedBy == [.rules: 2])
        #expect(report.maskedBeneath == [.rules: 1])
        #expect(report.jsonLine().contains(#""masked":2,"maskedBy":{"rules":2},"maskedBeneath":{"rules":1}"#))
        #expect(Self.pixel(image, 79, 433) == Self.black)
        #expect(Self.pixel(image, 394, 315) == Self.black)
        #expect(Self.pixel(image, 538, 1575) == Self.white)
    }

    @Test("a page element identical to one beneath the page is placed by its position, so only the one beneath counts in maskedBeneath")
    func identicalElementOnThePage() async throws {
        let (report, image, _) = try await Self.stackCapture(["--mask-id", "stack-test-depth"], tree: try Self.stackTreeWithPageCopy())

        #expect(report.maskedBy == [.rules: 2])
        #expect(report.maskedBeneath == [.rules: 1])
        #expect(Self.pixel(image, 79, 433) == Self.black)
    }

    @Test("--mask-skip-beneath leaves the match beneath the page unpainted and still paints the page's own")
    func skipBeneathLeavesCoveredMatch() async throws {
        let tree = try Self.stackTree { node in
            var copy = node
            if node.id == "stack-test-full-close-later" { copy.label = "Stack Depth: 1" }
            return copy
        }
        let (report, image, _) = try await Self.stackCapture(["--mask-label", "Stack Depth: 1", "--mask-skip-beneath"], tree: tree)

        #expect(report.maskedBy == [.rules: 1])
        #expect(report.skippedBeneath == [.rules: 1])
        #expect(report.maskedBeneath.isEmpty)
        #expect(report.maskUnmatched.isEmpty)
        #expect(report.jsonLine().contains(#""masked":1,"maskedBy":{"rules":1},"skippedBeneath":{"rules":1},"orientation""#))
        #expect(Self.pixel(image, 79, 433) == Self.white)
        #expect(Self.pixel(image, 394, 315) == Self.black)
    }

    /// stack-test-depth, beneath the page, inside an identical parent, as iOS lists a matched text twice.
    static func doubledBeneathTree() throws -> UITree {
        func doubled(_ node: UINode) -> UINode {
            var copy = node
            copy.children = node.id == "stack-test-depth" ? [node] : node.children.map(doubled)
            return copy
        }
        var tree = try stackTree()
        tree.roots = tree.roots.map(doubled)
        return tree
    }

    @Test("a matched text listed twice beneath the page counts as beneath, once; the default still paints it")
    func doubledCountsBeneath() async throws {
        let (report, image, _) = try await Self.stackCapture(["--mask-text", "Stack Depth: 1"], tree: try Self.doubledBeneathTree())

        #expect(report.maskedBeneath == [.rules: 1])
        let frame = try #require(try Self.doubledBeneathTree().roots.flatMap { $0.flattened() }.first { $0.id == "stack-test-depth" }?.frame)
        #expect(Self.point(image, frame.x + 2, frame.y + 2) == Self.black)
    }

    @Test("--mask-skip-beneath skips a matched text listed twice beneath the page")
    func doubledSkipped() async throws {
        let (report, image, _) = try await Self.stackCapture(["--mask-text", "Stack Depth: 1", "--mask-skip-beneath"], tree: try Self.doubledBeneathTree())

        #expect(report.maskedBeneath.isEmpty)
        #expect(report.skippedBeneath?[.rules] == 1)
        let frame = try #require(try Self.doubledBeneathTree().roots.flatMap { $0.flattened() }.first { $0.id == "stack-test-depth" }?.frame)
        #expect(Self.point(image, frame.x + 2, frame.y + 2) != Self.black)
    }

    @Test("--mask-skip-beneath still paints a page element identical to one it skips beneath the page")
    func skipBeneathPaintsIdenticalPageElement() async throws {
        let (report, image, _) = try await Self.stackCapture(["--mask-id", "stack-test-depth", "--mask-skip-beneath"], tree: try Self.stackTreeWithPageCopy())

        #expect(report.maskedBy == [.rules: 1])
        #expect(report.skippedBeneath == [.rules: 1])
        #expect(Self.pixel(image, 79, 433) == Self.black)
    }

    @Test("--mask-skip-beneath never skips a password field or a --mask-region", arguments: [false, true])
    func skipBeneathKeepsSecureAndRegions(secureFromEnvironment: Bool) async throws {
        let arguments = (secureFromEnvironment ? [] : ["--mask-secure"]) + ["--mask-region", "0,600,100,50", "--mask-skip-beneath"]
        let environment = secureFromEnvironment ? ["OFFSIDER_MASK_SECURE": "1"] : [:]
        let (report, image, _) = try await Self.stackCapture(arguments, tree: try Self.secureBeneathTree(), environment: environment)

        #expect(report.maskedBy == [.secure: 1, .region: 1])
        #expect(report.maskedBeneath == [.secure: 1])
        #expect(report.skippedBeneath == [:])
        #expect(report.jsonLine().contains(#""skippedBeneath":{}"#))
        #expect(Self.pixel(image, 60, 330) == Self.black)
        #expect(Self.pixel(image, 50, 1600) == Self.black)
    }

    @Test("with no page in the tree --mask-skip-beneath skips nothing and reports zero")
    func skipBeneathWithoutAPage() async throws {
        let backend = try Self.backend([FakeUI.node(.text, id: "profile-email", label: "e2e@example.com", frame: FakeUI.frame(16, 100, 200, 40))])
        let result = try await Self.capture(["--mask-emails", "--mask-skip-beneath"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.maskedBy == [.rules: 1])
        #expect(result.report.skippedBeneath == [.rules: 0])
        #expect(Self.point(result.image, 116, 120) == Self.black)
    }

    @Test("--mask-skip-beneath alone asks for no mask, so it reads no tree and reports none")
    func skipBeneathAlone() async throws {
        let backend = try Self.backend([SecureTextTests.passwordField()])
        let result = try await Self.capture(["--mask-skip-beneath"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(backend.treeReads == 0)
        #expect(result.report.masked == nil)
        #expect(result.report.skippedBeneath == nil)
        #expect(!result.report.jsonLine().contains("masked"))
        #expect(!result.report.jsonLine().contains("skippedBeneath"))
    }

    @Test("masks on a tree with no covered screen report no maskedBeneath")
    func noMaskedBeneathWithoutAStack() async throws {
        let result = try await Self.capture(["--mask-secure"], on: try Self.backend([SecureTextTests.passwordField()]))
        defer { try? FileManager.default.removeItem(atPath: result.path) }
        #expect(result.report.maskedBeneath.isEmpty)
        #expect(!result.report.jsonLine().contains("maskedBeneath"))
    }

    @Test("a plain screenshot reads no tree and reports no masks")
    func plainReadsNoTree() async throws {
        let backend = try Self.backend([SecureTextTests.passwordField()])
        let result = try await Self.capture([], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(backend.treeReads == 0)
        #expect(result.report.masked == nil)
        #expect(!result.report.jsonLine().contains("masked"))
    }

    // MARK: - Refusals and reports

    @Test("a masked element without a frame withholds the screenshot and writes no file", arguments: [["--mask-secure"], ["--mask-id", "password-field"]])
    func withheldWithoutFrame(arguments: [String]) async throws {
        let path = Self.temporaryPath()
        let backend = try Self.backend([SecureTextTests.passwordField(frame: nil)])
        let command = try Screenshot.parse(["--output", path, "--device", Self.device.rawValue] + arguments)

        let error = await #expect(throws: MaskUnproven.self) {
            try await command.take(ScreenshotRequest(), on: DeviceRouter.Route(backend: backend, device: Self.device), masks: try command.maskPlan(environment: [:]))
        }
        #expect(error?.localizedDescription.contains("the screenshot was withheld") == true)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("a selector that matches nothing is reported and the image is still written")
    func unmatchedStillWrites() async throws {
        let backend = try Self.backend([FakeUI.node(.text, id: "name", label: "Ada", frame: FakeUI.frame(16, 100, 200, 40))])
        let result = try await Self.capture(["--mask-id", "profile-email", "--mask-label", "Ada"], on: backend)
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.maskUnmatched == ["--mask-id profile-email"])
        #expect(result.report.jsonLine().contains(#""masked":1,"maskedBy":{"rules":1},"maskUnmatched":["--mask-id profile-email"]"#))
        #expect(FileManager.default.fileExists(atPath: result.path))
    }

    @Test("an invalid --mask-text or --mask-region is a usage error")
    func badMaskArguments() async throws {
        for arguments in ["--mask-text '('", "--mask-region 1,2,3"] {
            let result = try await TestHelpers.runOffsiderCommandSeparated("screenshot \(arguments) --device \(UUID().uuidString)")
            #expect(result.exitCode == 64, "\(arguments): \(result.stderr)")
        }
        #expect(throws: (any Error).self) { try Screenshot.parse(["--mask-region", "1,2,0,4", "--device", "d"]) }
    }

    @Test("password masking resolves the capture's flag, then the batch's, then OFFSIDER_MASK_SECURE, then on", arguments: [
        (nil as Bool?, nil as Bool?, [String: String](), true),
        (nil, nil, ["OFFSIDER_MASK_SECURE": "0"], false),
        (nil, nil, ["OFFSIDER_MASK_SECURE": "off"], false),
        (nil, nil, ["OFFSIDER_MASK_SECURE": "no"], false),
        (nil, nil, ["OFFSIDER_MASK_SECURE": "1"], true),
        (nil, nil, ["OFFSIDER_MASK_SECURE": "maybe"], true),
        (nil, false, [:], false),
        (nil, true, ["OFFSIDER_MASK_SECURE": "0"], true),
        (true, false, ["OFFSIDER_MASK_SECURE": "0"], true),
        (false, true, ["OFFSIDER_MASK_SECURE": "1"], false),
    ])
    func secureResolution(flag: Bool?, batchDefault: Bool?, environment: [String: String], expected: Bool) {
        #expect(Screenshot.masksSecure(flag: flag, batchDefault: batchDefault, environment: environment) == expected)
    }

    @Test("--mask-secure and --no-mask-secure parse into the plan, keyboard text and the copy preview riding with password fields")
    func secureFlags() throws {
        #expect(try Screenshot.parse(["--device", "d"]).maskPlan(environment: [:]).kinds == [.secure, .keyboard, .copyPreview])
        #expect(try Screenshot.parse(["--device", "d", "--no-mask-secure"]).maskPlan(environment: [:]).isEmpty)
        #expect(try Screenshot.parse(["--device", "d", "--mask-secure"]).maskPlan(environment: ["OFFSIDER_MASK_SECURE": "0"]).kinds == [.secure, .keyboard, .copyPreview])
        #expect(try Screenshot.parse(["--device", "d"]).maskPlan(environment: ["OFFSIDER_MASK_SECURE": "0"]).isEmpty)
    }

    @Test("a plain screenshot paints the password field black with no mask flag")
    func paintedByDefault() async throws {
        let backend = try Self.backend([SecureTextTests.passwordField()])
        let (report, image, path) = try await Self.capture([], on: backend, environment: [:])
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(Self.point(image, 200, 290) == Self.black)
        #expect(Self.point(image, 200, 100) != Self.black)
        #expect(backend.treeReads == 1)
        #expect(report.maskedBy == [.secure: 1])
    }

    // MARK: - Batch

    private static func batch(_ steps: [String], on backend: FakeDeviceBackend, maskSecure: Bool? = false) async throws -> [BatchStepRecord] {
        let context = BatchContext(
            backend: backend, device: device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 200, maskSecure: maskSecure
        )
        let output = BatchOutput(json: true, write: { _ in }, writeError: { _ in })
        return try await Batch.runSteps(steps, context: context, session: backend.session, continueOnError: true, output: output, logger: OffsiderLogger())
    }

    @Test("batch screenshot steps reuse the cached tree for every tree mask")
    func batchReusesTree() async throws {
        let path = Self.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let backend = try Self.backend([
            SecureTextTests.passwordField(),
            FakeUI.node(.text, id: "profile-email", label: "e2e@example.com", frame: FakeUI.frame(16, 100, 200, 40)),
        ])

        let records = try await Self.batch(["assert --id password-field", "screenshot --mask-emails --output \(path)"], on: backend, maskSecure: true)
        let written = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))

        #expect(records.allSatisfy { $0.ok })
        #expect(records.last?.jsonLine().contains(#""maskedBy":{"secure":1,"rules":1}"#) == true)
        #expect(records.last?.jsonLine().contains("skippedBeneath") == false)
        #expect(backend.treeReads == 1)
        #expect(Self.pixel(written, 600, 870) == Self.black)
        #expect(Self.point(written, 116, 120) == Self.black)
    }

    @Test("a batch screenshot step takes --mask-skip-beneath and reports skippedBeneath")
    func batchSkipBeneath() async throws {
        let path = Self.temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let backend = try Self.backend([FakeUI.node(.text, id: "profile-email", label: "e2e@example.com", frame: FakeUI.frame(16, 100, 200, 40))])

        let records = try await Self.batch(["screenshot --mask-emails --mask-skip-beneath --output \(path)"], on: backend)

        #expect(records.allSatisfy { $0.ok })
        #expect(records.last?.jsonLine().contains(#""maskedBy":{"rules":1},"skippedBeneath":{"rules":0}"#) == true)
    }

    // MARK: - offsider.mask.json and revealed password fields

    @Test("offsider.mask.json's ids are painted with the capture's own masks, and one that matches nothing is named in --json with no warning, its patterns never")
    func configJoins() async throws {
        let backend = try Self.backend([FakeUI.node(.text, id: "balance", label: "Balance", value: "$12", frame: FakeUI.frame(20, 100, 350, 30))])
        let loaded = MaskConfigs.Loaded(config: MaskConfig(ids: ["balance", "elsewhere", "asked"], labels: ["Ada"], valuePatterns: ["555-0100"]), path: "/repo/offsider.mask.json")
        let console = ConsoleCapture()
        let result = try await MaskConfigs.$source.withValue({ loaded }) {
            try await Console.$current.withValue(console.console(out: .agent, err: .agent)) { try await Self.capture(["--mask-id", "asked"], on: backend) }
        }
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.jsonLine().contains(#""maskedBy":{"rules":1},"maskUnmatched":["--mask-id asked"],"maskFileUnmatched":["elsewhere"]"#))
        #expect(!result.report.jsonLine().contains("555-0100") && !result.report.jsonLine().contains("Ada"))
        #expect(!console.err.contains("elsewhere"))
        #expect(Self.point(result.image, 100, 115) == Self.black)
        #expect(Self.point(result.image, 100, 300) == Self.white)
    }

    @Test("a password field revealed as plain text is painted as a password field")
    func revealedPainted() async throws {
        let fixture = try TreeCacheFixture()
        let record = SecureFieldRecord(
            platform: .ios, device: Self.device.rawValue, writtenAt: fixture.now, bootMarker: nil,
            entries: [SecureFieldRecord.Entry(id: "password-field", frame: FakeUI.frame(16, 270, 361, 44))]
        )
        try OffsiderPrivateDirectory.writeAtomically(
            record.encoded(), named: SecureFieldRecord.fileName(platform: .ios, device: Self.device.rawValue), in: fixture.directory
        )
        let revealed = FakeUI.node(.textField, id: "password-field", label: "Password", value: "hunter22", frame: FakeUI.frame(16, 270, 361, 44))
        let backend = try Self.backend([revealed])
        let result = try await fixture.run { try await Self.capture([], on: backend, environment: [:]) }
        defer { try? FileManager.default.removeItem(atPath: result.path) }

        #expect(result.report.jsonLine().contains(#""maskedBy":{"secure":1}"#))
        #expect(Self.point(result.image, 200, 290) == Self.black)
    }
}
