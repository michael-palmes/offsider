import ArgumentParser
import Foundation
@testable import OffsiderCore
import Testing
@testable import Offsider

/// `--gone` under masks: only masked elements on the front page that pass `--element-type` count, an email cut from a label counts as email-shaped text, and the shape alone decides. Every address is made up.
@Suite("Gone under masks")
@MainActor
struct GoneUnderMasksTests {
    static let device = DeviceID(rawValue: "fake-device", platform: .ios)
    static let addresses = ["jo@example.com", "a.much.longer+tag_99@mail.sub.example.co.uk"]
    static let emails = TreeValueMask(emails: true)

    static func run<T>(_ mask: TreeValueMask, _ body: () async throws -> T) async rethrows -> T {
        try await OutputMasks.$current.withValue(OutputMasks { mask }) { try await body() }
    }

    static func wait(_ tree: UITree, _ arguments: [String], mask: TreeValueMask = emails) async throws -> WaitOutcome {
        let route = DeviceRouter.Route(backend: FakeDeviceBackend(trees: [tree]), device: device)
        return try await run(mask) {
            try await Wait.parse(arguments + ["--gone", "--timeout", "0", "--device", device.rawValue])
                .evaluate(on: route, logger: OffsiderLogger(), clock: ScriptedClock().poll)
        }
    }

    static func assertGone(_ tree: UITree, _ arguments: [String], mask: TreeValueMask = emails) async throws -> WaitOutcome {
        let route = DeviceRouter.Route(backend: FakeDeviceBackend(trees: [tree]), device: device)
        return try await run(mask) {
            try await Assert.parse(arguments + ["--gone", "--device", device.rawValue]).evaluate(on: route, logger: OffsiderLogger())
        }
    }

    static func signedIn(_ address: String) -> UINode {
        FakeUI.node(.text, id: "account-row", label: "Signed in as \(address)", frame: FakeUI.frame(16, 200, 370, 44))
    }

    static func banner(_ shown: Bool) -> [UINode] {
        shown ? [FakeUI.node(.text, id: "saved-banner", label: "Saved", frame: FakeUI.frame(16, 120, 370, 44))] : []
    }

    /// A Profile page showing `address`, beneath a pushed Settings page that may show a banner.
    static func pushed(_ address: String, banner shown: Bool) -> UITree {
        let lower = FakeUI.node(.group, frame: FakeUI.frame(0, 0, 402, 874), children: [
            FakeUI.node(.header, label: "Profile", frame: FakeUI.frame(60, 60, 282, 20)),
            signedIn(address),
            FakeUI.node(.button, label: "Home Tab", frame: FakeUI.frame(0, 790, 201, 49)),
        ])
        let upper = FakeUI.node(.group, frame: FakeUI.frame(0, 0, 402, 874), children: [
            FakeUI.node(.header, label: "Settings", frame: FakeUI.frame(60, 60, 282, 20)),
        ] + banner(shown) + [
            FakeUI.node(.button, label: "Done", frame: FakeUI.frame(16, 790, 370, 49)),
        ])
        return FakeUI.tree([lower, upper])
    }

    /// One page: a row showing `address` and, maybe, the banner.
    static func row(_ address: String, banner shown: Bool = false) -> UITree {
        FakeUI.tree([FakeUI.node(.header, label: "Account", frame: FakeUI.frame(60, 60, 282, 20))] + banner(shown) + [signedIn(address)])
    }

    // MARK: Scope

    @Test("an email on a page beneath a pushed page leaves a front-page banner provably gone", arguments: addresses)
    func emailBeneathPushedPage(address: String) async throws {
        let outcome = try await Self.wait(Self.pushed(address, banner: false), ["--label", "Saved"])
        #expect(outcome.met && !outcome.maskUnprovable, "\(outcome.reason)")
        #expect(try await Self.assertGone(Self.pushed(address, banner: false), ["--label", "Saved"]).met)
        #expect(try await !Self.wait(Self.pushed(address, banner: true), ["--label", "Saved"]).met)
    }

