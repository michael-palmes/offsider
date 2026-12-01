import Foundation
import OffsiderCore

extension IOSDeviceBackend: DeviceSettingsReading {
    /// One `devicectl device info appearance`, as `appearance` and `content-size` read it; nothing else reaches the device.
    public func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot {
        let reading = try await readAppearance(id)
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.appearance, .text(reading.appearance.rawValue))
        snapshot.set(.contentSize, .text(reading.contentSize.rawValue))
        return snapshot
    }
}
