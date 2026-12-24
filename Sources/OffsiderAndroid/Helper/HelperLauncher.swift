import Foundation

/// Why the helper could not serve this command; a fallback to uiautomator follows unless the helper was forced.
enum HelperUnavailableReason: Equatable, Sendable, CustomStringConvertible {
    case notBundled(String)
    case damaged(String)
    case pushFailed(String)
    case hiddenAPI(String)
    case connectFailed(String)
    case crashed(status: Int32, detail: String)
    case noReady(seconds: Int)
    case handshake(String)
    /// `OFFSIDER_ANDROID_TREE=uiautomator`
    case forcedOff

    init(_ error: HelperDexError) {
        switch error {
        case .notBundled(let detail): self = .notBundled(detail)
        case .damaged(let detail): self = .damaged(detail)
        case .protocolMismatch: self = .damaged(error.description)
        }
    }

    var description: String {
        switch self {
        case .notBundled: return "Offsider's resource bundle has no helper; reinstall Offsider"
        case .damaged: return "the helper in Offsider's resource bundle does not match its manifest; reinstall Offsider"
        case .pushFailed(let message): return "pushing it to /data/local/tmp failed: \(message)"
        case .hiddenAPI(let message): return "this Android version does not offer the hidden UiAutomation API it uses: \(message)"
        case .connectFailed(let message): return "it could not connect to UiAutomation: \(message)"
        case .crashed(let status, let detail): return "it exited with status \(status) before it was ready: \(detail)"
        case .noReady(let seconds): return "it did not start within \(seconds) s"
        case .handshake(let detail): return "its socket did not answer: \(detail)"
        case .forcedOff: return "OFFSIDER_ANDROID_TREE is uiautomator"
        }
    }
}

enum HelperStartFailure: Error, Equatable, Sendable {
    /// Another UiAutomation client holds the slot (exit 4); never a reason to fall back.
    case busy(detail: String)
    case unavailable(HelperUnavailableReason)
}

/// Starts the helper over one open shell stream, pushing the dex first when the device lacks this exact copy.
@MainActor
struct HelperLauncher {
    nonisolated static let idleTimeoutMs = 10_000
    static let acceptTimeoutMs = 10_000
    /// Cold starts on a loaded host took up to 13 s, so the wait for the ready line is generous.
    static let readyTimeout: Duration = .seconds(30)
    static let pushTimeout: Duration = .seconds(10)
    static let missingStatus: Int32 = 90
    nonisolated static let processName = "offsider-helper"
    nonisolated static let mainClass = "com.mpalmes.offsider.helper.OffsiderHelper"
    static let startLabel = "offsider-helper serve"

    let client: AdbClient
    let serial: String
    let dex: HelperDex
    let log: AndroidLog
    var hostPid: Int32 = getpid()
    var timing: AndroidTiming = .disabled
    /// How long the helper waits for a request before it exits; the warm helper's broker raises it past its own idle timeout.
    var idleTimeoutMs = HelperLauncher.idleTimeoutMs
    /// The only packages whose toasts the helper holds at all, as on a phone held to its apps; nil holds every package's.
    var toastPackages: [String]?

    /// Exits 90 unless the dex matches the manifest's SHA-256 (its size where the device has no `sha256sum`); `exec` lets adbd's hang-up
    /// reach the helper. After a push it moves the copy out of the private push folder, makes it 644 and prunes older copies first.
    static func startScript(_ dex: HelperDex, pushedFrom pushDirectory: String?, idleTimeoutMs: Int = idleTimeoutMs, toastPackages: [String]? = nil) -> String {
        var script = "f=\(AdbShellQuoting.quote(dex.devicePath)); "
        if let pushDirectory {
            let directory = AdbShellQuoting.quote(pushDirectory)
            script += "mv -f \(directory)/\(pushedName) \"$f\" && chmod 644 \"$f\"; rm -rf \(directory); "
                + "for o in /data/local/tmp/offsider-helper-*.dex; do [ \"$o\" = \"$f\" ] || rm -f \"$o\"; done; "
        }
        return script
            + "[ -f \"$f\" ] && [ ! -L \"$f\" ] && [ -r \"$f\" ] && exec 3<\"$f\" || exit \(missingStatus); d=/proc/$$/fd/3; "
            + "if command -v sha256sum >/dev/null 2>&1; then case \"$(sha256sum \"$d\" 2>/dev/null)\" in \(dex.sha256)\\ *) ;; *) exit \(missingStatus);; esac; "
            + "else [ \"$(stat -L -c %s \"$d\" 2>/dev/null)\" = \(dex.bytes.count) ] || exit \(missingStatus); fi; "
            + "CLASSPATH=/proc/self/fd/3 exec app_process /data/local/tmp --nice-name=\(processName) \(mainClass) serve "
            + "--idle-timeout-ms \(idleTimeoutMs) --accept-timeout-ms \(acceptTimeoutMs)"
            + (toastPackages.map { " --toast-packages " + AdbShellQuoting.quote($0.sorted().joined(separator: ",")) } ?? "")
            + " 3<&3"
    }

    /// The dex's name inside the push folder.
    static let pushedName = "helper.dex"

    /// A folder only the shell user can enter, so the pushed copy is never readable or replaceable before it moves into place.
    var pushDirectory: String {
        "/data/local/tmp/offsider-push-\(hostPid)"
    }

    static func makePushDirectoryScript(_ directory: String) -> String {
        let quoted = AdbShellQuoting.quote(directory)
        return "rm -rf \(quoted) && mkdir -m 700 \(quoted)"
    }