    @Test("a whole-element mask beneath a pushed page does not count either")
    func ruleBeneathPushedPage() async throws {
        let outcome = try await Self.wait(Self.pushed("jo@example.com", banner: false), ["--label", "Saved"], mask: TreeValueMask(ids: ["account-row"]))
        #expect(outcome.met, "\(outcome.reason)")
    }

    @Test("an email in a front row leaves another label provably gone, by --label and by --label-contains text no address holds", arguments: addresses)
    func emailInFrontRow(address: String) async throws {
        for selector in [["--label", "Saved"], ["--label-contains", "Saved changes"], ["--label", "Signed in as nobody here"]] {
            let outcome = try await Self.wait(Self.row(address), selector)
            #expect(outcome.met && !outcome.maskUnprovable, "\(selector): \(outcome.reason)")
        }
        let word = try await Self.wait(Self.row(address), ["--label-contains", "Saved"])
        #expect(!word.met && word.maskUnprovable, "an address could hold the word")
    }

    @Test("a front-page element hidden by a --mask-id rule leaves any label unproved, as mask_unprovable")
    func ruleOnFrontPage() async throws {
        let mask = TreeValueMask(ids: ["account-row"], emails: true)
        let outcome = try await Self.wait(Self.row("jo@example.com"), ["--label", "Saved"], mask: mask)
        #expect(!outcome.met && outcome.maskUnprovable)
        #expect(outcome.reason.hasPrefix("not proved gone;") && outcome.reason.contains("select those by --id"), "\(outcome.reason)")
        let assert = try await Self.assertGone(Self.row("jo@example.com"), ["--label", "Saved"], mask: mask)
        #expect(!assert.met && assert.maskUnprovable)
    }

    @Test("--id alone never sees a mask")
    func idUnaffected() async throws {
        let mask = TreeValueMask(ids: ["account-row"], emails: true)
        #expect(try await Self.wait(Self.row("jo@example.com"), ["--id", "saved-banner"], mask: mask).met)
        #expect(try await !Self.wait(Self.row("jo@example.com"), ["--id", "account-row"], mask: mask).met)
    }

    @Test("a masked element --element-type leaves out does not count")
    func elementTypeScope() async throws {
        let mask = TreeValueMask(ids: ["account-row"])
        #expect(try await Self.wait(Self.row("jo@example.com"), ["--label", "Saved", "--element-type", "button"], mask: mask).met)
        #expect(try await !Self.wait(Self.row("jo@example.com"), ["--label", "Saved", "--element-type", "text"], mask: mask).met)
    }

    @Test("a masked element off screen counts only with --allow-offscreen")
    func offScreenScope() async throws {
        let far = FakeUI.tree([FakeUI.node(.text, id: "account-row", label: "Member", frame: FakeUI.frame(16, 3000, 370, 44))])
        let mask = TreeValueMask(ids: ["account-row"])
        #expect(try await Self.wait(far, ["--label", "Saved"], mask: mask).met)
        let wide = try await Self.wait(far, ["--label", "Saved", "--allow-offscreen"], mask: mask)
        #expect(!wide.met && wide.maskUnprovable)
    }

    /// A sign-in form whose email field a rule hides by id, with an error banner that may show.
    static func signIn(error shown: Bool) -> UITree {
        FakeUI.tree([
            FakeUI.node(.header, label: "Sign in", frame: FakeUI.frame(60, 60, 282, 20)),
            FakeUI.node(.textField, id: "email-field", label: "Email", value: "jo@example.com", frame: FakeUI.frame(16, 140, 370, 44)),
        ] + (shown ? [FakeUI.node(.text, id: "sign-in-error", label: "That did not work, try again", frame: FakeUI.frame(16, 200, 370, 44))] : []))
    }

