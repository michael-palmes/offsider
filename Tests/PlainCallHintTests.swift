import Foundation
import Testing

/// Under Claude Code's Auto mode a plain `offsider` call runs, while an export, a variable prefix, a chained command or a pipe can be blocked; so no hint Offsider prints, and no example its skill gives, may ask for one.
@Suite("Plain call hints")
struct PlainCallHintTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static let shapes: [(name: String, pattern: String)] = [
        ("an export", #"\bexport [A-Z_][A-Z0-9_]*="#),
        ("a variable prefix", #"(^|[\s`(])[A-Z][A-Z0-9_]{2,}=\S*\s+(offsider|sudo|xcrun|\./|make|swift|scripts/|\$0)\b"#),
        ("a chained command", #"&&\s*(offsider|sudo|xcrun|xcode-select|xcodebuild|adb|cd|mv|make|swift|scripts/|\./|\$0|\\\()"#),
        ("a command substitution", #"\$\(offsider[\s)]"#),
        ("a pipe", #"offsider [^"|]*\|\s*(jq|head|tail|grep|python3?)\b"#),
        ("a wrapper", #"\b(timeout [0-9]+ offsider|perl -e)"#),
    ]

    static func violations(in text: String) -> [String] {
        shapes.compactMap { shape in text.range(of: shape.pattern, options: .regularExpression) == nil ? nil : shape.name }
    }

    /// The text of each string literal in Swift source, one-line and multi-line, outside comments.
    static func stringLiterals(_ source: String) -> [(line: Int, text: String)] {
        var found: [(Int, String)] = []
        var inBlock = false
        for (index, raw) in source.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") { continue }
            let fences = line.components(separatedBy: "\"\"\"").count - 1
            if inBlock || fences > 0 {
                found.append((index + 1, line))
                if fences % 2 == 1 { inBlock.toggle() }
                continue
            }
            var rest = Substring(line)
            while let range = rest.range(of: #""(?:[^"\\]|\\.)*""#, options: .regularExpression) {
                found.append((index + 1, String(rest[range])))
                rest = rest[range.upperBound...]
            }
        }
        return found
    }

    static func files(under folder: String, suffix: String) -> [URL] {
        let base = root.appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.path.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    }

    @Test("the shapes catch what Auto mode blocks and pass plain calls")
    func shapesMatchTheirExamples() {
        #expect(Self.violations(in: "export OFFSIDER_DEVICE=emulator-5554") == ["an export"])
        #expect(Self.violations(in: "Run each command as `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer offsider …`") == ["a variable prefix"])
        #expect(Self.violations(in: "sudo xcode-select -s /Applications/Xcode.app && sudo xcodebuild -runFirstLaunch") == ["a chained command"])
        #expect(Self.violations(in: "DEVICE=$(offsider boot Pixel)") == ["a command substitution"])
        #expect(Self.violations(in: "offsider devices --json | jq .devices") == ["a pipe"])
        #expect(Self.violations(in: "timeout 75 offsider tap --id go") == ["a wrapper"])
        #expect(Self.violations(in: "offsider tap --id go --deadline 75 --lease 'PR 1'").isEmpty)
        #expect(Self.violations(in: "pm revoke com.example.app CAMERA && pm clear-permission-flags com.example.app CAMERA user-set").isEmpty)
        #expect(Self.violations(in: "Android commands start one with ADB_MDNS=0").isEmpty)
        #expect(Self.violations(in: #"warn "Could not shut it down." "$(offsider_command) shutdown $id""#).isEmpty)
    }

    @Test("no hint or message in the source asks for an export, a variable prefix, a chained command or a pipe")
    func sourceHintsArePlainCalls() throws {
        var found: [String] = []
        for folder in ["Sources/Offsider", "Sources/OffsiderCore", "Sources/OffsiderAndroid", "Sources/OffsiderIOSDevice"] {
            for file in Self.files(under: folder, suffix: ".swift") where !file.path.contains("/Resources/") {
                let source = try String(contentsOf: file, encoding: .utf8)
                for literal in Self.stringLiterals(source) {
                    for shape in Self.violations(in: literal.text) {
                        found.append("\(file.path.replacingOccurrences(of: Self.root.path + "/", with: "")):\(literal.line) \(shape)")
                    }
                }
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }

    /// A runnable raw tool call: `adb` (or an interpolated SDK path to it) with a subcommand, or `xcrun simctl` or `xcrun devicectl` with one; `reverse`, `forward` and `emu` also name features, so they count only after `-s <serial>`.
    static let rawTool = #"((\badb|\\\(adb[^)]*\))( -s \S+)? (shell|install|uninstall|devices|kill-server|start-server|reconnect|connect|disconnect|tcpip|root|push|pull|logcat)\b|(\badb|\\\(adb[^)]*\)) -s \S+ (reverse|forward|emu)\b|\bxcrun (simctl|devicectl) [a-z])"#

    /// The few raw calls a message may name, each with why: a person-only step with no Offsider command, or text that is not a hint.
    static let rawToolAllowed: [(file: String, fragment: String, why: String)] = [
        ("OffsiderCore/Doctor/AndroidDoctorRules.swift", "kill-server", "stopping another tool's adb server is the person's call; Offsider never stops one"),
        ("OffsiderAndroid/AndroidError.swift", "start-server exited", "says what failed, not what to run"),
        ("OffsiderCore/Doctor/SimulatorCrashReports.swift", "simctl erase", "only a person erases a simulator, and Offsider has no erase"),
        ("OffsiderAndroid/AndroidBackend+ExpoDevClient.swift", "reverse --remove", "Offsider removes only a reverse it set; another is the person's to remove"),
        ("Offsider/Platform/IOS/SimulatorBooter.swift", "simctl shutdown", "the other way to stop a simulator once Offsider's own stop failed"),
        ("OffsiderCore/Doctor/UnattendedRules.swift", "adb devices", "the raw calls the ask rules are matched against, never printed"),
        ("OffsiderCore/Doctor/UnattendedRules.swift", "adb shell dumpsys battery", "the raw calls the ask rules are matched against, never printed"),
        ("OffsiderCore/Doctor/UnattendedRules.swift", "xcrun devicectl list devices", "the raw calls the ask rules are matched against, never printed"),
        ("OffsiderCore/Doctor/UnattendedRules.swift", "xcrun simctl list devices", "the raw calls the ask rules are matched against, never printed"),
    ]

    @Test("the raw tool shape catches runnable raw calls and passes Offsider's own and the names of things")
    func rawToolShape() {
        for raw in ["adb -s emulator-5554 install <path-to-apk>", "check with \\(adb) -s \\(serial) shell pm list packages", "xcrun simctl boot <UDID>", "xcrun devicectl list devices", "ADB_MDNS=0 adb start-server", "adb -s <serial> reverse --remove tcp:8081"] {
            #expect(raw.range(of: Self.rawTool, options: .regularExpression) != nil, "\(raw)")
        }
        for plain in ["offsider app install app.apk --device emulator-5554", "no adb reverse", "set adb reverse tcp:8081", "the adb server on 127.0.0.1:5037", "simctl took over", "adb emu kill failed"] {
            #expect(plain.range(of: Self.rawTool, options: .regularExpression) == nil, "\(plain)")
        }
    }

    @Test("no hint or message in the source names raw adb, xcrun simctl or xcrun devicectl, outside the listed person-only steps")
    func sourceHintsNameOffsider() throws {
        var found: [String] = []
        var used = Set<Int>()
        for folder in ["Sources/Offsider", "Sources/OffsiderCore", "Sources/OffsiderAndroid", "Sources/OffsiderIOSDevice"] {
            for file in Self.files(under: folder, suffix: ".swift") where !file.path.contains("/Resources/") && !file.path.contains("/Generated/") {
                let source = try String(contentsOf: file, encoding: .utf8)
                for literal in Self.stringLiterals(source) where literal.text.range(of: Self.rawTool, options: .regularExpression) != nil {
                    if let index = Self.rawToolAllowed.firstIndex(where: { file.path.hasSuffix($0.file) && literal.text.contains($0.fragment) }) {
                        used.insert(index)
                        continue
                    }
                    found.append("\(file.path.replacingOccurrences(of: Self.root.path + "/", with: "")):\(literal.line)")
                }
            }
        }
        #expect(found.isEmpty, "Name the Offsider command instead, or list a person-only step in rawToolAllowed:\n\(found.joined(separator: "\n"))")
        let stale = Self.rawToolAllowed.indices.filter { !used.contains($0) }.map { "\(Self.rawToolAllowed[$0].file) \(Self.rawToolAllowed[$0].fragment)" }
        #expect(stale.isEmpty, "allowed but no longer found: \(stale)")
    }

    @Test("no hint a script prints asks for an export, a variable prefix or a chained command")
    func scriptHintsArePlainCalls() throws {
        let scripts = [Self.root.appendingPathComponent("test-runner.sh")]
            + Self.files(under: "scripts", suffix: ".sh").filter { !$0.lastPathComponent.hasSuffix(".test.sh") }
        var found: [String] = []
        for script in scripts {
            let lines = try String(contentsOf: script, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.range(of: #"\b(die|ui_try|print_error|print_warning|print_info|warn)\b"#, options: .regularExpression) != nil {
                var rest = Substring(line)
                while let range = rest.range(of: #""(?:[^"\\]|\\.)*""#, options: .regularExpression) {
                    for shape in Self.violations(in: String(rest[range])) {
                        found.append("\(script.lastPathComponent):\(index + 1) \(shape)")
                    }
                    rest = rest[range.upperBound...]
                }
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }

    @Test("the bundled skill and its guide topics show only plain offsider calls")
    func skillShowsPlainCalls() throws {
        let skill = Self.root.appendingPathComponent("Sources/Offsider/Resources/skills/offsider")
        let pages = [skill.appendingPathComponent("SKILL.md")] + Self.files(under: "Sources/Offsider/Resources/skills/offsider/references", suffix: ".md")
        var found: [String] = []
        for page in pages {
            let lines = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                var rest = Substring(line)
                while let range = rest.range(of: #"`[^`]+`"#, options: .regularExpression) {
                    for shape in Self.violations(in: String(rest[range])) {
                        found.append("\(page.lastPathComponent):\(index + 1) \(shape)")
                    }
                    rest = rest[range.upperBound...]
                }
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }
}
