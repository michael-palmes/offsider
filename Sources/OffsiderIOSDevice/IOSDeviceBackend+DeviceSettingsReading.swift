import Foundation
import OffsiderCore

extension IOSDeviceBackend: DeviceSettingsReading {
    /// One `devicectl device info appearance`, as `appearance` and `content-size` read it; nothing else reaches the device.
    public func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot {
        let output = try await readAppearanceOutput(id)
        do {
            return Self.snapshot(try IOSDeviceSettings.parseAppearance(Data(output.utf8)))
        } catch IOSDeviceSettings.ParseError.malformed {
            throw IOSDeviceError.devicectlFailed("device info appearance", udid: id.rawValue, detail: IOSDeviceSettings.ParseError.malformed.detail)
        } catch {
            return Self.snapshot(nil)
        }
    }

    /// Nil, for a style or text size devicectl named that Offsider does not know, reads both as unreadable.
    static func snapshot(_ reading: IOSDeviceAppearance?) -> DeviceSettingsSnapshot {
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.appearance, reading.map { .text($0.appearance.rawValue) })
        snapshot.set(.contentSize, reading.map { .text($0.contentSize.rawValue) })
        return snapshot
    }
}
