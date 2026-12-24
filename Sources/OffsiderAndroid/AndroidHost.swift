import Darwin
import Foundation
import OffsiderCore

public enum AndroidLogLevel: Sendable {
    case debug
    case info
    /// Something Offsider put right by itself, said once on stderr and in `--json` `notes`.
    case note
    case warning
}

public typealias AndroidLog = @Sendable (_ level: AndroidLogLevel, _ message: String) -> Void

/// The file reads Android discovery needs; a protocol so tests can make a file vanish mid-scan.
protocol FileSystemProbe: Sendable {
    func fileExists(atPath path: String) -> Bool
    func isExecutableFile(atPath path: String) -> Bool
    func contents(atPath path: String) -> Data?
    /// Entry names, or an empty list when the directory is missing or unreadable.
    func contentsOfDirectory(atPath path: String) -> [String]
    func resolvingSymlinks(inPath path: String) -> String
    func removeItem(atPath path: String) throws
}

extension FileSystemProbe {
    func removeItem(atPath path: String) throws {
        try FileManager.default.removeItem(atPath: path)
    }
}

protocol HostProcessRunning: Sendable {
    func capture(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval
    ) async throws -> ProcessCaptureResult
}

struct LocalFileSystem: FileSystemProbe {
    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func isExecutableFile(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Through `UntrustedRead`: the emulator's `running/` folder and AVD files are anyone's to plant a FIFO or symlink in.
    func contents(atPath path: String) -> Data? {
        UntrustedRead.contents(atPath: path)
    }

    func contentsOfDirectory(atPath path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }

    func resolvingSymlinks(inPath path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

struct LocalProcessRunner: HostProcessRunning {
    func capture(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval
    ) async throws -> ProcessCaptureResult {
        try await ProcessCapture.run(executable: executable, arguments: arguments, environment: environment, timeout: timeout)
    }
}

/// Everything Android code reads from the Mac, injected so unit tests never reach the real SDK or adb.
public struct AndroidHost: Sendable {
    public var environment: [String: String]
    public var homeDirectory: URL
    var files: any FileSystemProbe
    var adbConnector: any AdbConnecting
    var emulatorConnector: any EmulatorConnecting
    var processes: any HostProcessRunning
    var isProcessAlive: @Sendable (Int32) -> Bool
    /// The executable of a running process, or nil when it has gone or cannot be read.
    var processPath: @Sendable (Int32) -> String?
    /// When a running process started, or nil when it has gone.
    var processStartTime: @Sendable (Int32) -> Date?
    /// A running emulator's `phys_footprint` on the Mac; `live` reads it, other hosts read none.
    var processFootprint: @Sendable (Int32) -> UInt64? = { _ in nil }
    /// Sends a signal to a process; only `shutdown` uses it, on an emulator it has matched to its discovery file.
    var signalProcess: @Sendable (Int32, Int32) -> Bool = { kill($0, $1) == 0 }
    var sleep: @Sendable (Duration) async throws -> Void
    var launcher: any EmulatorLaunching
    /// Monotonic time for deadlines; tests advance it with their recorded sleeps.
    var uptime: @Sendable () -> Duration
    /// The helper dex and manifest; the executable reads its bundle, tests inject bytes, the default has none.
    var helperDex: @Sendable () throws -> HelperDex
    /// Locks a serial for this command before its helper or uiautomator takes the UiAutomation slot; a no-op by default.
    public var claimDevice: @Sendable (String) async throws -> Void = { _ in }
    /// Phase lines for `OFFSIDER_TIMINGS=1`; disabled unless the executable turns it on.
    public var timing: AndroidTiming
    /// The private `displays/` directory for the display cache, or nil for none; none by default.
    public var displayCacheDirectory: @Sendable () -> String? = { nil }
    /// Where the device-state overrides Offsider set on phones are recorded; `true` creates it. Nil records none, so a phone's posture is refused.
    public var postureRecordDirectory: @Sendable (Bool) -> String? = { _ in nil }
    /// Where the airplane mode Offsider turned on is recorded; `true` creates it. Nil records none, so turning it on is refused.
    public var airplaneRecordDirectory: @Sendable (Bool) -> String? = { _ in nil }
    /// Where the TalkBack Offsider turned on is recorded; `true` creates it. Nil records none, so turning it on is refused.
    public var screenReaderRecordDirectory: @Sendable (Bool) -> String? = { _ in nil }
    /// How a command reaches or starts the broker that keeps the helper warm; nil keeps one helper per command, the default.
    public var helperBroker: HelperBrokerHost?
    /// The private `reverses/` directory recording each adb reverse Offsider set, made only when `create`; nil sets none, the default.
    public var metroReverseDirectory: @Sendable (_ create: Bool) -> String? = { _ in nil }

    init(
        environment: [String: String],
        homeDirectory: URL,
        files: any FileSystemProbe = LocalFileSystem(),
        adbConnector: any AdbConnecting = PosixAdbConnector(),
        emulatorConnector: any EmulatorConnecting = GrpcEmulatorConnector(),
        processes: any HostProcessRunning = LocalProcessRunner(),
        isProcessAlive: @escaping @Sendable (Int32) -> Bool = { AndroidHost.processIsAlive($0) },
        processPath: @escaping @Sendable (Int32) -> String? = { AndroidHost.executablePath(of: $0) },
        processStartTime: @escaping @Sendable (Int32) -> Date? = { ProcessStartTime.date(of: $0) },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        launcher: any EmulatorLaunching = DetachedProcess(),
        uptime: @escaping @Sendable () -> Duration = { .seconds(ProcessInfo.processInfo.systemUptime) },
        helperDex: @escaping @Sendable () throws -> HelperDex = AndroidHost.noHelper,
        timing: AndroidTiming = .disabled
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.files = files
        self.adbConnector = adbConnector
        self.emulatorConnector = emulatorConnector
        self.processes = processes
        self.isProcessAlive = isProcessAlive
        self.processPath = processPath
        self.processStartTime = processStartTime
        self.sleep = sleep
        self.launcher = launcher
        self.uptime = uptime
        self.helperDex = helperDex
        self.timing = timing
    }

    /// The library's default: no bundle, so tests and other hosts never start a helper by accident.
    public static let noHelper: @Sendable () throws -> HelperDex = { throw HelperDexError.notBundled("no helper was given") }

    /// `HOME` wins over the account's home folder, so a test run with an empty `HOME` sees no SDK or AVDs.
    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        helperDex: @escaping @Sendable () throws -> HelperDex = AndroidHost.noHelper,
        timing: AndroidTiming = .disabled
    ) -> AndroidHost {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        var host = AndroidHost(environment: environment, homeDirectory: home, helperDex: helperDex, timing: timing)
        host.processFootprint = { ProcessMemory.of($0)?.footprintBytes }
        return host
    }

    /// The private directory's `postures/`, made 0700 when `create`; nil when it is missing or not private.
    public static let privatePostureRecords: @Sendable (Bool) -> String? = { create in
        let name = AndroidPostureRecord.directoryName
        return create ? try? OffsiderPrivateDirectory.ensureSubdirectory(name) : (try? OffsiderPrivateDirectory.existingSubdirectory(name)) ?? nil
    }

    /// The private directory's `airplane/`, made 0700 when `create`; nil when it is missing or not private.
    public static let privateAirplaneRecords: @Sendable (Bool) -> String? = { create in
        let name = AndroidAirplaneRecord.directoryName
        return create ? try? OffsiderPrivateDirectory.ensureSubdirectory(name) : (try? OffsiderPrivateDirectory.existingSubdirectory(name)) ?? nil
    }

    /// The private directory's `screen-reader-android/`, made 0700 when `create`; nil when it is missing or not private.
    public static let privateScreenReaderRecords: @Sendable (Bool) -> String? = { create in
        let name = AndroidScreenReaderRecord.directoryName
        return create ? try? OffsiderPrivateDirectory.ensureSubdirectory(name) : (try? OffsiderPrivateDirectory.existingSubdirectory(name)) ?? nil
    }

    /// The private directory's `displays/`, made 0700 on first use; nil when `OFFSIDER_DISPLAY_CACHE=off` or it cannot be made private.
    public static func privateDisplayCache(environment: [String: String]) -> @Sendable () -> String? {
        guard AndroidDisplayCache.isEnabled(environment) else { return { nil } }
        return { try? OffsiderPrivateDirectory.ensureSubdirectory(AndroidDisplayCache.directoryName) }
    }

    /// The private directory's `reverses/`, made 0700 when `create`; nil when it is missing or not private.
    public static func privateMetroReverses() -> @Sendable (Bool) -> String? {
        { create in
            let name = MetroReverseRecord.directoryName
            return create ? try? OffsiderPrivateDirectory.ensureSubdirectory(name) : (try? OffsiderPrivateDirectory.existingSubdirectory(name)) ?? nil
        }
    }

    /// `EPERM` means the process exists but belongs to another user, so it counts as alive.
    static func processIsAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func executablePath(of pid: Int32) -> String? {
        ProcessPath.of(pid: pid)
    }

    /// A set, non-empty variable; an empty value counts as unset.
    func variable(_ name: String) -> String? {
        guard let value = environment[name], !value.isEmpty else { return nil }
        return value
    }
}