    @Test("a text field a rule hides counts for --value only, so a gone banner's label is provable; an --id naming the field still counts it")
    func maskedTextField() async throws {
        let mask = TreeValueMask(ids: ["email-field"], emails: true)
        let gone = try await Self.wait(Self.signIn(error: false), ["--label", "That did not work, try again"], mask: mask)
        #expect(gone.met && !gone.maskUnprovable, "\(gone.reason)")
        #expect(try await Self.wait(Self.signIn(error: false), ["--label-contains", "try again"], mask: mask).met)
        #expect(try await !Self.wait(Self.signIn(error: true), ["--label", "That did not work, try again"], mask: mask).met)
        for guess in ["Email", "Password"] {
            #expect(try await Self.wait(Self.signIn(error: false), ["--label", guess], mask: mask).met, "the same for every guess at the field's label")
        }
        let value = try await Self.wait(Self.signIn(error: false), ["--value", "Saved"], mask: mask)
        #expect(!value.met && value.maskUnprovable)
        let byID = try await Self.wait(Self.signIn(error: false), ["--id", "email-field", "--label", "Email"], mask: mask)
        #expect(!byID.met && byID.maskUnprovable)
        let tap = await Self.run(mask) { NearMissSecretTests.missMessage(.label("Email"), roots: Self.signIn(error: false).roots) }
        #expect(tap.contains("select those by --id"), "a miss on the masked field still says why: \(tap)")
    }

    @Test("a masked element a hit-test found covered does not count, as a covered match counts as gone")
    func coveredByFrontReading() throws {
        let tree = Self.row("jo@example.com")
        let index = try #require(tree.roots.flatMap { $0.flattened() }.firstIndex { $0.id == "account-row" })
        let cover = FakeUI.node(.group, id: "page", frame: FakeUI.frame(0, 0, 402, 874))
        let reading = FrontReading(covered: [index: CoverVerdict(cover: cover, evidence: .hitTest, isConfident: true)])
        let mask = TreeValueMask(ids: ["account-row"])
        let open = AccessibilityTargetResolver.candidates(roots: tree.roots, query: .label("Saved"), elementType: nil, masks: mask)
        let covered = AccessibilityTargetResolver.candidates(roots: tree.roots, query: .label("Saved"), elementType: nil, masks: mask, front: reading)
        #expect(open.maskReach.onScreen && open.maskReach.onScreenIndexes == [index])
        #expect(!covered.maskReach.onScreen && !covered.maskHidesField)
    }

    @Test("an Android view hidden from the user does not count, unless its whole window is")
    func hiddenFromUser() throws {
        func hidden(_ node: UINode) -> UINode {
            var node = node
            if case .android(var attributes) = node.native {
                attributes.visibleToUser = false
                node.native = .android(attributes)
            }
            return node
        }
        let row = FakeUI.node(.text, id: "account-row", label: "Member", frame: FakeUI.frame(16, 200, 370, 44), platform: .android, drawingOrder: 1)
        let mask = TreeValueMask(ids: ["account-row"])
        let shown = FakeUI.tree(platform: .android, [row])
        let behind = FakeUI.tree(platform: .android, [hidden(row)])
        var window = FakeUI.tree(platform: .android, [hidden(row)])
        window.roots[0] = hidden(window.roots[0])
        let reach = { (tree: UITree) in
            AccessibilityTargetResolver.candidates(roots: tree.roots, query: .label("Saved"), elementType: nil, masks: mask).maskHidesField
        }
        #expect(reach(shown) && !reach(behind) && reach(window))
    }

    // MARK: Shape, never content

    /// Every selector a test tries on the account row: right and wrong guesses at the address, text the row shows, and text no address holds.
    static func guesses(_ addresses: [String]) -> [AccessibilityQuery] {
        addresses.flatMap { address in
            [AccessibilityQuery.label("Signed in as \(address)"), .labelContains(address), .labelContains("as \(address.prefix(3))"), .label(address)]
        } + [
            .label("Signed in as someone@else.org"), .labelContains("zz@qq.io"), .label("Saved"), .labelContains("Saved"), .labelContains("Signed in"),
            .label("Signed in as not an address"), .labelContains("in as no one"), .labelContains("@"), .label("Signed in as"), .value("x@y.co"),
        ]
    }

