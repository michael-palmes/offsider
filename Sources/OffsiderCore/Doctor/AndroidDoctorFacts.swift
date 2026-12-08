import Foundation

/// What the Android doctor probe read; plain values so the verdicts stay pure.
public enum AndroidSDKFact: Equatable, Sendable {
    /// `source` is the variable name, `default location` or `adb on PATH`.
    case found(root: String, source: String, adbPath: String)
    case variableWithoutAdb(variable: String, message: String)
    case notFound
}

public enum AdbBinaryFact: Equatable, Sendable {
    /// `version` is the release with its revision, such as `37.0.0-14910828`; `protocolVersion` is 41 for `1.0.41`.
    case version(String, protocolVersion: Int?)
    case failed(String)
}

public enum AdbServerFact: Equatable, Sendable {
    case answering(endpoint: String, version: Int)
    case notRunning(endpoint: String)
    case noAnswer(endpoint: String, detail: String)
    /// `ADB_SERVER_SOCKET` or the port setting points off this Mac, or cannot be read.
    case badSetting(String)
}

/// The program behind the adb server's TCP port, found from the process that accepted doctor's own connection; paths resolved.
public enum AdbServerOwnerFact: Equatable, Sendable {
    case sdkAdb(String)
    case other(executable: String, pid: Int32, sdkAdb: String)
}

public enum AdbMDNSFact: Equatable, Sendable {
    case disabled(String)
    case active(String)
    case unknown(String)
}

public enum HelperBundleFact: Equatable, Sendable {
    case ok(version: String, protocolVersion: Int)
    case problem(String)
}

/// One `host:devices-l` row; only the named device is queried, so others carry adb's state alone.
public struct AndroidDeviceRow: Codable, Equatable, Sendable {
    public let serial: String
    /// `emulator` for `emulator-<port>` serials, otherwise `other`.
    public let kind: String
    public let state: String
    public let avd: String?
    public let apiLevel: Int?

    public init(serial: String, kind: String, state: String, avd: String?, apiLevel: Int?) {
        self.serial = serial
        self.kind = kind
        self.state = state
        self.avd = avd
        self.apiLevel = apiLevel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(serial, forKey: .serial)
        try container.encode(kind, forKey: .kind)
        try container.encode(state, forKey: .state)
        try container.encode(avd, forKey: .avd)
        try container.encode(apiLevel, forKey: .apiLevel)
    }
}

public struct AndroidHostFacts: Equatable, Sendable {
    public var sdk: AndroidSDKFact
    public var adb: AdbBinaryFact?
    public var server: AdbServerFact?
    /// Nil for a Unix socket, or when the owner could not be read.
    public var serverOwner: AdbServerOwnerFact?
    public var mdns: AdbMDNSFact?
    /// `Pkg.Revision` of the emulator package; nil when it is not installed.
    public var emulatorRevision: String?
    public var helperBundle: HelperBundleFact
    /// Nil when the server did not answer.
    public var devices: [AndroidDeviceRow]?

    public init(
        sdk: AndroidSDKFact,
        adb: AdbBinaryFact? = nil,
        server: AdbServerFact? = nil,
        mdns: AdbMDNSFact? = nil,
        emulatorRevision: String? = nil,
        helperBundle: HelperBundleFact,
        devices: [AndroidDeviceRow]? = nil
    ) {
        self.sdk = sdk
        self.adb = adb
        self.server = server
        self.mdns = mdns
        self.emulatorRevision = emulatorRevision
        self.helperBundle = helperBundle
        self.devices = devices
    }
}

public enum AndroidDeviceStateFact: Equatable, Sendable {
    case booted
    case booting
    /// Booted to full-disk encryption's PIN prompt (`BootPINPrompt`); nothing else on it is read.
    case bootPINPrompt
    case offline
    case unauthorised
    case other(String)
    case notFound(String)
}

public enum EmulatorGrpcFact: Equatable, Sendable {
    case forcedAdb
    case noDiscoveryFile(forced: Bool)
    case noGrpcPort(forced: Bool)
    /// `auth` is `token` or `jwt`, never the credential itself.
    case connected(endpoint: String, auth: String, statusMilliseconds: Int, booted: Bool)
    case failed(String, forced: Bool)
}

