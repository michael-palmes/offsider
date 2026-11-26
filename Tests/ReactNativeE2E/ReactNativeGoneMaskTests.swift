import Foundation
import OffsiderCore
import Testing

/// `--gone` under masks on a real screen: an email beside a banner, an email beneath a pushed page, and an element a mask file hides whole.
@Suite("React Native gone under masks", .serialized, .enabled(if: RNPlatform.anyEnabled))
struct ReactNativeGoneMaskTests {
    static let emails = #"{ "emails": true }"#
    static let notice = #"{ "emails": true, "ids": ["gone-mask-notice"] }"#
    static let field = #"{ "emails": true, "ids": ["gone-mask-email"], "valuePatterns": ["[0-9]{4} [0-9]{3} [0-9]{3}"] }"#

    /// Runs offsider in a folder holding `mask` as `offsider.mask.json`.
    private static func masked(_ mask: String, _ arguments: String, platform: RNPlatform) async throws -> SeparatedCommandOutput {
        try await ReactNativeEnvironmentTests.withTemporaryDirectory { directory in
            try mask.write(to: directory.appendingPathComponent("offsider.mask.json"), atomically: true, encoding: .utf8)
            if platform == .android { try await AndroidE2E.dismissANRDialog() }
            let device = platform == .android ? try await AndroidE2E.serial() : try IOSRNPlayground.udid()
            let binary = try TestHelpers.getOffsiderPath()
            return try await CommandRunner.runSeparated(
                "cd \(AndroidE2E.quote(directory.path)) && \(binary) \(arguments) --device \(device)", environment: nil, timeout: 60
            )
        }
    }

    @Test("an email in a front row leaves a banner that went away provably gone, while the masked row itself stays unproved", arguments: RNPlatform.enabled)
    func emailBesideBanner(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("gone-mask-test")
        try await app.run("tap --id gone-mask-dismiss")
        let gone = try await Self.masked(Self.emails, "wait --label Saved --gone --timeout 5 --json", platform: platform)
        #expect(gone.exitCode == 0, "\(gone.stdout)\(gone.stderr)")
        let still = try await Self.masked(Self.emails, "assert --label-contains 'Signed in' --gone --json", platform: platform)
        #expect(still.exitCode == 64 && still.stdout.contains(#""maskUnprovable":true"#), "\(still.stdout)\(still.stderr)")
        #expect(!(still.stdout + still.stderr).contains("fixture.reader"))
    }

    /// Android only: a simulator lists a JavaScript page and the screen beneath flat by position, and its hit-test answers the smaller element at a point.
    @Test("an email beneath a pushed page leaves the page's banner provably gone, even by --label-contains", arguments: RNPlatform.enabled.filter { $0 == .android })
    func emailBeneathPage(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("gone-mask-test")
        try await app.run("tap --id gone-mask-open")
        try await app.run("wait --id gone-mask-update --timeout 10")
        try await app.run("tap --id gone-mask-dismiss-update")
        let gone = try await Self.masked(Self.emails, "wait --label-contains Updated --gone --timeout 5 --json", platform: platform)
        #expect(gone.exitCode == 0, "\(gone.stdout)\(gone.stderr)")
        try await app.run("tap --id gone-mask-back")
    }

    @Test("a text field a mask file hides by id and a phone number a pattern hides leave a banner that went away provably gone", arguments: RNPlatform.enabled)
    func fieldAndPattern(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("gone-mask-test")
        try await app.run("tap --id gone-mask-dismiss")
        let gone = try await Self.masked(Self.field, "wait --label Saved --gone --timeout 5 --json", platform: platform)
        #expect(gone.exitCode == 0, "\(gone.stdout)\(gone.stderr)")
        let typed = try await Self.masked(Self.field, "assert --value Saved --gone --json", platform: platform)
        #expect(typed.exitCode == 64 && typed.stdout.contains(#""maskUnprovable":true"#), "the field's hidden text still counts for --value: \(typed.stdout)")
    }

    @Test("an element a mask file hides whole on the front page leaves --gone by label unproved, exit 64, and --id still passes", arguments: RNPlatform.enabled)
    func ruleOnFrontPage(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("gone-mask-test")
        try await app.run("tap --id gone-mask-dismiss")
        let label = try await Self.masked(Self.notice, "wait --label Saved --gone --timeout 2 --json", platform: platform)
        #expect(label.exitCode == 64, "\(label.stdout)\(label.stderr)")
        #expect(label.stdout.contains(#""maskUnprovable":true"#) && label.stdout.contains("not proved gone"), "\(label.stdout)")
        let id = try await Self.masked(Self.notice, "assert --id gone-mask-banner --gone", platform: platform)
        #expect(id.exitCode == 0, "\(id.stdout)\(id.stderr)")
    }
}