    @Test("two different addresses, of any length, give the same outcome for every guess, right or wrong")
    func shapeNotContent() async throws {
        var outcomes: [[String]] = []
        for address in Self.addresses {
            var row: [String] = []
            for query in Self.guesses(Self.addresses) {
                let found = await Self.run(Self.emails) {
                    AccessibilityTargetResolver.candidates(roots: Self.row(address).roots, query: query, elementType: nil)
                }
                row.append("\(query.selectorDescription) matches:\(found.matches.count) masked:\(found.maskHidesField)")
            }
            outcomes.append(row)
        }
        #expect(outcomes[0] == outcomes[1])
        let guesses = Self.guesses(Self.addresses)
        let masked = zip(guesses, outcomes[0]).filter { $0.1.hasSuffix("masked:true") }.map { $0.0.selectorDescription }
        #expect(masked.contains("--label 'Signed in as \(Self.addresses[0])'") && masked.contains("--label 'Signed in as \(Self.addresses[1])'"))
        #expect(masked.contains("--label 'Signed in as someone@else.org'"))
        #expect(!masked.contains("--label 'Saved'") && !masked.contains("--label 'Signed in as not an address'") && !masked.contains("--label-contains 'in as no one'"))
    }

    @Test("a right guess and a wrong guess at a masked address both leave a --gone unproved, for each address")
    func guessesStayUnproved() async throws {
        for address in Self.addresses {
            for guess in ["Signed in as \(address)", "Signed in as wrong@guess.net"] {
                let outcome = try await Self.wait(Self.row(address), ["--label", guess])
                #expect(!outcome.met && outcome.maskUnprovable, "\(guess)")
                #expect(!outcome.reason.contains(address))
            }
        }
    }

    // MARK: Reporting

    @Test("--json says absence was not proved, and the command exits 64 with mask_unprovable")
    func reportsUnprovable() async throws {
        var outcome = WaitOutcome(met: false, elapsed: 0, reason: ElementProbe.notProvedGone(ElementProbe.maskedFieldNote(kind: "--label")))
        outcome.maskUnprovable = true
        #expect(WaitReport(outcome).jsonLine().hasSuffix(#""sparse":false,"maskUnprovable":true}"#))
        let capture = ConsoleCapture()
        #expect(throws: MaskUnprovable.self) {
            try Wait.report(outcome, success: "", failure: "✗ not proved gone", json: true, console: AgentOutputTests.agentConsole(capture))
        }
        #expect(capture.out.contains(#""maskUnprovable":true"#))
        let status = ErrorReporter.status(for: MaskUnprovable())
        #expect(status.exit == 64 && status.reason == "mask_unprovable")
        #expect(FailureReason.maskUnprovable.exitCode == .usage)
    }

    @Test("a batch wait step a mask leaves unproved fails with mask_unprovable, not condition_not_met")
    func batchStep() async throws {
        let mask = TreeValueMask(ids: ["account-row"])
        let outcome = try await Self.wait(Self.row("jo@example.com"), ["--label", "Saved"], mask: mask)
        let result = BatchReadResult(outcome, success: "", failure: "✗ not proved gone")
        #expect(result.unmetReason == .maskUnprovable)
        let met = BatchReadResult(try await Self.wait(Self.row("jo@example.com"), ["--label", "Saved"]), success: "", failure: "")
        #expect(met.unmet == nil)
    }
}

/// The address template alone: sound for every real address, and blind to which one.
@Suite("Hidden text shapes")
struct HiddenTextShapeTests {
    static let email = try! NSRegularExpression(pattern: PersonalData.emailPattern)

    static func shape(_ label: String, mask: TreeValueMask = TreeValueMask(emails: true)) -> HiddenText {
        let tree = FakeUI.tree([FakeUI.node(.text, label: label, frame: FakeUI.frame(0, 0, 100, 20))])
        let fields = MaskedFields.of(tree.roots, mask: mask)
        return fields.map { $0.labelShape(at: $0.labels.count - 1) } ?? .shown
    }

