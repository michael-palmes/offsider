import Foundation

/// Power sources as Android's `BatteryManager.BATTERY_PLUGGED_*` bits.
public struct PowerSources: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let ac = PowerSources(rawValue: 1)
    public static let usb = PowerSources(rawValue: 2)
    public static let wireless = PowerSources(rawValue: 4)
    public static let dock = PowerSources(rawValue: 8)

    /// `ac`, `usb`, `wireless` and `dock` in bit order; unknown bits are left out.
    public var names: [String] {
        [(PowerSources.ac, "ac"), (.usb, "usb"), (.wireless, "wireless"), (.dock, "dock")].filter { contains($0.0) }.map(\.1)
    }

    /// `AC, USB, wireless and dock` for text output.
    public var summary: String {
        let words = names.map { $0.count <= 3 ? $0.uppercased() : $0 }
        guard words.count > 1 else { return words.first ?? "none" }
        return words.dropLast().joined(separator: ", ") + " and " + words[words.count - 1]
    }
}

/// Android's `mWakefulness`, dark whenever the display's own power state is: input reaches apps only while the screen is on.
public enum ScreenPower: String, Equatable, Sendable {
    case on
    case off
    /// Always-on display.
    case dozing
    /// A screen saver.
    case dreaming
}

/// The lock screen in front of apps; an app shown over it (occluding it) counts as hidden.
public enum LockScreen: Equatable, Sendable {
    case hidden
    /// Dismissed by `wm dismiss-keyguard`.
    case swipe
    /// A PIN, pattern or password.
    case secure

    public var name: String {
        switch self {
        case .hidden: return "hidden"
        case .swipe: return "swipe"
        case .secure: return "secure"
        }
    }
}

/// Screen, lock screen and stay-awake state from one adb round trip.
public struct AwakeReading: Equatable, Sendable {
    public var screen: ScreenPower
    public var lockScreen: LockScreen
    /// `pin`, `pattern` or `password` when a credential is set and lock settings name it, `none` when they or the keyguard say there is none.
    public var credential: String?
    /// The keyguard's `secure` line: a credential is set, whatever its type; nil when not read (Android 17 prints none).
    public var keyguardSecure: Bool?
    /// The stay-awake setting: the sources that keep the screen on while charging.
    public var stayAwake: PowerSources
    /// Empty when not charging.
    public var charging: PowerSources
    public var screenTimeoutMilliseconds: Int?
    /// A device policy caps the screen timeout, which makes Android ignore stay awake.
    public var timeoutCappedByPolicy: Bool
    /// `ro.product.manufacturer`, read in the same round trip, for naming a phone.
    public var maker: String?
    /// False until the first unlock since boot (credential-encrypted storage locked); nil when not read.
    public var userUnlocked: Bool?
    /// `MemTotal` from `/proc/meminfo`; nil when not read.
    public var memTotalKB: Int?
    /// The lock screen still up beneath an app shown over it, such as an alarm or a call; `.hidden` when nothing covers one.
    public var coveredLock: LockScreen

    public init(
        screen: ScreenPower,
        lockScreen: LockScreen,
        credential: String? = nil,
        stayAwake: PowerSources = [],
        charging: PowerSources = [],
        screenTimeoutMilliseconds: Int? = nil,
        timeoutCappedByPolicy: Bool = false,
        maker: String? = nil,
        userUnlocked: Bool? = nil,
        memTotalKB: Int? = nil,
        keyguardSecure: Bool? = nil,
        coveredLock: LockScreen = .hidden
    ) {
        self.screen = screen
        self.lockScreen = lockScreen
        self.credential = credential
        self.keyguardSecure = keyguardSecure
        self.stayAwake = stayAwake
        self.charging = charging
        self.screenTimeoutMilliseconds = screenTimeoutMilliseconds
        self.timeoutCappedByPolicy = timeoutCappedByPolicy
        self.maker = maker
        self.userUnlocked = userUnlocked
        self.memTotalKB = memTotalKB
        self.coveredLock = coveredLock
    }

    /// A PIN, pattern or password is set: named by lock settings, else said by the keyguard.
    public var hasCredential: Bool { credential.map { $0 != "none" } ?? (keyguardSecure == true) }

    /// Set up with a credential and not unlocked since boot: apps cannot start until someone unlocks it.
    public var awaitsFirstUnlock: Bool { hasCredential && userUnlocked == false }

    /// Input reaches the app in front.
    public var isUsable: Bool { screen == .on && lockScreen == .hidden }