    /// Starts the helper, pushing once on exit 90; throws `HelperStartFailure` or a device `AndroidError`.
    /// `milliseconds` runs from the first start script to the ready line, including any push.
    func launch() async throws -> (shell: ShellStream, ready: HelperReady, pushed: Bool, milliseconds: Int) {
        let started = ContinuousClock.now
        if case .started(let shell, let ready) = try await attempt(Self.startScript(dex, pushedFrom: nil, idleTimeoutMs: idleTimeoutMs, toastPackages: toastPackages)) {
            let elapsed = Self.milliseconds(since: started)
            log(.debug, "The UiAutomation helper on \(serial) was ready in \(elapsed) ms (pid \(ready.pid))")
            return (shell, ready, false, elapsed)
        }
        log(.debug, "\(dex.devicePath) is missing or does not match on \(serial); pushing it")
        do {
            try await timing.measure(.dexPush) {
                let made = try await client.shell(Self.makePushDirectoryScript(pushDirectory), on: serial, timeout: Self.pushTimeout)
                guard made.status == 0 else {
                    let detail = Self.firstLine(made.stderrText) ?? "exit status \(made.status)"
                    throw HelperStartFailure.unavailable(.pushFailed("could not make \(pushDirectory): \(detail)"))
                }
                try await client.push(
                    dex.bytes, to: "\(pushDirectory)/\(Self.pushedName)", mode: 0o100600,
                    mtime: UInt32(Date().timeIntervalSince1970), on: serial, timeout: Self.pushTimeout
                )
            }
        } catch let error as AndroidError where error.kind == .adbCommandFailed {
            throw HelperStartFailure.unavailable(.pushFailed(Self.pushDetail(error)))
        }
        switch try await attempt(Self.startScript(dex, pushedFrom: pushDirectory, idleTimeoutMs: idleTimeoutMs, toastPackages: toastPackages)) {
        case .started(let shell, let ready):
            let elapsed = Self.milliseconds(since: started)
            log(.debug, "The UiAutomation helper on \(serial) was pushed and ready in \(elapsed) ms (pid \(ready.pid))")
            return (shell, ready, true, elapsed)
        case .missing(let stderr):
            let line = Self.firstLine(stderr).map { ": \($0)" } ?? ""
            throw HelperStartFailure.unavailable(.pushFailed("the helper was still missing after the push\(line)"))
        }
    }

    private enum Attempt {
        case started(ShellStream, HelperReady)
        case missing(stderr: String)
    }

    private func attempt(_ script: String) async throws -> Attempt {
        try await timing.measure(.helperLaunch) {
            try await startAttempt(script)
        }
    }

    private func startAttempt(_ script: String) async throws -> Attempt {
        let opened = try await client.openService("shell,v2,raw:" + script, on: serial, timeout: Self.readyTimeout, label: Self.startLabel)
        let shell = ShellStream(opened, serial: serial, label: Self.startLabel)
        let deadline = ContinuousClock.now + Self.readyTimeout
        var lines: [String] = []
        do {
            while true {
                switch try await shell.next(deadline: deadline) {
                case .line(let line):
                    guard line.hasPrefix("{"), let ready = try? HelperWire.ready(fromLine: line) else {
                        lines.append(line)
                        continue
                    }
                    guard ready.protocol == HelperDex.protocolVersion else {
                        throw HelperStartFailure.unavailable(.handshake(
                            "the helper on the device speaks protocol \(ready.protocol), Offsider speaks \(HelperDex.protocolVersion)"
                        ))
                    }
                    return .started(shell, ready)
                case .exited(let status, let stdout, let stderr):
                    await shell.close()
                    if status == Self.missingStatus {
                        return .missing(stderr: stderr)
                    }
                    throw Self.classify(status: status, stdout: (lines + [stdout]).joined(separator: "\n"), stderr: stderr)
                }
            }
        } catch let error as AdbConnectError {
            await shell.close()
            guard error == .timedOut else {
                throw await client.deviceError(error, serial: serial, command: Self.startLabel, timeout: Self.readyTimeout)
            }
            throw HelperStartFailure.unavailable(.noReady(seconds: Int(Self.readyTimeout.components.seconds)))
        } catch {
            await shell.close()
            throw error
        }
    }

    /// Exit statuses from the helper before its ready line; 90 is the start script's own.
    static func classify(status: Int32, stdout: String, stderr: String) -> HelperStartFailure {
        let reported = errorJSON(in: stdout)
        let message = reported.map { body in body.detail.map { "\(body.message) (\(Self.clipped($0)))" } ?? body.message }
            ?? firstLine(stderr) ?? firstLine(stdout) ?? "no output"
        switch status {
        case 2: return .unavailable(.handshake(message))
        case 3: return .unavailable(.hiddenAPI(message))
        case 4: return .busy(detail: reported?.detail ?? message)
        case 5: return .unavailable(.connectFailed(message))
        case missingStatus: return .unavailable(.pushFailed("the helper was still missing after the push"))
        default: return .unavailable(.crashed(status: status, detail: reported?.message ?? firstLine(stderr) ?? firstLine(stdout) ?? "no output"))
        }
    }

    private struct ErrorLine: Decodable {
        let error: HelperErrorBody
    }

    private static func errorJSON(in stdout: String) -> HelperErrorBody? {
        stdout.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("{") }
            .lazy
            .compactMap { try? JSONDecoder().decode(ErrorLine.self, from: Data($0.utf8)).error }
            .first
    }

    static func firstLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    private static func clipped(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "..." : text
    }

    private static func pushDetail(_ error: AndroidError) -> String {
        guard let range = error.message.range(of: ": ") else { return error.message }
        let detail = error.message[range.upperBound...]
        return String(detail.hasSuffix(".") ? detail.dropLast() : detail)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