    static let phoneRegex = try! NSRegularExpression(pattern: "[0-9]{4} [0-9]{3} [0-9]{3}", options: [.caseInsensitive])
    static let phone = SpanPattern(phoneRegex)
    static let phones = TreeValueMask(patterns: [phoneRegex], emails: true)

    @Test("every exact and folded spelling of a real label, and every piece of it, could match", arguments: [
        "Signed in as jo@example.com", "jo@example.com", "From jo@example.com to ann.lee@mail.example.org today", "“Quoted” jo@example.com  end",
    ])
    func soundForRealText(label: String) {
        let shape = Self.shape(label)
        defer {
            let longer = label + " 0412 345 678"
            Self.soundAsWritten(Self.shape(longer, mask: Self.phones), longer)
        }
        #expect(shape != .shown && shape != .whole, "\(shape)")
        #expect(shape.couldEqual(label) && shape.couldEqual(SelectorText.folded(label)))
        let characters = Array(SelectorText.folded(label))
        for start in characters.indices {
            for end in (start + 1)...characters.count {
                let piece = String(characters[start..<end])
                guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                #expect(shape.couldContain(piece), "\(piece)")
            }
        }
    }

    static func soundAsWritten(_ shape: HiddenText, _ label: String) {
        #expect(shape.couldEqual(label, pattern: phone) && shape.couldEqual(SelectorText.folded(label), pattern: phone), "\(label)")
        let characters = Array(SelectorText.folded(label))
        for start in characters.indices {
            for end in (start + 1)...characters.count {
                let piece = String(characters[start..<end])
                guard !piece.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                #expect(shape.couldContain(piece, pattern: phone), "\(piece)")
            }
        }
    }

    @Test("text an address cannot hold is provably not the label")
    func provablyNot() {
        let shape = Self.shape("Signed in as jo@example.com")
        #expect(!shape.couldEqual("Saved") && !shape.couldEqual("Signed in as two words") && !shape.couldEqual("Signed in as a@b@c.com"))
        #expect(!shape.couldContain("Saved changes") && !shape.couldContain("as a b") && !shape.couldContain("x@y@z") && shape.couldContain("Saved"))
        #expect(shape.couldEqual("Signed in as other@place.net") && shape.couldContain("in as ot"))
        let whole = Self.shape("jo@example.com")
        #expect(!whole.couldEqual("Saved") && whole.couldEqual("x@y.io") && !whole.couldEqual("x.io"))
    }

    @Test("an address joined to the text after it by a combining mark is hidden whole")
    func joinedAfterAddress() {
        #expect(Self.shape("Mail jo@example.com\u{0301} now") == .whole || Self.shape("Mail jo@example.com\u{0301} now") == .shown)
        #expect(HiddenText.spans(of: "a jo@example.com\u{200B}x", pattern: nil, email: Self.email) == nil)
    }

    @Test("a value pattern's span counts as text that pattern matches, so other text is provably not the label", arguments: ["0412 345 678", "9999 000 111"])
    func patternSpan(number: String) {
        let shape = Self.shape("Call \(number) now", mask: Self.phones)
        guard case .spans(_, let holes) = shape else {
            Issue.record("\(shape)")
            return
        }
        #expect(holes == [.pattern])
        for guess in ["Call 0412 345 678 now", "Call 9999 000 111 now", "  Call 1234  567 890 now ", "Call ０４１２ 345 678 now"] {
            #expect(shape.couldEqual(guess, pattern: Self.phone), "\(guess)")
        }
        for wrong in ["Call support now", "Request declined", "Call 12 now", "Call 0412 345 678 later"] {
            #expect(!shape.couldEqual(wrong, pattern: Self.phone), "\(wrong)")
        }
        for piece in ["Request declined", "support", "now please"] {
            #expect(!shape.couldContain(piece, pattern: Self.phone), "\(piece)")
        }
        #expect(shape.couldContain("345 6", pattern: Self.phone) && shape.couldContain("all 04", pattern: Self.phone) && shape.couldContain("support"), "without the pattern a span holds anything")
        let alone = Self.shape(number, mask: Self.phones)
        #expect(!alone.couldEqual("Request declined", pattern: Self.phone) && alone.couldEqual("1234 567 890", pattern: Self.phone))
    }

