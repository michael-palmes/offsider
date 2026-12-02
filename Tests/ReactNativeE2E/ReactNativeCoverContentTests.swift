import Foundation
import Testing

/// What covers an element on a real screen: a card over its own text, a field in its wrapper, a ghost button over drawn text, a scrolled list beside a sheet's header, and a splash over the first screen.
@Suite("React Native cover content", .serialized, .enabled(if: RNPlatform.anyEnabled))
struct ReactNativeCoverContentTests {
    @Test("a wait for the first screen holds while the splash covers it, and the splash is gone once it passes", arguments: RNPlatform.enabled)
    func waitHoldsUnderSplash(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("cover-content-test")
        try await app.run("wait --id cover-content-ready --timeout 15")
        try await app.run("tap --id cover-content-splash")
        let started = Date()
        try await app.run("wait --id cover-content-ready --timeout 15")
        #expect(Date().timeIntervalSince(started) >= 2, "the wait passed under the splash")
        let gone = try await app.offsider("assert --id cover-content-splash-overlay --gone")
        #expect(gone.exitCode == 0, "the wait passed while the splash was still up: \(gone.stdout)\(gone.stderr)")
    }

    @Test("a card over its own text and a field inside its wrapper are on screen, and both take a tap that refuses covers", arguments: RNPlatform.enabled)
    func ownContent(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("cover-content-test")
        try await app.run("wait --id cover-content-ready --timeout 15")
        try await app.run("wait --id cover-content-card --timeout 5")
        // React Native hides a field inside an accessible wrapper from iOS accessibility.
        try await app.run("wait --id \(platform == .android ? "cover-content-amount" : "cover-content-wrapper") --timeout 5")
        try await app.run("tap --id cover-content-card --fail-if-covered")
    }

    /// Android only: iOS gives no sign of whether an element draws its label.
    @Test("drawn error text under a button that draws nothing is on screen, and not gone", arguments: RNPlatform.enabled.filter { $0 == .android })
    func errorUnderGhost(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("cover-content-test")
        try await app.run("wait --id cover-content-ready --timeout 15")
        try await app.run("tap --id cover-content-small")
        try await app.run("wait --label-contains 'smallest amount' --timeout 5")
        let gone = try await app.offsider("assert --label-contains 'smallest amount' --gone")
        #expect(gone.exitCode == 5, "\(gone.stdout)\(gone.stderr)")
    }

    @Test("a sheet's close button beside a scrolled list takes a tap that refuses covers", arguments: RNPlatform.enabled)
    func closeBesideScrolledList(platform: RNPlatform) async throws {
        let app = RNApp(platform)
        try await app.open("cover-content-test")
        try await app.run("wait --id cover-content-ready --timeout 15")
        try await app.run("tap --id cover-content-picker")
        try await app.run("tap --id cover-content-close --fail-if-covered --wait-timeout 5")
        try await app.run("wait --id cover-content-sheet --gone --timeout 5")
    }
}