    /// Stay awake keeps the screen on right now: a chosen source is charging and no policy overrides it.
    public var staysAwake: Bool { !stayAwake.intersection(charging).isEmpty && !timeoutCappedByPolicy }

    /// `PIN`, `pattern` or `password`, else `PIN, pattern or password`.
    public var credentialName: String {
        switch credential {
        case "pin": return "PIN"
        case let name?: return name
        case nil: return "PIN, pattern or password"
        }
    }

    public var uncovered: AwakeReading {
        var reading = self
        reading.lockScreen = coveredLock
        return reading
    }

    public var lockScreenName: String { lockScreen == .secure ? "\(credentialName) lock screen" : "lock screen" }

    /// `30 min`, `15 s`, `never`; nil when unknown.
    public var screenTimeoutSummary: String? {
        guard let milliseconds = screenTimeoutMilliseconds else { return nil }
        if milliseconds >= Int(Int32.max) { return "never" }
        let seconds = milliseconds / 1000
        if seconds >= 3600, seconds % 3600 == 0 { return "\(seconds / 3600) h" }
        if seconds >= 60, seconds % 60 == 0 { return "\(seconds / 60) min" }
        return "\(seconds) s"
    }

    /// One phrase for the screen and lock screen: `on and unlocked`, `off, PIN lock screen`.
    public var screenSummary: String {
        let screen: String
        switch self.screen {
        case .on: screen = "on"
        case .off: screen = "off"
        case .dozing: screen = "off (always-on display)"
        case .dreaming: screen = "showing a screen saver"
        }
        switch lockScreen {
        case .hidden where coveredLock != .hidden: return "\(screen), an app over the \(uncovered.lockScreenName)"
        case .hidden: return "\(screen) and unlocked"
        case .swipe: return "\(screen), swipe lock screen showing"
        case .secure: return "\(screen), \(credentialName) lock screen showing"
        }
    }
}

/// What typing a saved code did.
public struct UnlockAttempt: Equatable, Sendable {
    /// False when the screen turned off or the lock screen went before typing, so nothing was sent.
    public let typed: Bool
    public let reading: AwakeReading

    public init(typed: Bool, reading: AwakeReading) {
        self.typed = typed
        self.reading = reading
    }
}

/// What `wake` did and found.
public struct WakeOutcome: Equatable, Sendable {
    public let previous: AwakeReading
    public let current: AwakeReading
    /// `KEYCODE_WAKEUP`, `dismiss-keyguard`, `code` (never the code itself) and `statusbar collapse`, in the order sent.
    public let sent: [String]

    public static let shadeCollapse = "statusbar collapse"

    /// An open notification shade or quick settings panel was closed.
    public var closedShade: Bool { sent.contains(Self.shadeCollapse) }

    /// Something was sent to turn the screen on or unlock it.
    public var wokeScreen: Bool { sent.contains { $0 != Self.shadeCollapse } }

    public init(previous: AwakeReading, current: AwakeReading, sent: [String]) {
        self.previous = previous
        self.current = current
        self.sent = sent
    }
}

/// What `boot` and `doctor` know about a device's lock: the credential, a saved code, and whether it was unlocked since boot.
public struct LockReport: Codable, Equatable, Sendable {
    /// `none`, `pin`, `pattern` or `password`; nil when unreadable.
    public let type: String?
    public let savedCode: Bool
    /// Any marker, whatever its outcome: Offsider will not type the saved code.
    public let lastAttemptFailed: Bool
    public let lastAttempt: UnlockAttemptRecord?
    public let userUnlocked: Bool?
    public let screen: String?
    public let lockScreen: String?

    public init(type: String?, savedCode: Bool, lastAttempt: UnlockAttemptRecord?, userUnlocked: Bool?, screen: String?, lockScreen: String?) {
        self.type = type
        self.savedCode = savedCode
        self.lastAttemptFailed = lastAttempt != nil
        self.lastAttempt = lastAttempt
        self.userUnlocked = userUnlocked
        self.screen = screen
        self.lockScreen = lockScreen
    }

    /// Null lock fields when the state could not be read.
    public init(_ reading: AwakeReading?, savedCode: Bool, lastAttempt: UnlockAttemptRecord?) {
        self.init(
            type: reading?.credential,
            savedCode: savedCode,
            lastAttempt: lastAttempt,
            userUnlocked: reading?.userUnlocked,
            screen: reading?.screen.rawValue,
            lockScreen: reading?.lockScreen.name
        )
    }

