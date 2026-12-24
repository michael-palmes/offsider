import Foundation
import OffsiderCore

/// The fixed `settings get` reads behind `device-settings`, with night mode and the awake read, in one shell round trip.
enum AndroidSettingsSnapshot {
    struct Source: Equatable {
        let setting: DeviceSetting
        let namespace: String
        let key: String
    }

    static let sources: [Source] = [
        Source(setting: .windowAnimationScale, namespace: "global", key: "window_animation_scale"),
        Source(setting: .transitionAnimationScale, namespace: "global", key: "transition_animation_scale"),
        Source(setting: .animatorDurationScale, namespace: "global", key: "animator_duration_scale"),
        Source(setting: .highTextContrast, namespace: "secure", key: "high_text_contrast_enabled"),
        Source(setting: .colourInversion, namespace: "secure", key: "accessibility_display_inversion_enabled"),
        Source(setting: .colourCorrection, namespace: "secure", key: "accessibility_display_daltonizer_enabled"),
        Source(setting: .colourCorrectionMode, namespace: "secure", key: "accessibility_display_daltonizer"),
        Source(setting: .fontScale, namespace: "system", key: "font_scale"),
        Source(setting: .autoRotate, namespace: "system", key: "accelerometer_rotation"),
        Source(setting: .userRotation, namespace: "system", key: "user_rotation"),
    ]

    static let marker = "offsider-setting."

    static let script = sources.map { "echo \(marker)\($0.key)=$(settings get \($0.namespace) \($0.key))" }.joined(separator: "; ")
        + "; \(AndroidDeviceSettings.readNightMode); "
        + powerScript

    /// Only the `dumpsys power` lines `stay-awake` and `wake` read for the setting and the screen; no keyguard or lock settings.
    static let powerScript = "dumpsys power | grep -E '^  m(Wakefulness|StayOnWhilePluggedInSetting)=|^ *Display Power: state='; true"

    /// `Settings.Secure.ACCESSIBILITY_DISPLAY_DALTONIZER`: Android's own names for its correction modes.
    static let correctionModes: [Int: String] = [0: "greyscale", 11: "protanomaly", 12: "deuteranomaly", 13: "tritanomaly"]
    /// What Android applies when the mode was never set.
    static let defaultCorrectionMode = "deuteranomaly"

    static func parse(_ output: String) -> DeviceSettingsSnapshot {
        var snapshot = DeviceSettingsSnapshot()
        var raw: [DeviceSetting: String?] = [:]
        for source in sources {
            raw[source.setting] = AndroidAwakeState.value(of: marker + source.key, in: output)
        }
        for source in sources where source.setting != .colourCorrectionMode {
            let value = raw[source.setting] ?? nil
            if source.setting == .userRotation {
                snapshot.set(.userRotation, rotation(value).map { .number(Double($0)) })
                continue
            }
            switch source.setting.kind {
            case .number: snapshot.set(source.setting, scale(value, positive: source.setting == .fontScale).map { .number($0) })
            case .bool: snapshot.set(source.setting, flag(value).map { .bool($0) })
            case .text: break
            }
        }
        if snapshot[.colourCorrection] == .bool(true) {
            snapshot.set(.colourCorrectionMode, correctionMode(raw[.colourCorrectionMode] ?? nil).map { .text($0) })
        }
        if case .number(let scale)? = snapshot[.fontScale] {
            snapshot.set(.contentSize, .text(ContentSizeCategory.nearest(androidFontScale: scale).rawValue))
        } else {
            snapshot.set(.contentSize, nil)
        }
        snapshot.set(.appearance, AndroidDeviceSettings.parseNightMode(output).map { .text($0.name) })
        let stayOn = AndroidAwakeState.value(of: "mStayOnWhilePluggedInSetting", in: output).flatMap { Int($0) }
        snapshot.set(.stayAwake, stayOn.map { .bool(!PowerSources(rawValue: $0).isEmpty) })
        let wakefulness = AndroidAwakeState.value(of: "mWakefulness", in: output).flatMap(AndroidAwakeState.screenPower)
        let display = AndroidAwakeState.value(of: "Display Power: state", in: output)
        snapshot.set(.screen, wakefulness.map { .text(AndroidAwakeState.screenPower($0, display: display).rawValue) })
        return snapshot
    }

    /// `null` is a setting never written, which Android reads as 1; a missing line or anything but a finite number is unreadable.
    static func scale(_ value: String?, positive: Bool) -> Double? {
        guard let value = value?.trimmingCharacters(in: .whitespaces) else { return nil }
        if value == "null" { return 1 }
        guard let number = Double(value), number.isFinite, positive ? number > 0 : number >= 0 else { return nil }
        return number
    }

    /// `1` is on, and `0` or `null` (never written) is off.
    static func flag(_ value: String?) -> Bool? {
        switch value?.trimmingCharacters(in: .whitespaces) {
        case "1": return true
        case "0", "null": return false
        default: return nil
        }
    }

    /// `Surface.ROTATION_*` counted from the panel's natural orientation: `null` (never written) is 0, anything but 0 to 3 is unreadable.
    static func rotation(_ value: String?) -> Int? {
        guard let value = value?.trimmingCharacters(in: .whitespaces) else { return nil }
        if value == "null" { return 0 }
        guard let number = Int(value), (0...3).contains(number) else { return nil }
        return number
    }

    static func correctionMode(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces) else { return nil }
        if value == "null" { return defaultCorrectionMode }
        return Int(value).flatMap { correctionModes[$0] }
    }
}

extension AndroidBackend: DeviceSettingsReading {
    public func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot {
        AndroidSettingsSnapshot.parse(try await settingsShell(AndroidSettingsSnapshot.script, on: id.rawValue, timeout: .seconds(15)))
    }
}
