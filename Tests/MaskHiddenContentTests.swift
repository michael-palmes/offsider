import CoreGraphics
import Foundation
@testable import OffsiderAndroid
import OffsiderCore
import Testing
@testable import Offsider

/// An Android backend whose mask read sees a row its plain read leaves out, as content hidden from accessibility behind a sheet is.
private final class HiddenRowBackend: FakeDeviceBackend, MaskTreeReading {
    let maskTreeValue: UITree
    private(set) var maskReads = 0

    init(plain: UITree, mask: UITree) throws {
        maskTreeValue = mask
        super.init(platform: plain.platform, trees: [plain], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
    }

    func maskTree(for id: DeviceID) async throws -> UITree {
        maskReads += 1
        return maskTreeValue
    }
}

@Suite("Masks over content hidden from the tree")
@MainActor
struct MaskHiddenContentTests {
    static let address = FakeUI.node(.text, label: "Address bc1q...7k3m", frame: FakeUI.frame(20, 100, 300, 30))
    static let close = FakeUI.node(.button, id: "close", label: "Close Sheet", frame: FakeUI.frame(20, 700, 300, 44))

    static func modal(_ children: [UINode]) -> UITree {
        var tree = FakeUI.tree(platform: .android, width: 390, height: 844, label: nil, children)
        tree.windows = [
            UIWindowInfo(id: 1, kind: "application", layer: 0, title: "Playground", active: false, focused: false, package: "com.example.app", bounds: FakeUI.frame(0, 0, 390, 844)),
            UIWindowInfo(id: 2, kind: "application", layer: 1, title: nil, active: true, focused: true, package: "com.example.app", bounds: FakeUI.frame(0, 0, 390, 844)),
        ]
        return tree
    }

