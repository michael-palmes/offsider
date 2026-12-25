import CoreGraphics
import Foundation
import ImageIO
import OffsiderCore
import Testing

@Suite("React Native evidence", .serialized, .enabled(if: RNPlatform.anyEnabled), StylusHandwritingOff())
struct ReactNativeEvidenceTests {
    struct Shot: Decodable {
        let masked: Int?
        let maskedBy: [String: Int]?
        let changedPixels: Int?
        let changedBounds: Bounds?
        let diffPath: String?
        let maskUnproven: String?
    }

    struct Bounds: Decodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    struct LogReport: Decodable {
        struct Entry: Decodable {
            let message: String
            let raw: String?
        }
        let entries: [Entry]
        let redacted: Int
    }

    static let email = "e2e@example.com"

    /// Opens the text input fixture with `email` typed into its field, then clears it after `body`.
    static func withTypedEmail<T>(_ app: RNApp, _ body: () async throws -> T) async throws -> T {
        try await app.open("text-input")
        try await app.run("tap --id text-input-field")
        try await app.run("type --replace \(email)")
        do {
            let result = try await body()
            _ = try? await app.run("type --replace ''")
            return result
        } catch {
            _ = try? await app.run("type --replace ''")
            throw error
        }
    }

    static let reportedKinds: Set<String> = ["secure", "keyboard", "copyPreview", "region", "rules"]