public struct UiAutomationFact: Equatable, Sendable {
    public let accessibilityEnabled: Bool?
    public let enabledServices: [String]
    public let offsiderHelperPids: [Int32]
    /// The device pid of the helper Offsider keeps warm between commands, when one is running.
    public var warmHelperPid: Int32?

    public init(accessibilityEnabled: Bool?, enabledServices: [String], offsiderHelperPids: [Int32], warmHelperPid: Int32? = nil) {
        self.accessibilityEnabled = accessibilityEnabled
        self.enabledServices = enabledServices
        self.offsiderHelperPids = offsiderHelperPids
        self.warmHelperPid = warmHelperPid
    }

    /// Every running Offsider helper is the warm one.
    public var onlyWarmHelper: Bool {
        guard let warmHelperPid, !offsiderHelperPids.isEmpty else { return false }
        return offsiderHelperPids.allSatisfy { $0 == warmHelperPid }
    }
}

public enum HelperProbeFact: Equatable, Sendable {
    /// `pingMilliseconds` is nil when a warm helper was serving a command, so it was not pinged.
    case ready(launchMilliseconds: Int, pushed: Bool, helloMilliseconds: Int, pingMilliseconds: Int?, protocolVersion: Int, sdkInt: Int)
    case busy(String)
    case unavailable(String)
    case forcedOff
}

/// Whether a lock screen code is saved for the device, read from the Keychain's attributes only.
public struct UnlockCodeFact: Equatable, Sendable {
    public var saved: Bool
    public var lastAttempt: UnlockAttemptRecord?
    /// Why the login Keychain could not say whether a code is saved, such as `the login Keychain is locked`; nil when it answered.
    public var unreadable: String?

    public init(saved: Bool, lastAttempt: UnlockAttemptRecord?, unreadable: String? = nil) {
        self.saved = saved
        self.lastAttempt = lastAttempt
        self.unreadable = unreadable
    }
}

public struct AndroidDeviceFacts: Equatable, Sendable {
    public var id: String
    public var serial: String?
    public var avdName: String?
    public var state: AndroidDeviceStateFact
    public var apiLevel: Int?
    public var release: String?
    public var abi: String?
    public var grpc: EmulatorGrpcFact?
    public var uiAutomation: UiAutomationFact?
    public var helper: HelperProbeFact?
    /// `reverse:list-forward` lines; nil when the list could not be read.
    public var reverses: [String]?
    /// The ports whose reverse `rn open` set during the phone's current adb connection.
    public var offsiderReverses: [Int] = []
    /// The system WebView's version from `dumpsys webviewupdate`; nil when it could not be read.
    public var webViewVersion: String?
    /// A USB phone: its state comes from the device list, and emulator-only checks are skipped.
    public var isPhysical = false
    public var model: String?
    /// Screen, lock screen and stay awake; nil when they could not be read.
    public var awake: AwakeReading?
    /// The emulator process's `phys_footprint` on the Mac; nil for a phone or when it could not be read.
    public var emulatorFootprintBytes: UInt64?
    /// `adb_allowed_connection_time` as read, where `null` is the 7-day default; phones only.
    public var adbAuthorisationTimeout: String?
    /// A phone's battery percentage and temperature in tenths of a degree Celsius, from `dumpsys battery`; doctor reads them on phones only.
    public var batteryLevel: Int?
    public var batteryTenthsCelsius: Int?
    /// `ota_disable_automatic_update` as read, where `1` turns automatic system updates off; phones only.
    public var automaticUpdatesDisabled: String?
    /// Filled by the executable, which owns the Keychain, only when the device has a credential.
    public var unlockCode: UnlockCodeFact?

    /// What `doctor --json` reports as `device.lock`.
    public var lockReport: LockReport {
        LockReport(awake, savedCode: unlockCode?.saved ?? false, lastAttempt: unlockCode?.lastAttempt)
    }

    /// What its unlock code is saved under: a phone's serial, an emulator's AVD name.
    public var unlockCodeKey: String {
        isPhysical ? (serial ?? id) : (avdName ?? serial ?? id)
    }

    public init(id: String, serial: String? = nil, avdName: String? = nil, state: AndroidDeviceStateFact) {
        self.id = id
        self.serial = serial
        self.avdName = avdName
        self.state = state
    }
}
