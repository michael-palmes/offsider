import Foundation

/// The fixed list `device-settings` reads, in JSON and docs order. There is no way to read a setting outside it.
public enum DeviceSetting: String, CaseIterable, Sendable {
    case appearance
    case contentSize
    case fontScale
    case windowAnimationScale
    case transitionAnimationScale
    case animatorDurationScale
    case reduceMotion
    case increaseContrast
    case highTextContrast
    case colourInversion
    case colourCorrection
    case colourCorrectionMode
    case stayAwake
    case screen
    case autoRotate
    case userRotation

    public enum Kind: String, Sendable {
        case bool, number
        case text = "string"
    }

    public var kind: Kind {
        switch self {
        case .appearance, .contentSize, .colourCorrectionMode, .screen: return .text
        case .fontScale, .windowAnimationScale, .transitionAnimationScale, .animatorDurationScale, .userRotation: return .number
        case .reduceMotion, .increaseContrast, .highTextContrast, .colourInversion, .colourCorrection, .stayAwake, .autoRotate: return .bool
        }
    }

    public var label: String {
        switch self {
        case .appearance: return "Appearance"
        case .contentSize: return "Text size"
        case .fontScale: return "Font scale"
        case .windowAnimationScale: return "Window animations"
        case .transitionAnimationScale: return "Transition animations"
        case .animatorDurationScale: return "Animator duration"
        case .reduceMotion: return "Reduce motion"
        case .increaseContrast: return "Increase contrast"
        case .highTextContrast: return "High contrast text"
        case .colourInversion: return "Colour inversion"
        case .colourCorrection: return "Colour correction"
        case .colourCorrectionMode: return "Correction mode"
        case .stayAwake: return "Stay awake"
        case .screen: return "Screen"
        case .autoRotate: return "Auto-rotate"
        case .userRotation: return "User rotation"
        }
    }
}

public enum DeviceSettingValue: Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case text(String)

    var kind: DeviceSetting.Kind {
        switch self {
        case .bool: return .bool
        case .number: return .number
        case .text: return .text
        }
    }

    var json: OrderedJSON {
        switch self {
        case .bool(let value): return .bool(value)
        case .number(let value): return .number(value)
        case .text(let value): return .string(value)
        }
    }

    /// `on`, `off`, `1.5` or the text.
    public var display: String {
        switch self {
        case .bool(let value): return value ? "on" : "off"
        case .number(let value): return DeviceSettingsReport.number(value)
        case .text(let value): return value
        }
    }
}

/// What one read found: a value for each setting the platform reports, and the ones it reported in a form Offsider did not recognise.
public struct DeviceSettingsSnapshot: Equatable, Sendable {
    public private(set) var values: [DeviceSetting: DeviceSettingValue] = [:]
    public private(set) var unreadable: Set<DeviceSetting> = []

    public init() {}

    public subscript(_ setting: DeviceSetting) -> DeviceSettingValue? { values[setting] }

    /// Nil, or a value of the wrong kind, marks it unreadable, so the JSON never changes type for a key.
    public mutating func set(_ setting: DeviceSetting, _ value: DeviceSettingValue?) {
        guard let value, value.kind == setting.kind else {
            unreadable.insert(setting)
            values[setting] = nil
            return
        }
        values[setting] = value
        unreadable.remove(setting)
    }

    public var unreadableInOrder: [DeviceSetting] { DeviceSetting.allCases.filter(unreadable.contains) }
}

/// Optional capability: a read-only snapshot of the fixed settings list, with no device lock and no change.
@MainActor
public protocol DeviceSettingsReading: DeviceBackend {
    func deviceSettings(on id: DeviceID) async throws -> DeviceSettingsSnapshot
}

extension DeviceSettingsReport {
    /// Every key on every platform, null for what it does not report.
    public static func snapshot(_ snapshot: DeviceSettingsSnapshot, on device: DeviceID) -> String {
        OrderedJSON.object([
            ("version", .integer(1)),
            ("device", .string(device.rawValue)),
            ("platform", .string(device.platform.rawValue)),
            ("settings", .object(DeviceSetting.allCases.map { ($0.rawValue, .optional(snapshot[$0]) { $0.json }) })),
            ("unreadable", .array(snapshot.unreadableInOrder.map { .string($0.rawValue) })),
        ]).rendered(compact: true)
    }

    /// One `key: value` line per setting the device reported.
    public static func snapshotLines(_ snapshot: DeviceSettingsSnapshot) -> String {
        let lines = DeviceSetting.allCases.compactMap { setting in snapshot[setting].map { "\(setting.rawValue): \($0.display)" } }
        return lines.isEmpty ? "No device settings reported." : lines.joined(separator: "\n")
    }

    /// The stderr note naming settings the device gave in an unknown form, or nil.
    public static func unreadableNote(_ snapshot: DeviceSettingsSnapshot, on device: DeviceID) -> String? {
        let names = snapshot.unreadableInOrder.map(\.rawValue)
        guard !names.isEmpty else { return nil }
        return "\(device.rawValue) gave \(names.joined(separator: ", ")) in a form Offsider does not recognise, so \(names.count == 1 ? "it reads" : "they read") null."
    }
}

/// An iOS simulator's accessibility switches, from the same `defaults export` of `com.apple.Accessibility` that `screen-reader` reads.
public enum SimulatorAccessibilitySettings {
    static let keys: [(setting: DeviceSetting, key: String)] = [
        (.reduceMotion, "ReduceMotionEnabled"),
        (.increaseContrast, "DarkenSystemColors"),
        (.colourInversion, "InvertColorsEnabled"),
    ]

    public static func readArguments(udid: String) -> [String] { SimulatorScreenReader.readArguments(udid: udid) }

    /// A key never written is off, as a fresh simulator has it; a value that is not a number or boolean, or an export that is not a property list, is unreadable.
    public static func apply(_ export: String?, to snapshot: inout DeviceSettingsSnapshot) {
        let object = export.flatMap { unsafe (try? PropertyListSerialization.propertyList(from: Data($0.utf8), format: nil)) as? [String: Any] }
        for (setting, key) in keys {
            guard let object else {
                snapshot.set(setting, nil)
                continue
            }
            guard let value = object[key] else {
                snapshot.set(setting, .bool(false))
                continue
            }
            snapshot.set(setting, (value as? NSNumber).map { .bool($0.boolValue) })
        }
    }
}