    static func ruleMatches(_ counts: [String: Int]?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Int {
        let counts = try #require(counts, "the capture reported no counts", sourceLocation: sourceLocation)
        #expect(reportedKinds.isSuperset(of: counts.keys), "\(counts) tells which mask matched", sourceLocation: sourceLocation)
        return try #require(counts["rules"], "\(counts) counts no rules", sourceLocation: sourceLocation)
    }

    static func pixel(atPoint point: (x: Double, y: Double), in path: String) throws -> [UInt8] {
        let image = try ScreenImage.decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        return ScreenshotMaskTests.pixel(image, Int(point.x), Int(point.y))
    }

    @Test("--mask-emails and --mask-id black out the field holding an email address", arguments: RNPlatform.enabled)
    func masksEmailField(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await Self.withTypedEmail(app) {
            let field = try await app.frame(of: "text-input-field")
            let centre = (x: field.x + field.width / 2, y: field.y + field.height / 2)
            try await ReactNativeEnvironmentTests.withTemporaryDirectory { directory in
                for (flags, name) in [("--mask-emails", "emails"), ("--mask-id text-input-field", "id")] {
                    let output = directory.appendingPathComponent("\(name).png").path
                    let json = try await app.run("screenshot \(flags) --scale points --json --output \(AndroidE2E.quote(output))").stdout
                    let shot = try JSONDecoder().decode(Shot.self, from: Data(json.utf8))
                    #expect(try Self.ruleMatches(shot.maskedBy) >= 1, "\(flags): \(json)")
                    #expect(try Self.pixel(atPoint: centre, in: output) == [0, 0, 0], "\(flags) left the field's centre unmasked")
                }
            }
        }
    }

    @Test("--compare --diff-output counts the pixels that changed inside the field", arguments: RNPlatform.enabled)
    func diffOverlapsField(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("text-input")
        try await app.run("tap --id text-input-field")
        try await app.run("type --replace ''")
        let field = try await app.frame(of: "text-input-field")
        try await ReactNativeEnvironmentTests.withTemporaryDirectory { directory in
            let baseline = directory.appendingPathComponent("before.png").path
            let diff = directory.appendingPathComponent("diff.png").path
            try await app.run("screenshot --scale points --output \(AndroidE2E.quote(baseline))")
            try await app.run("type --replace \(Self.email)")
            let result = try await app.offsider("screenshot --scale points --json --compare \(AndroidE2E.quote(baseline)) --diff-output \(AndroidE2E.quote(diff))")
            #expect(result.exitCode == 0, "\(result.stderr)")
            let shot = try JSONDecoder().decode(Shot.self, from: Data(result.stdout.utf8))
            #expect(FileManager.default.fileExists(atPath: diff))
            #expect((shot.changedPixels ?? 0) > 0)
            let bounds = try #require(shot.changedBounds)
            let overlaps = bounds.x < field.x + field.width && field.x < bounds.x + bounds.width
                && bounds.y < field.y + field.height && field.y < bounds.y + bounds.height
            #expect(overlaps, "changed bounds \(bounds) miss the field \(field)")
        }
        try await app.run("type --replace ''")
    }

    @Test("logs --rn --app finds the size line, on Android also after the app was stopped and started again", arguments: RNPlatform.enabled)
    func logsReactNativeAndApp(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("live-ticker")
        try await app.run("tap --id live-ticker-size-m")
        if platform == .android {
            try await AndroidE2E.shell("am force-stop \(AndroidE2E.package)")
            try await app.open("live-ticker")
        }

        var found = ""
        let deadline = Date().addingTimeInterval(15)
        repeat {
            found = try await app.run("logs --rn --app \(IOSRNPlayground.bundleID) --last 2m --grep 'Size Selected'").stdout
            if found.contains("OffsiderFixture Size Selected M") { break }
            try await Task.sleep(for: .seconds(1))
        } while Date() < deadline
        #expect(found.contains("OffsiderFixture Size Selected M"), "\(found)")
    }

    @Test("logs --rn redacts the login's email and password by default, and --no-redact shows them", arguments: RNPlatform.enabled)
    func logsRedactLogin(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("batch-login-flow", waitingFor: "batch-login-email-field")
        try await app.run("type --into-id batch-login-email-field --replace \(Self.email)")
        try await app.run("tap --id batch-login-continue")
        _ = try await app.waitForNode { $0["id"] as? String == "batch-login-password-field" }
        try await app.run("type --stdin --into-id batch-login-password-field --replace <<< Hunter22")
        try await app.run("tap --id batch-login-sign-in")

        var report: LogReport?
        let deadline = Date().addingTimeInterval(15)
        repeat {
            let json = try await app.run("logs --rn --last 1m --json --grep 'OffsiderFixture batch-login'").stdout
            report = try JSONDecoder().decode(LogReport.self, from: Data(json.utf8))
            if report?.entries.isEmpty == false { break }
            try await Task.sleep(for: .seconds(1))
        } while Date() < deadline

        let found = try #require(report)
        let entry = try #require(found.entries.last, "no batch-login log entry")
        #expect(entry.message.contains(#""email":"[redacted]""#), "\(entry.message)")
        #expect(entry.message.contains(#""password":"[redacted]""#), "\(entry.message)")
        #expect(!(entry.raw ?? "").contains("Hunter22"))
        #expect(found.redacted >= 2)

        let plain = try await app.runAsPerson("logs --rn --last 1m --no-redact --grep 'OffsiderFixture batch-login'").stdout
        #expect(plain.contains(Self.email))
    }

    @Test("on Android, text masks paint rows a sheet hides from accessibility, and a Modal sheet is reported unproven", arguments: RNPlatform.enabled.filter { $0 == .android })
    func masksUnderSheets(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("mask-sheet-test")
        let row = try await app.frame(of: "mask-sheet-test-address")
        let centre = (x: row.x + row.width / 2, y: row.y + row.height / 2)
        try await ReactNativeEnvironmentTests.withTemporaryDirectory { directory in
            for sheet in ["hiding", "modal"] {
                try await app.run("tap --id mask-sheet-test-open-\(sheet)")
                try await app.run("wait --id mask-sheet-test-close --timeout 5")
                let output = directory.appendingPathComponent("\(sheet).png").path
                let json = try await app.run(#"screenshot --mask-text '\.\.\.' --scale points --json --output "# + AndroidE2E.quote(output)).stdout
                try await app.run("tap --id mask-sheet-test-close")
                try await app.run("wait --id mask-sheet-test-close --gone --timeout 5")
                let shot = try JSONDecoder().decode(Shot.self, from: Data(json.utf8))
                if sheet == "hiding" {
                    #expect(try Self.ruleMatches(shot.maskedBy) == 2, "\(json)")
                    #expect(try Self.pixel(atPoint: centre, in: output) == [0, 0, 0], "the address under the sheet was left unmasked")
                } else {
                    #expect(shot.maskUnproven == "modal", "\(json)")
                }
            }
        }
    }
}
