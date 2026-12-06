import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("describe-ui --find")
struct DescribeUIFindTests {
    static let tree = FakeUI.tree([
        FakeUI.node(.textField, id: "email", label: "Email", value: "sam@example.com", frame: FakeUI.frame(16, 120, 370, 44), enabled: true),
        FakeUI.node(.button, id: "save", label: "Save", frame: FakeUI.frame(16, 700, 370, 44), enabled: false),
        FakeUI.node(.button, id: "save-later", label: "Save for later", frame: FakeUI.frame(16, 1200, 370, 44), enabled: true),
        FakeUI.node(.text, label: "Welcome back", frame: FakeUI.frame(16, 60, 370, 30)),
    ])

    static func find(_ queries: [AccessibilityQuery], elementType: String? = nil, enabled: Bool? = nil, mask: TreeValueMask = .none) throws -> [FoundElement] {
        try DescribeUI.found(in: tree, queries: queries, elementType: elementType, enabled: enabled, mask: mask)
    }

    @Test("lists every match in tree order with its place, off screen ones marked, and nothing else")
    func listsMatches() throws {
        let found = try Self.find([.labelContains("Save")])
        #expect(found.map(\.node.id) == ["save", "save-later"])
        #expect(found.map(\.onScreen) == [true, false])
        let text = FindReport(selector: "--label-contains 'Save'", elements: found).text()
        #expect(text == """
        button "Save" id=save (16,700 370x44) disabled
        button "Save for later" id=save-later (16,1200 370x44) off screen

        """)
        #expect(!text.contains("Email") && !text.contains("Welcome"))
    }

    @Test("--json is one short object: ok, count and each match's role, id, label, value, enabled, onScreen, coveredBy and frame")
    func jsonShape() throws {
        let line = FindReport(selector: "--id 'save'", elements: try Self.find([.id("save")])).jsonLine()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["ok"] as? Bool == true)
        #expect(object["count"] as? Int == 1)
        let element = try #require((object["elements"] as? [[String: Any]])?.first)
        #expect(Set(element.keys) == ["role", "id", "label", "value", "enabled", "onScreen", "coveredBy", "frame"])
        #expect(element["enabled"] as? Bool == false)
        #expect(!line.contains("\n"))
    }

    @Test("a masked value prints masked, and a selector cannot match through the mask")
    func masksHold() throws {
        let mask = TreeValueMask(ids: ["email"])
        let found = try Self.find([.id("email")], mask: mask)
        let text = FindReport(selector: "--id 'email'", elements: found).text()
        #expect(!text.contains("sam@example.com"))
        #expect(throws: (any Error).self) { try Self.find([.value("sam@example.com")], mask: mask) }
    }

    @Test("no match fails as selector_not_found with exit 2 and the nearest elements")
    func noMatch() throws {
        do {
            _ = try Self.find([.id("sav")])
            Issue.record("expected a not-found error")
        } catch {
            let failure = try #require(error as? any OffsiderFailure)
            #expect(failure.reason == .selectorNotFound)
            #expect(failure.reason.exitCode == .selectorNotFound)
            #expect(error.localizedDescription.contains("save"))
        }
    }

    @Test("--enabled and --element-type narrow the matches")
    func narrows() throws {
        #expect(try Self.find([.labelContains("Save")], enabled: true).map(\.node.id) == ["save-later"])
        #expect(try Self.find([.labelContains("e")], elementType: "text").map(\.node.label) == ["Welcome back"])
    }

    @Test("text inside a disabled button reads disabled, as wait --enabled reads it")
    func disabledParent() throws {
        let tree = FakeUI.tree([
            FakeUI.node(.button, id: "pay", frame: FakeUI.frame(16, 300, 370, 44), enabled: false, children: [
                FakeUI.node(.text, label: "Pay now", frame: FakeUI.frame(24, 310, 100, 20)),
            ]),
        ])
        let enabled = { (wanted: Bool) in try DescribeUI.found(in: tree, queries: [.label("Pay now")], elementType: nil, enabled: wanted, mask: .none) }
        #expect(try enabled(false).map(\.node.label) == ["Pay now"])
        #expect(throws: (any Error).self) { try enabled(true) }
    }

    @Test("more than twenty matches print twenty and say how many more")
    func capped() {
        let node = FakeUI.node(.cell, label: "Row", frame: FakeUI.frame(0, 0, 10, 10))
        let report = FindReport(selector: "--label 'Row'", elements: Array(repeating: FoundElement(node: node, onScreen: true, coveredBy: nil), count: 23))
        let lines = report.text().split(separator: "\n")
        #expect(lines.count == 21)
        #expect(lines.last == "# and 3 more; narrow with --element-type or --id")
    }

    @Test("--find needs a selector, selectors need --find, and the tree views do not mix with it", arguments: [
        ["--find"], ["--id", "save"], ["--json"], ["--find", "--id", "save", "--diff"], ["--find", "--id", "save", "--summary"],
        ["--find", "--id", "save", "--point", "1,1"], ["--find", "--id", "save", "--has-value", "x"],
    ])
    func validation(arguments: [String]) {
        #expect(throws: (any Error).self) { try DescribeUI.parse(arguments + ["--device", "fake-device"]) }
    }

    @Test("--find with a selector and --json parses, and asks for the JSON error envelope")
    func parses() throws {
        let command = try DescribeUI.parse(["--find", "--id", "save", "--json", "--device", "fake-device"])
        #expect(command.wantsJSON)
        #expect(command.findQueries.map(\.selectorDescription) == ["--id 'save'"])
        let plain = try DescribeUI.parse(["--find", "--label", "Save", "--device", "fake-device"])
        #expect(!plain.wantsJSON)
    }
}