    @Test("a screenshot paints text only the mask read sees, and never takes the plain read")
    func maskReadPaints() async throws {
        let backend = try HiddenRowBackend(plain: FakeUI.tree(width: 390, height: 844, [Self.close]), mask: FakeUI.tree(width: 390, height: 844, [Self.address, Self.close]))
        let (report, image, _) = try await DeviceActivityLedger.$current.withValue(DeviceActivityLedger()) {
            try await ScreenshotMaskTests.capture(["--mask-text", #"\.\.\."#], on: backend, environment: [:])
        }

        #expect(report.maskedBy?[.rules] == 1)
        #expect(report.maskUnmatched.isEmpty)
        #expect(ScreenshotMaskTests.point(image, 170, 115) == ScreenshotMaskTests.black)
        #expect(backend.maskReads == 1 && backend.treeReads == 0)
    }

    @Test("a tree the device cut short, on any platform, or an Android read with no window list, cannot prove its masks")
    func otherUnprovenReasons() {
        var cut = FakeUI.tree([Self.close])
        cut.sourceTruncated = true
        #expect(ScreenCapture.unproven(cut) == "truncated")

        var android = LogBoxTrees.androidTree([Self.close], title: "Playground")
        android.sourceTruncated = true
        #expect(ScreenCapture.unproven(android) == "truncated")

        android.sourceTruncated = false
        android.windows = nil
        #expect(ScreenCapture.unproven(android) == "no-windows")
    }

    @Test("each unproven reason warns in its own words, naming what to check")
    func unprovenWords() {
        for (reason, words) in [("overlap", "something else read this screen at the same time"), ("truncated", "cut this accessibility tree short"), ("no-windows", "lists no windows"), ("modal", "a modal covers the app")] {
            let notice = ScreenCapture.unprovenNotice(reason, subject: "the video")
            let agent = AgentRenderer.notice(notice)
            #expect(agent.contains(words), "\(agent)")
            #expect(agent.contains("the video") && agent.contains("(maskUnproven)"), "\(agent)")
        }
    }

    @Test("a masked picture whose tree another read overlapped is written and says its masks are unproven")
    func overlappedTreeIsUnproven() async throws {
        let tree = FakeUI.tree(width: 390, height: 844, [Self.address, Self.close])
        for (tree, reason) in [(tree, nil), (tree.overlapping(), "overlap")] {
            let backend = FakeDeviceBackend(trees: [tree], screenshots: [try ScreenshotMaskTests.whitePNG()], screen: ScreenshotMaskTests.screen)
            let console = ConsoleCapture()
            let result = try await Console.$current.withValue(console.console(out: .agent, err: .agent)) { try await ScreenshotMaskTests.capture(["--mask-label", "Close Sheet"], on: backend, environment: [:]) }
            defer { try? FileManager.default.removeItem(atPath: result.path) }
            #expect(result.report.maskUnproven == reason)
            #expect(console.err.contains("(maskUnproven)") == (reason != nil), "\(console.err)")
            #expect(result.report.masked == 1)
        }
    }

    @Test("video still starts under an unproven tree, and says so", arguments: [true, false])
    func videoWarnsUnproven(truncated: Bool) async throws {
        var tree = truncated ? FakeUI.tree([Self.close]) : LogBoxTrees.androidTree([Self.close], title: "Playground")
        tree.sourceTruncated = truncated
        if !truncated { tree.windows = nil }
        let capture = ConsoleCapture()
        let device = DeviceID(rawValue: truncated ? "fake-device" : "emulator-5554", platform: truncated ? .ios : .android)
        try await Console.$current.withValue(AgentOutputTests.agentConsole(capture)) {
            try await VideoMaskOptions.requireNoSecureField(command: "record-video", backend: FakeDeviceBackend(platform: device.platform, trees: [tree]), device: device)
        }
        #expect(capture.err.contains("(maskUnproven)") && capture.err.contains("the video"), "\(capture.err)")
    }

    @Test("over an Android modal window the report and stderr say masks could not see behind it")
    func modalUnproven() async throws {
        let capture = ConsoleCapture()
        let backend = try HiddenRowBackend(plain: Self.modal([Self.close]), mask: Self.modal([Self.close]))
        let (report, _, _) = try await Console.$current.withValue(AgentOutputTests.agentConsole(capture)) {
            try await ScreenshotMaskTests.capture(["--mask-text", #"\.\.\."#], on: backend, environment: [:])
        }

        #expect(report.maskUnproven == "modal")
        #expect(report.jsonLine().contains(#""maskUnproven":"modal""#))
        #expect(capture.err.contains("(maskUnproven)"))
    }

    @Test("an app window, an iOS tree and an empty LogBox dialog leave masks proven")
    func proven() {
        #expect(ScreenCapture.unproven(Self.modal([Self.close])) == "modal")
        #expect(ScreenCapture.unproven(LogBoxTrees.androidTree([Self.close], title: "Playground")) == nil)
        #expect(ScreenCapture.unproven(FakeUI.tree([Self.close])) == nil)
        #expect(ScreenCapture.unproven(LogBoxTrees.androidTree([], title: nil)) == nil)
        #expect(ScreenCapture.unproven(LogBoxTrees.androidInspector()) == nil)
    }

    @Test("the Android mask read asks the helper for views not important for accessibility, and the tree cache never sees it")
    func androidMaskRead() async throws {
        let rig = try HelperRig()
        let ledger = DeviceActivityLedger()
        try await DeviceActivityLedger.$current.withValue(ledger) {
            _ = try await rig.backend.maskTree(for: HelperRig.device)
            #expect(ledger.activities.isEmpty)
            _ = try await rig.read()
            #expect(ledger.activities.count == 1)
        }
        let dumps = rig.device.frames.filter { $0.op == "dump" }.map(\.json)

        #expect(dumps.count == 2)
        #expect(dumps.first?.contains(#""notImportant":true"#) == true)
        #expect(dumps.last?.contains(#""notImportant":false"#) == true)
    }

    @Test("without the helper the mask read is an uncompressed uiautomator dump")
    func uiautomatorMaskRead() {
        let script = UIAutomatorDump.script(path: "/data/local/tmp/offsider-ui-1-1.xml", compressed: false)
        #expect(script.contains(#"uiautomator dump "$f""#))
        #expect(!script.contains("--compressed"))
    }
}
