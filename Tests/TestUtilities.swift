import Darwin
import Foundation
import OffsiderCore
import Testing

// MARK: - Command Execution

let defaultSimulatorUDID = ProcessInfo.processInfo.environment["SIMULATOR_UDID"]
let isE2EEnabled = {
    let raw = ProcessInfo.processInfo.environment["OFFSIDER_E2E"]?.lowercased() ?? ""
    return raw == "1" || raw == "true" || raw == "yes"
}()
let isLandscapeE2EEnabled = {
    let raw = ProcessInfo.processInfo.environment["OFFSIDER_LANDSCAPE_E2E"]?.lowercased() ?? ""
    return isE2EEnabled && (raw == "1" || raw == "true" || raw == "yes")
}()

struct CommandOutput {
    let output: String
    let exitCode: Int32
}

struct SeparatedCommandOutput {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

struct CommandRunner {
    static func run(
        _ command: String,
        environment: [String: String]? = nil,
        allowFailure: Bool = false,
        timeout: TimeInterval = 30
    ) async throws -> (output: String, exitCode: Int32) {
        let result = try await runSeparated(command, environment: environment, timeout: timeout)
        let combinedOutput = result.stdout + (result.stderr.isEmpty ? "" : "\n\(result.stderr)")

        if result.exitCode != 0, !allowFailure {
            throw NSError(
                domain: "CommandRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: combinedOutput]
            )
        }

        return (combinedOutput, result.exitCode)
    }

    static func runSeparated(
        _ command: String,
        environment: [String: String]? = nil,
        unsetting unsetVariables: [String] = [],
        timeout: TimeInterval = 30
    ) async throws -> SeparatedCommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]

        // A developer's OFFSIDER_DEVICE must never pick a test's device; a test that wants one passes it.
        var merged = TestHelpers.childEnvironment().merging(environment ?? [:]) { _, new in new }
        for name in unsetVariables {
            merged.removeValue(forKey: name)
        }
        process.environment = merged

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let stdoutReadTask = Task {
            try outputPipe.fileHandleForReading.readToEnd() ?? Data()
        }
        let stderrReadTask = Task {
            try errorPipe.fileHandleForReading.readToEnd() ?? Data()
        }

        try process.run()

        let deadline = Date().addingTimeInterval(timeout)
        var didTimeout = false
        while process.isRunning, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        if process.isRunning {
            didTimeout = true
            process.terminate()
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        let outputData = (try? await stdoutReadTask.value) ?? Data()
        let errorData = (try? await stderrReadTask.value) ?? Data()

        let stdoutText = String(data: outputData, encoding: .utf8) ?? ""
        let stderrText = String(data: errorData, encoding: .utf8) ?? ""

        let combinedOutput = stdoutText + (stderrText.isEmpty ? "" : "\n\(stderrText)")

        if didTimeout {
            throw NSError(
                domain: "CommandRunner",
                code: 124,
                userInfo: [
                    NSLocalizedDescriptionKey: "Command timed out after \(timeout)s: \(command)\n\(combinedOutput)"
                ]
            )
        }

        return SeparatedCommandOutput(stdout: stdoutText, stderr: stderrText, exitCode: process.terminationStatus)
    }
}

// MARK: - Test Helpers

