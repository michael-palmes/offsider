import Foundation
import Testing

/// How the simulator is held while a test runs, so a suite of the simulator run also covers each way the foldable run holds the Duo.
enum SimulatorPose: String, CustomTestStringConvertible {
    case asItIs = "as it is"
    case folded
    case foldedLandscapeLeft = "folded, landscape-left"
    case foldedLandscapeRight = "folded, landscape-right"
    case unfolded

    var testDescription: String { rawValue }

    /// The poses of this run; the foldable run's last leaves the Duo unfolded and upright, as its own suite does.
    static let ofThisRun: [SimulatorPose] = isFoldableE2EEnabled ? [.folded, .foldedLandscapeLeft, .foldedLandscapeRight, .unfolded] : [.asItIs]

    private var hold: (posture: String, orientation: String)? {
        switch self {
        case .asItIs: nil
        case .folded: ("closed", "portrait")
        case .foldedLandscapeLeft: ("closed", "landscape-left")
        case .foldedLandscapeRight: ("closed", "landscape-right")
        case .unfolded: ("open", "portrait")
        }
    }

    /// Opens the playground's `screen` with the simulator held this way. The home screen cannot be turned, so the app opens first, and again once on its side: iOS leaves a dead patch where Back stood before a turn.
    func open(_ screen: String) async throws {
        try await TestHelpers.launchPlaygroundApp(to: screen)
        guard let hold else { return }
        try await FoldableTests.requirePosture(hold.posture, upright: false)
        try await FoldableTests.offsider("orientation \(hold.orientation)")
        guard hold.orientation != "portrait" else { return }
        try await TestHelpers.launchPlaygroundApp(to: screen)
        try await FoldableTests.offsider("orientation \(hold.orientation)")
    }
}
