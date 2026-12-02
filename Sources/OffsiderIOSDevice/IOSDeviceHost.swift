import Foundation
import OffsiderCore

/// The selected Xcode, from `DEVELOPER_DIR` or `xcode-select -p`.
public struct XcodeLocation: Equatable, Sendable {
    public let developerDirectory: String
    public let source: String
    public let version: String?
    public let build: String?

    public init(developerDirectory: String, source: String, version: String?, build: String?) {
        self.developerDirectory = developerDirectory
        self.source = source
        self.version = version
        self.build = build
    }

    public var major: Int? {
        version.flatMap { $0.split(separator: ".").first.flatMap { Int($0) } }
    }
}

/// Runs `xcrun devicectl`; a protocol so tests never reach a device.
public protocol DevicectlRunning: Sendable {
    func locateXcode() async throws -> XcodeLocation
    func run(_ arguments: [String], timeout: TimeInterval) async throws -> ProcessCaptureResult
}

/// `xcrun devicectl` with the resolved Xcode pinned through `DEVELOPER_DIR`.
public struct XcrunDevicectl: DevicectlRunning {
    let environment: [String: String]
    let trust: DeveloperDirectoryTrust

    public init(environment: [String: String], trust: DeveloperDirectoryTrust = .shared) {
        self.environment = environment
        self.trust = trust
    }

    public func locateXcode() async throws -> XcodeLocation {
        let path: String
        let source: String
        if let variable = environment["DEVELOPER_DIR"], !variable.isEmpty {
            path = variable
            source = DeveloperDirectorySource.of(environment: environment).rawValue
        } else {
            let result = try await ProcessCapture.run(
                executable: "/usr/bin/xcode-select", arguments: ["-p"], environment: ChildEnvironment.make(.appleTool, from: environment), timeout: 5
            )
            path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            source = "xcode-select"
            guard result.status == 0, !path.isEmpty else {
                throw IOSDeviceError.xcodeMissing("xcode-select -p found no developer directory")
            }
        }
        var isDirectory: ObjCBool = false
        guard unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw IOSDeviceError.xcodeMissing("\(path) (from \(source)) does not exist")
        }
        // devicectl and xcodebuild run only from the resolved directory of an Apple-signed Xcode.
        let trusted: TrustedDeveloperDirectory
        do {
            trusted = try trust.require(path, source: DeveloperDirectorySource(rawValue: source) ?? .xcodeSelect)
        } catch let error as UntrustedDeveloperDirectory {
            throw IOSDeviceError(.xcodeUntrusted, error.failureMessage, hint: error.hint)
        }
        let plist = UntrustedRead.propertyList(atPath: URL(fileURLWithPath: trusted.resolved).deletingLastPathComponent().appendingPathComponent("version.plist").path)
        return XcodeLocation(
            developerDirectory: trusted.resolved,
            source: source,
            version: plist?["CFBundleShortVersionString"] as? String,
            build: plist?["ProductBuildVersion"] as? String
        )
    }

    public func run(_ arguments: [String], timeout: TimeInterval) async throws -> ProcessCaptureResult {
        let xcode = try await locateXcode()
        var environment = ChildEnvironment.make(.base, from: environment)
        environment["DEVELOPER_DIR"] = xcode.developerDirectory
        return try await ProcessCapture.run(executable: "/usr/bin/xcrun", arguments: ["devicectl"] + arguments, environment: environment, timeout: timeout)
    }
}

/// Everything the iOS device backend reaches outside the process; tests replace each part.
public struct IOSDeviceHost: Sendable {
    public var environment: [String: String]
    public var homeDirectory: URL
    public var devicectl: any DevicectlRunning
    public var fileExists: @Sendable (String) -> Bool
    /// usbmuxd's device list, which doctor and the runner start read.
    public var usbmux: any UsbmuxListing
    /// Offsider's private directory; `ios-devices/<udid>/` under it holds captures, geometry and the runner session.
    public var privateRoot: String
    public var timing: IOSDeviceTiming
    /// The bundled runner project; nil leaves tree reads and runner input unavailable.
    public var runnerSource: URL?
    /// The runner source's digests compiled into this binary, keyed by path below `runner/`; a copy that differs is never built.
    public var runnerSourceDigests: [String: String]?
    /// Replaces the session manager, so tests never build or start a runner.
    public var runnerConnector: (any RunnerConnecting)?
    /// The `offsider` executable that serves device sessions; nil leaves screenshots on devicectl and buttons on the runner.
    public var sessionExecutable: URL?
    /// Replaces the session manager, so tests never spawn a broker.
    public var sessionConnector: (any DeviceSessionConnecting)?

    public init(
        environment: [String: String],
        homeDirectory: URL,
        devicectl: any DevicectlRunning,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        usbmux: any UsbmuxListing = UsbmuxClient(),
        privateRoot: String = OffsiderPrivateDirectory.root,
        timing: IOSDeviceTiming = .disabled
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.devicectl = devicectl
        self.fileExists = fileExists
        self.usbmux = usbmux
        self.privateRoot = privateRoot
        self.timing = timing
    }

    public static func live() -> IOSDeviceHost {
        let environment = ProcessInfo.processInfo.environment
        return IOSDeviceHost(
            environment: environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
            devicectl: XcrunDevicectl(environment: environment)
        )
    }
}