struct TestHelpers {
    /// The test process's environment with `OFFSIDER_RUN=off`, so a developer's evidence run never collects test captures; a test that wants a run passes its own.
    static func childEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { $0.key != "OFFSIDER_DEVICE" }.merging(["OFFSIDER_RUN": "off"]) { _, new in new }
    }

    private static func resolveSwiftBinPath(sourceRoot: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "build", "--show-bin-path"]
        process.currentDirectoryURL = URL(fileURLWithPath: sourceRoot)

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errorOutput = String(data: errorData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus != 0 || output.isEmpty {
            throw TestError.commandError(
                "Unable to resolve Offsider binary path via `swift build --show-bin-path` from \(sourceRoot). \(errorOutput)"
            )
        }

        return output
    }

    static func requireE2EEnabled() throws {
        if !isE2EEnabled && !isFoldableE2EEnabled {
            throw TestError.commandError("E2E simulator tests are disabled. Run via ./test-runner.sh or set OFFSIDER_E2E=1.")
        }
    }

    static func requireSimulatorUDID() throws -> String {
        try requireE2EEnabled()
        guard let udid = defaultSimulatorUDID, !udid.isEmpty else {
            throw TestError.commandError("SIMULATOR_UDID is required for E2E simulator tests.")
        }
        return udid
    }

    /// Get the path to the offsider binary using #file to find source root
    static func listedSubcommands(in help: String) -> [String] {
        var names: [String] = []
        var inSection = false
        for line in help.components(separatedBy: .newlines) {
            if line.hasSuffix("SUBCOMMANDS:"), !line.hasPrefix(" ") {
                inSection = true
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                inSection = false
                continue
            }
            guard inSection, let match = line.range(of: #"^  [a-z][a-z0-9-]*"#, options: .regularExpression) else { continue }
            names.append(line[match].trimmingCharacters(in: .whitespaces))
        }
        return names
    }

    static func getOffsiderPath(testFile: String = #file) throws -> String {
        if let offsiderBinPath = ProcessInfo.processInfo.environment["OFFSIDER_BIN_PATH"], !offsiderBinPath.isEmpty {
            if FileManager.default.fileExists(atPath: offsiderBinPath) {
                return offsiderBinPath
            }

            throw TestError.unexpectedState("OFFSIDER_BIN_PATH points to a missing offsider binary at \(offsiderBinPath). Please run 'swift build'.")
        }

        // Under swift test the binary sits beside the test bundle, which avoids waiting on SwiftPM's build lock.
        if let besideBundle = binaryBesideTestBundle() {
            return besideBundle
        }

        let sourceRoot: String
        if let srcRoot = ProcessInfo.processInfo.environment["SRC_ROOT"] {
            sourceRoot = srcRoot
        } else {
        let testFileURL = URL(fileURLWithPath: testFile)
        let testsDirectory = testFileURL.deletingLastPathComponent()  // Gets Tests/
            sourceRoot = testsDirectory.deletingLastPathComponent().path
        }

        let offsiderPath = URL(fileURLWithPath: try resolveSwiftBinPath(sourceRoot: sourceRoot))
            .appendingPathComponent("offsider")
            .path
        if FileManager.default.fileExists(atPath: offsiderPath) {
            return offsiderPath
        }
        
        throw TestError.unexpectedState("offsider binary not found at \(offsiderPath). Please run 'swift build'.")
    }
    
    private static func binaryBesideTestBundle() -> String? {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let imagePath = info.dli_fname else {
            return nil
        }
        var directory = URL(fileURLWithPath: String(cString: imagePath)).deletingLastPathComponent()
        for _ in 0..<5 {
            let candidate = directory.appendingPathComponent("offsider").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    static func setSimulatorOrientationPortrait() async throws {
        try await setSimulatorOrientation("portrait")
    }

    static func setSimulatorOrientationLandscapeLeft() async throws {
        try await setSimulatorOrientation("landscape-left")
    }

    static func setSimulatorOrientationLandscapeRight() async throws {
        try await setSimulatorOrientation("landscape-right")
    }

    static func rotateSimulatorLeft() async throws {
        let udid = try requireSimulatorUDID()
        let current = try await runOffsiderCommand("orientation", simulatorUDID: udid).output
        let next = current.contains("landscape-left") ? "portrait-upside-down"
            : current.contains("portrait-upside-down") ? "landscape-right"
            : current.contains("landscape-right") ? "portrait"
            : "landscape-left"
        try await setSimulatorOrientation(next)
    }

    private static func setSimulatorOrientation(_ orientation: String) async throws {
        try await runOffsiderCommand("orientation \(orientation) --timeout 10", simulatorUDID: try requireSimulatorUDID())
    }

    static func getUIState(simulatorUDID: String? = nil) async throws -> UIElement {
        let udid: String
        if let simulatorUDID {
            udid = simulatorUDID
        } else {
            udid = try requireSimulatorUDID()
        }
        let result = try await runOffsiderCommand("describe-ui", simulatorUDID: udid)
        
        // Check if the command failed
        if result.exitCode != 0 {
            throw TestError.unexpectedState("offsider describe-ui command failed with exit code \(result.exitCode). Output: \(result.output)")
        }
                
        let roots = try UIStateParser.parseDescribeUIRoots(result.output)
        if let playgroundRoot = roots.first(where: { root in
            root.type == "Application" && root.label == "OffsiderPlayground"
        }) {
            return playgroundRoot
        }
        guard let firstRoot = roots.first else {
            throw TestError.invalidJSON("No UI elements found")
        }
        return firstRoot
    }

    static func waitForLandscapeCoordinateFixtureLayout(timeout: TimeInterval) async throws -> UIElement {
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            let uiState = try await getUIState()
            if UIStateParser.findElement(in: uiState, matching: { element in
                element.label == "Layout: landscape" && element.value == "landscape"
            }) != nil {
                return uiState
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        throw TestError.unexpectedState("Timed out waiting for landscape fixture layout")
    }

    static func resetLandscapeCoordinateFixtureToPortrait() async throws {
        try await setSimulatorOrientationPortrait()

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let uiState = try await getUIState()
            if UIStateParser.findElement(in: uiState, matching: { element in
                element.label == "Layout: portrait" && element.value == "portrait"
            }) != nil {
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        throw TestError.unexpectedState("Unable to reset simulator to portrait fixture layout")
    }

    static func waitForLabel(
        containing text: String,
        timeout: TimeInterval,
        simulatorUDID: String? = nil,
        satisfies predicate: (String) -> Bool
    ) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var lastValue: String?

        while Date() < deadline {
            let uiState = try await getUIState(simulatorUDID: simulatorUDID)
            if let element = UIStateParser.findElementContainingLabel(in: uiState, containing: text),
               let label = element.label {
                lastValue = label
                if predicate(label) {
                    return label
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        throw TestError.unexpectedState("Timed out waiting for label containing '\(text)'. Last value: \(lastValue ?? "none")")
    }
    
    @discardableResult
    static func runOffsiderCommand(
        _ command: String,
        simulatorUDID: String? = nil,
        environment: [String: String]? = nil
    ) async throws -> CommandOutput {
        var fullCommand = command
        if let udid = simulatorUDID {
            fullCommand.append(" --device \(udid)")
        }
        
        // Use the built executable directly for faster test execution
        let offsiderPath = try getOffsiderPath()
        let (output, exitCode) = try await CommandRunner.run(
            "\(offsiderPath) \(fullCommand)",
            environment: environment
        )
        
        // Check if the command failed
        if exitCode != 0 {
            throw TestError.unexpectedState("offsider command '\(fullCommand)' failed with exit code \(exitCode). Output: \(output)")
        }
        
        return CommandOutput(output: output, exitCode: exitCode)
    }

    static func runOffsiderCommandAllowFailure(
        _ command: String,
        simulatorUDID: String? = nil,
        environment: [String: String]? = nil
    ) async throws -> CommandOutput {
        var fullCommand = command
        if let udid = simulatorUDID {
            fullCommand.append(" --device \(udid)")
        }

        let offsiderPath = try getOffsiderPath()
        let (output, exitCode) = try await CommandRunner.run(
            "\(offsiderPath) \(fullCommand)",
            environment: environment,
            allowFailure: true
        )

        return CommandOutput(output: output, exitCode: exitCode)
    }

    static func runOffsiderCommandSeparated(
        _ command: String,
        simulatorUDID: String? = nil,
        environment: [String: String]? = nil,
        unsetting unsetVariables: [String] = [],
        timeout: TimeInterval = 60
    ) async throws -> SeparatedCommandOutput {
        var fullCommand = command
        if let udid = simulatorUDID {
            fullCommand.append(" --device \(udid)")
        }
        let offsiderPath = try getOffsiderPath()
        return try await CommandRunner.runSeparated(
            "\(offsiderPath) \(fullCommand)",
            environment: environment,
            unsetting: unsetVariables,
            timeout: timeout
        )
    }

    /// Runs the binary on a pseudo-terminal with no agent's marker, as a person's own terminal: the person gates open only there. Stderr comes mixed in, and terminal line endings are removed.
    static func runOffsiderAsPerson(_ command: String, timeout: TimeInterval = 120) async throws -> SeparatedCommandOutput {
        let result = try await CommandRunner.runSeparated(
            "/usr/bin/script -q /dev/null \(try getOffsiderPath()) \(command) < /dev/null",
            unsetting: AgentMarkers.variables + [OutputProfile.variable],
            timeout: timeout
        )
        return SeparatedCommandOutput(stdout: result.stdout.replacingOccurrences(of: "\r", with: ""), stderr: result.stderr, exitCode: result.exitCode)
    }

    /// The JSON object in a person's terminal output, without the lines around it.
    static func jsonObject(in output: String) throws -> Data {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            throw CocoaError(.coderReadCorrupt)
        }
        return Data(output[start...end].utf8)
    }

    /// Runs the binary where no Android SDK or adb server can be found: an empty HOME, no SDK variables, no adb on PATH.
    static func runOffsiderWithoutAndroid(_ command: String) async throws -> SeparatedCommandOutput {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-no-android-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        return try await runOffsiderCommandSeparated(
            command,
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
            unsetting: [
                "ANDROID_HOME", "ANDROID_SDK_ROOT", "ANDROID_AVD_HOME", "ANDROID_USER_HOME", "ANDROID_EMULATOR_HOME",
                "ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT",
            ]
        )
    }

    static func waitForProcessExit(
        _ process: Process,
        timeout: TimeInterval,
        description: String
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        if process.isRunning {
            process.terminate()
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        if process.isRunning {
            throw TestError.unexpectedState(description)
        }
    }
}

// MARK: - Errors

enum TestError: Error, CustomStringConvertible {
    case invalidJSON(String)
    case elementNotFound(String)
    case unexpectedState(String)
    case commandError(String)
    
    var description: String {
        switch self {
        case .invalidJSON(let message):
            return "Invalid JSON: \(message)"
        case .elementNotFound(let message):
            return "Element not found: \(message)"
        case .unexpectedState(let message):
            return "Unexpected state: \(message)"
        case .commandError(let message):
            return "Command error: \(message)"
        }
    }
}

// MARK: - Coordinate Parsing

struct CoordinateParser {
    static func parseCoordinates(from string: String) -> (x: Int, y: Int)? {
        // Pattern: "Tap Location: (150, 350)" or "(150, 350)"
        let pattern = #"\((\d+),\s*(\d+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) else {
            return nil
        }
        
        guard let xRange = Range(match.range(at: 1), in: string),
              let yRange = Range(match.range(at: 2), in: string),
              let x = Int(string[xRange]),
              let y = Int(string[yRange]) else {
            return nil
        }
        
        return (x, y)
    }

    static func parseNamedCoordinates(from string: String) -> (x: Int, y: Int)? {
        let pattern = #"x:(\d+),y:(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) else {
            return nil
        }

        guard let xRange = Range(match.range(at: 1), in: string),
              let yRange = Range(match.range(at: 2), in: string),
              let x = Int(string[xRange]),
              let y = Int(string[yRange]) else {
            return nil
        }

        return (x, y)
    }
}
