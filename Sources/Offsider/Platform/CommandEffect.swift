import ArgumentParser
import Foundation

/// A command whose effect depends on its arguments, as `biometric status` reads where `biometric match` sends input.
protocol DeclaresEffect {
    var effect: CommandEffect { get }
}

/// What a command may do to a device, which decides how it updates the tree cache.
enum CommandEffect: String, Sendable {
    /// Sends input or changes device state; a claimed device with no recorded input counts as input at the end.
    case input
    /// Reads the accessibility tree without input.
    case read
    /// Neither; the cache is left alone.
    case none

    /// Keyed by command path (`rn prepare` for a nested one); a test fails when a command is missing.
    static let table: [String: CommandEffect] = [
        "describe-ui": .read,
        "devices": .none,
        "list-devices": .none,
        "boot": .input,
        "shutdown": .input,
        "doctor": .none,
        "init": .none,
        "guide": .none,
        "tap": .input,
        "turnstile": .read,
        "login": .input,
        "credential": .read,
        "guard": .read,
        "slider": .input,
        "type": .input,
        "swipe": .input,
        "drag": .input,
        "button": .input,
        "shake": .input,
        "keyboard": .input,
        "orientation": .input,
        "displays": .none,
        "posture": .input,
        "appearance": .input,
        "content-size": .input,
        "permission": .input,
        "alert": .input,
        "app info": .none,
        "app launch": .input,
        "app stop": .input,
        "app open": .input,
        "app install": .input,
        "app uninstall": .input,
        "app clear": .input,
        "app prefs": .none,
        "device-settings": .none,
        "app broadcast": .input,
        "airplane": .input,
        "screen-reader": .input,
        "status-bar": .input,
        "biometric": .input,
        "unlock-code": .none,
        "lease": .none,
        "devices add": .none,
        "devices status": .none,
        "devices remove": .none,
        "stay-awake": .input,
        "wake": .input,
        "sleep": .input,
        "key": .input,
        "key-sequence": .input,
        "key-combo": .input,
        "touch": .input,
        "gesture": .input,
        "stream-video": .none,
        "record-video": .none,
        "screenshot": .read,
        "logs": .none,
        "notifications": .none,
        "wait": .read,
        "assert": .read,
        "batch": .input,
        "rn prepare": .input,
        "run start": .none,
        "run stop": .none,
        "run status": .none,
        "xcode show": .none,
        "xcode use": .none,
        "xcode reset": .none,
        "rn open": .input,
        "rn devmenu": .input,
        "rn tools off": .input,
        "rn logbox status": .read,
        "rn logbox dismiss": .input,
        "rn logbox open": .input,
        "hid-broker": .none,
        "runner build": .none,
        "runner status": .none,
        "runner stop": .none,
        "session status": .none,
        "session stop": .none,
        "device-session serve": .none,
        "android-session serve": .none,
        "agent-hook claude": .none,
    ]

    /// Batch step kinds, so a new step cannot skip the cache rules.
    static let batchSteps: [String: CommandEffect] = [
        "tap": .input, "swipe": .input, "drag": .input, "gesture": .input, "touch": .input, "type": .input, "button": .input,
        "key": .input, "key-sequence": .input, "key-combo": .input, "sleep": .none,
        "wait": .read, "assert": .read, "screenshot": .read, "describe-ui": .read,
    ]

    /// Unknown commands count as input, the cautious choice.
    static func of(_ command: String) -> CommandEffect {
        table[command] ?? .input
    }

    /// The parsed command's own effect when it declares one, else its path's.
    static func of(_ command: any ParsableCommand, path: String) -> CommandEffect {
        (command as? any DeclaresEffect)?.effect ?? of(path)
    }
}
