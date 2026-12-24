import Foundation

/// `--session-idle <seconds>`: the warm session idle time for every broker kind, in place of the three variables, which it beats.
public enum SessionIdleOption {
    public static let option = "--session-idle"
    public static let range: ClosedRange<Int> = 1...3600
    /// The simulator HID broker's, the Android helper broker's and the iPhone or iPad session broker's idle variables.
    public static let variables = [SimulatorSessionSettings.idleVariable, "OFFSIDER_ANDROID_SESSION_IDLE", "OFFSIDER_IOS_SESSION_IDLE"]

    /// What this process's `--session-idle` asked for; nil without the option.
    nonisolated(unsafe) public static var chosen: Int?

    /// The most seconds a session on a physical device may stay warm: its broker's own default on a phone in personal use, so there a setting can only shorten it.
    public static func limit(_ platform: DevicePlatform, testDevice: Bool) -> Int {
        if testDevice { return range.upperBound }
        switch platform {
        case .ios: return 300
        case .android: return 60
        }
    }

    /// Why `seconds` is too long for a phone in personal use on `platform`, naming the limit; nil when it fits or no option was given.
    public static func personalPhoneRefusal(_ seconds: Int?, platform: DevicePlatform, device: String) -> String? {
        let limit = limit(platform, testDevice: false)
        guard let seconds, seconds > limit else { return nil }
        return "\(device) is in personal use, not a test device, so --session-idle may be at most \(limit) seconds on it (up to \(range.upperBound) only on simulators, emulators and test devices). Nothing was sent."
    }

    /// The variables that lengthen a session on a physical device; a phone keeps Android's helper warm only with `OFFSIDER_ANDROID_SESSION=on`.
    public static func deviceVariables(_ platform: DevicePlatform, environment: [String: String]) -> [String] {
        switch platform {
        case .ios: return ["OFFSIDER_IOS_SESSION_IDLE", "OFFSIDER_IOS_RUNNER_IDLE"]
        case .android: return environment["OFFSIDER_ANDROID_SESSION"]?.lowercased() == "on" ? ["OFFSIDER_ANDROID_SESSION_IDLE"] : []
        }
    }

    /// Names each variable that asks for more than a phone in personal use takes, with the limit used instead; nil when none does.
    public static func heldNote(environment: [String: String], platform: DevicePlatform, device: String) -> String? {
        let limit = limit(platform, testDevice: false)
        let held = deviceVariables(platform, environment: environment).compactMap { name -> String? in
            guard let seconds = environment[name].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), seconds > limit else { return nil }
            return "\(name)=\(seconds)"
        }
        guard !held.isEmpty else { return nil }
        return "\(held.joined(separator: " and ")) \(held.count == 1 ? "is" : "are") held to \(limit) seconds on \(device), which is in personal use (up to \(range.upperBound) only on simulators, emulators and test devices)."
    }

    /// A whole number of seconds in `range`, else nil.
    public static func seconds(_ value: String) -> Int? {
        guard let seconds = Int(value.trimmingCharacters(in: .whitespaces)), range.contains(seconds) else { return nil }
        return seconds
    }

    /// Sets each idle variable in this process before any backend reads it, so a broker it starts inherits the same; false when one could not be set.
    @discardableResult
    public static func apply(_ seconds: Int) -> Bool {
        variables.allSatisfy { unsafe setenv($0, String(seconds), 1) == 0 }
    }
}
