import Foundation

/// `--session-idle <seconds>`: the warm session idle time for every broker kind, in place of the three variables, which it beats.
public enum SessionIdleOption {
    public static let option = "--session-idle"
    public static let range: ClosedRange<Int> = 1...3600
    /// The simulator HID broker's, the Android helper broker's and the iPhone or iPad session broker's idle variables.
    public static let variables = [SimulatorSessionSettings.idleVariable, "OFFSIDER_ANDROID_SESSION_IDLE", "OFFSIDER_IOS_SESSION_IDLE"]

    /// What this process's `--session-idle` asked for; nil without the option.
    nonisolated(unsafe) public static var chosen: Int?

    /// The most a phone in personal use takes: its broker's own default, so there the option can only shorten its session.
    public static let personalPhoneLimits: [DevicePlatform: Int] = [.ios: 300, .android: 60]

    /// Why `seconds` is too long for a phone in personal use on `platform`, naming the limit; nil when it fits or no option was given.
    public static func personalPhoneRefusal(_ seconds: Int?, platform: DevicePlatform, device: String) -> String? {
        guard let seconds, let limit = personalPhoneLimits[platform], seconds > limit else { return nil }
        return "\(device) is in personal use, not a test device, so --session-idle may be at most \(limit) seconds on it (up to \(range.upperBound) only on simulators, emulators and test devices). Nothing was sent."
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