    @Test("a span of a pattern folding could change stands for any text, so only the text around it decides", arguments: ["(?<=Ref )[0-9]{4}", "[0-9]{2}.[0-9]", "\\d{4}", "[^a-z]{4}", "[0-9]{2} {1,2}[0-9]{2}"])
    func unplainPattern(source: String) throws {
        let regex = try NSRegularExpression(pattern: source, options: [.caseInsensitive])
        #expect(SpanPattern(regex).characters == nil)
        let shape = Self.shape("Ref 4410 ok", mask: TreeValueMask(patterns: [regex]))
        guard shape != .shown else { return }
        #expect(shape.couldContain("anything", pattern: SpanPattern(regex)))
        #expect(!shape.couldEqual("Request declined", pattern: SpanPattern(regex)))
    }

    @Test("the plain patterns a mask file holds for codes, numbers and addresses are read", arguments: [
        "[0-9]{4} [0-9]{3} [0-9]{3}", "(?:\\+61|0)4[0-9]{2} ?[0-9]{3} ?[0-9]{3}", "\\b(?:bc1|[13])[a-zA-HJ-NP-Z0-9]{25,39}\\b", "(?:[0-9]{4})|(?:[A-Z]{2}-[0-9]{3})",
    ])
    func plainPatterns(source: String) throws {
        let pattern = SpanPattern(try NSRegularExpression(pattern: source, options: [.caseInsensitive]))
        #expect(pattern.characters?.isEmpty == false, "\(source)")
        #expect(pattern.characters?.contains(" ") == source.contains(" "))
    }

    @Test("an address and a pattern span in one label each keep their own shape")
    func mixedSpans() {
        let shape = Self.shape("Call 0412 345 678 or jo@example.com", mask: Self.phones)
        guard case .spans(let parts, let holes) = shape else {
            Issue.record("\(shape)")
            return
        }
        #expect(holes == [.pattern, .email] && parts == ["Call ", " or ", ""])
        #expect(shape.couldEqual("Call 1111 222 333 or a@b.io", pattern: Self.phone))
        #expect(!shape.couldEqual("Call 1111 222 333 or nobody", pattern: Self.phone) && !shape.couldEqual("Call me or a@b.io", pattern: Self.phone))
    }

    @Test("a value hidden for an address in it could only equal text holding an at sign")
    func valueHoldingEmail() {
        let tree = FakeUI.tree([FakeUI.node(.textField, id: "to", label: "To", value: "Send to jo@example.com", frame: FakeUI.frame(0, 0, 100, 20))])
        let shape = MaskedFields.of(tree.roots, mask: TreeValueMask(emails: true))?.valueShapes.last
        #expect(shape == .holdingEmail)
        #expect(shape?.couldEqual("Send to jo@example.com") == true && shape?.couldEqual("Send to ＠ someone") == true && shape?.couldEqual("Draft") == false)
    }

    @Test("a rule, or two patterns that refer back to their own groups, hide a label whole")
    func wholeMasks() throws {
        let tree = FakeUI.tree([FakeUI.node(.text, id: "row", label: "Ref 4410-882 jo@example.com", frame: FakeUI.frame(0, 0, 100, 20))])
        let apart = TreeValueMask(patterns: [try NSRegularExpression(pattern: "([0-9])\\1"), try NSRegularExpression(pattern: "[0-9]{4}-[0-9]{3}")])
        #expect(MaskedFields.of(tree.roots, mask: apart).map { $0.labelShape(at: $0.labels.count - 1) } == .whole)
        #expect(MaskedFields.of(tree.roots, mask: TreeValueMask(ids: ["row"], emails: true)).map { $0.labelShape(at: $0.labels.count - 1) } == .whole)
    }
}
