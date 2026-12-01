import Foundation
import OffsiderCore

extension IOSBackend: DeviceSettingsReading {
    /// The appearance and text size reads `appearance` and `content-size` make, beside the accessibility export `screen-reader` reads.
    func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot {
        async let export = try? SimulatorScreenReaders.xcrun()(SimulatorAccessibilitySettings.readArguments(udid: id.rawValue))
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.appearance, .text(try await appearance(on: id).name))
        snapshot.set(.contentSize, ContentSizeCategory(iosIndex: try await contentSizeIndex(on: id)).map { .text($0.rawValue) })
        SimulatorAccessibilitySettings.apply(await export, to: &snapshot)
        return snapshot
    }
}
