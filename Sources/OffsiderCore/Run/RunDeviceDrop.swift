import CryptoKit
import Darwin
import Foundation

/// Which failures mean a run's device has left the Mac, and the marker that lets its next success say it is back.
public enum RunDeviceDrop {
    /// The device is gone: no longer listed, or no longer on the cable. Android's adb `offline` state arrives as `device_not_ready`, so the caller says it apart.
    public static let reasons: Set<FailureReason> = [.deviceNotFound, .deviceNotWired]

    /// Every other reason a device is unavailable: it is still there, so its run records no drop.
    public static let stillThere: Set<FailureReason> = [
        .deviceNotBooted, .deviceNotReady, .deviceUnauthorised, .deviceLocked, .deviceAmbiguous, .avdNotFound, .deviceUntrusted, .developerModeOff,
        .devicePreparing, .uiAutomationOff, .systemPromptInFront, .certificateNotTrusted, .deviceNotAllowed, .metroPortNotAllowed,
    ]

    public static func isDrop(reason: String?, offline: Bool) -> Bool {
        offline || reason.flatMap(FailureReason.init(rawValue:)).map(reasons.contains) == true
    }

    public static let suffix = ".left"

    /// `<16 hex>.left` in the private `runs/` folder, so the name carries no serial.
    public static func fileName(_ device: RunDevice) -> String {
        let digest = SHA256.hash(data: Data("\(device.platform.rawValue):\(device.id)".utf8))
        return digest.prefix(8).map { unsafe String(format: "%02x", $0) }.joined() + suffix
    }
}

/// The run a device left and when; its next success writes `device_back` there once and removes it.
public struct RunDeviceDropMarker: Codable, Equatable, Sendable {
    public var version = 1
    public var dir: String
    public var leftAt: Date

    static let maximumBytes = 4096

    public init(dir: String, leftAt: Date) {
        self.dir = dir
        self.leftAt = leftAt
    }

    /// The device's marker, or nil when it has none; one `open` when it has none, and an unreadable one counts as none.
    public static func read(_ device: RunDevice, in directory: String) -> RunDeviceDropMarker? {
        read(named: RunDeviceDrop.fileName(device), in: directory)
    }

    public static func read(named name: String, in directory: String) -> RunDeviceDropMarker? {
        guard let data = try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: directory, maxBytes: maximumBytes),
              let marker = try? RunCoding.decoder.decode(RunDeviceDropMarker.self, from: data), marker.version == 1 else { return nil }
        return marker
    }

    /// Writes the marker only where none is, so of two commands that find the device gone one records the drop; false when one already was.
    public func claim(_ device: RunDevice, in directory: String) throws -> Bool {
        let target = (directory as NSString).appendingPathComponent(RunDeviceDrop.fileName(device))
        do {
            try RunFolder.writeNew(try RunCoding.encoder.encode(self), toPath: target)
            return true
        } catch let error as PrivateDirectoryError where error.kind == .system(operation: "open", code: EEXIST) {
            return false
        }
    }

    /// True only for the caller whose `unlink` removed it, so one success records the return.
    public static func release(_ device: RunDevice, in directory: String) -> Bool {
        unsafe unlink((directory as NSString).appendingPathComponent(RunDeviceDrop.fileName(device))) == 0
    }
}