    /// The record that stops Offsider typing a code saved for a PIN or password.
    public var blockingAttempt: UnlockAttemptRecord? {
        savedCode && type != "pattern" ? lastAttempt : nil
    }

    /// A saved code Offsider will type, so the step is one `wake --unlock`, not a person.
    public var typesSavedCode: Bool {
        savedCode && type != "pattern" && blockingAttempt == nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(savedCode, forKey: .savedCode)
        try container.encode(lastAttemptFailed, forKey: .lastAttemptFailed)
        try container.encode(lastAttempt, forKey: .lastAttempt)
        try container.encode(userUnlocked, forKey: .userUnlocked)
        try container.encode(screen, forKey: .screen)
        try container.encode(lockScreen, forKey: .lockScreen)
    }

    /// `wake --unlock` types digits and letters, so a pattern is a person's job.
    public static let patternHint = "Unlock it on the device: `offsider wake --unlock` types a PIN or password, never a pattern."

    /// The next step for a device that may need unlocking; `codeKey` is what its code is saved under, an emulator's AVD name rather than its serial.
    public func unlockHint(deviceID: String, codeKey: String) -> String {
        if type == "pattern" {
            return LockReport.patternHint
        }
        if !savedCode {
            return "Unlock it on the device, or save its code in your own terminal with `\(UnlockCodeScreen.setCommand(codeKey))`, then run `offsider wake --unlock --device \(deviceID)`."
        }
        if let blockingAttempt {
            return blockingAttempt.fix(device: codeKey)
        }
        return "Run `offsider wake --unlock --device \(deviceID)` once to type the saved code; on a phone that is not a test device it asks for Touch ID first."
    }
}

extension DeviceStateReport {
    static func lock(_ report: LockReport) -> OrderedJSON {
        .object([
            ("type", .optional(report.type) { .string($0) }),
            ("savedCode", .bool(report.savedCode)),
            ("lastAttemptFailed", .bool(report.lastAttemptFailed)),
            ("lastAttempt", .optional(report.lastAttempt) { attempt($0) }),
            ("userUnlocked", .optional(report.userUnlocked) { .bool($0) }),
            ("screen", .optional(report.screen) { .string($0) }),
            ("lockScreen", .optional(report.lockScreen) { .string($0) }),
        ])
    }

    static func attempt(_ record: UnlockAttemptRecord) -> OrderedJSON {
        .object([
            ("outcome", .string(record.outcome.rawValue)),
            ("at", .optional(record.at) { .string($0.formatted(.iso8601)) }),
            ("credential", .optional(record.credential) { .string($0) }),
        ])
    }

    static func screen(_ reading: AwakeReading) -> OrderedJSON {
        .object([
            ("screen", .string(reading.screen.rawValue)),
            ("lockScreen", .string(reading.lockScreen.name)),
            ("credential", .optional(reading.credential) { .string($0) }),
        ])
    }

    public static func stayAwake(_ action: String, current: AwakeReading, previous: AwakeReading?, on device: DeviceID) -> String {
        OrderedJSON.object(header(action, device: device) + [
            ("stayAwake", .bool(!current.stayAwake.isEmpty)),
            ("previous", .optional(previous) { .bool(!$0.stayAwake.isEmpty) }),
            ("sources", .array(current.stayAwake.names.map { .string($0) })),
            ("charging", .array(current.charging.names.map { .string($0) })),
            ("effective", .bool(current.staysAwake)),
            ("timeoutCappedByPolicy", .bool(current.timeoutCappedByPolicy)),
            ("screenTimeoutMs", .optional(current.screenTimeoutMilliseconds) { .integer($0) }),
            ("current", screen(current)),
        ]).rendered(compact: true)
    }

    public static func wake(_ outcome: WakeOutcome, on device: DeviceID) -> String {
        OrderedJSON.object(header("wake", device: device) + [
            ("sent", .array(outcome.sent.map { .string($0) })),
            ("previous", screen(outcome.previous)),
            ("current", screen(outcome.current)),
        ]).rendered(compact: true)
    }

    /// `unlock-code`: whether a code is saved, never the code.
    public static func unlockCode(_ action: String, device: String, saved: Bool, lastAttempt: UnlockAttemptRecord?) -> String {
        OrderedJSON.object([
            ("version", .integer(1)),
            ("action", .string(action)),
            ("device", .string(device)),
            ("saved", .bool(saved)),
            ("lastAttemptFailed", .bool(lastAttempt != nil)),
            ("lastAttempt", .optional(lastAttempt) { attempt($0) }),
        ]).rendered(compact: true)
    }
}
