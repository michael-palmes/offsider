import Foundation

/// Ends a helper Offsider started, by the pid its own ready line gave, and only while that pid still runs Offsider's helper as the shell user.
enum HelperProcess {
    /// What the device said of the pid.
    enum End: String, Equatable, Sendable {
        /// It ran Offsider's helper, and no longer does.
        case ended
        /// Nothing the shell user can see runs under it.
        case gone
        /// It runs something else, or another user's process, so nothing was sent to it.
        case foreign
        /// It still runs the helper a second after the kill.
        case alive
        /// The device did not answer.
        case unknown
    }

    static let marker = "offsider-helper-end="
    static let timeout: Duration = .seconds(4)

    /// One shell: the real uid (from `status`, as a `/proc` entry's owner can read root) and command line are checked, then SIGKILL (SIGTERM waits on a stopped process), then up to a second for it to go.
    static func endScript(pid: Int32, proc: String = "/proc") -> String {
        "p=\(pid); d=\(AdbShellQuoting.quote(proc))/$p; u() { while read -r k v r; do [ \"$k\" = Uid: ] && echo \"$v\" && return; done <\"$d/status\"; }; "
            + "h() { [ -d \"$d\" ] || return 2; [ \"$(u 2>/dev/null)\" = \"$(id -u)\" ] || return 1; "
            + "case \"$(tr '\\0' ' ' <\"$d/cmdline\" 2>/dev/null)\" in "
            + "'\(HelperLauncher.processName)'|'\(HelperLauncher.processName) '*|'app_process '*' \(HelperLauncher.mainClass) serve '*) return 0;; esac; return 1; }; "
            + "h; case $? in 2) echo \(marker)gone; exit 0;; 1) echo \(marker)foreign; exit 0;; esac; "
            + "kill -9 $p 2>/dev/null; i=0; while [ $i -lt 10 ]; do h || { echo \(marker)ended; exit 0; }; sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done; "
            + "echo \(marker)alive"
    }

    static func parse(_ output: String) -> End {
        output.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(marker) }
            .flatMap { End(rawValue: String($0.dropFirst(marker.count))) } ?? .unknown
    }

    @MainActor
    static func end(pid: Int32, on serial: String, client: AdbClient) async -> End {
        guard pid > 1, let result = try? await client.shell(endScript(pid: pid), on: serial, timeout: timeout) else { return .unknown }
        return parse(result.stdoutText)
    }
}
