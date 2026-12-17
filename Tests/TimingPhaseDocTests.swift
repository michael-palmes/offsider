import Foundation
import Testing
@testable import OffsiderAndroid

/// Every phase `OFFSIDER_TIMINGS=1` can print is in the hand-kept list in `docs/building.md`.
@Suite("Timing phase docs")
struct TimingPhaseDocTests {
    /// Files that hand a caller's phase name on rather than choose one.
    static let plumbing: Set<String> = ["Offsider/Utilities/Timings.swift", "OffsiderIOSDevice/IOSDeviceTiming.swift"]

    static let androidPhases = Dictionary(uniqueKeysWithValues: AndroidPhase.allCases.map { (String(describing: $0), $0.rawValue) })

    /// The phases the timing calls in `lines` print, each with where it is first named, and the calls whose phase could not be read.
    static func phases(in lines: [SourceLines.Line]) -> (names: [String: String], unread: [String]) {
        let call = #/(?:^|[^A-Za-z0-9_])(?:Timings|timing|timings)\.(?:measure|record)\(([^,)]*)/#
        var names: [String: String] = [:]
        var unread: [String] = []
        for (file, fileLines) in Dictionary(grouping: lines.filter { !$0.isComment }, by: \.file) {
            let android = file.hasPrefix("OffsiderAndroid/")
            for line in fileLines {
                for match in String(line.text).matches(of: call) {
                    let argument = match.1.trimmingCharacters(in: .whitespaces)
                    let found: [String]
                    if argument.hasPrefix("\"") || argument.hasPrefix(".") {
                        found = named(in: argument, android: android)
                    } else if plumbing.contains(file) {
                        continue
                    } else {
                        found = assignment(of: argument, in: fileLines.filter { $0.number <= line.number }).map { named(in: $0, android: android) } ?? []
                    }
                    if found.isEmpty { unread.append(line.location) }
                    for name in found where names[name] == nil { names[name] = line.location }
                }
            }
        }
        return (names, unread.sorted())
    }

    /// The string literals in `text`, and in Android code the `AndroidPhase` cases it names.
    static func named(in text: String, android: Bool) -> [String] {
        let literals = text.matches(of: #/"([^"\\]+)"/#).map { String($0.1) }
        guard android else { return literals }
        return literals + text.matches(of: #/\.([a-z][A-Za-z0-9]*)/#).compactMap { androidPhases[String($0.1)] }
    }

    /// What follows `=` in the last `let` or `var` in `lines` that gives `name` its value.
    static func assignment(of name: String, in lines: [SourceLines.Line]) -> String? {
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        let pattern = try! Regex("(?:^|[^A-Za-z0-9_.])(?:let|var)\\s+\(name)\\s*(?::[^=]+)?=(.*)")
        return lines.sorted { $0.number < $1.number }.reversed().lazy.compactMap { String($0.text).firstMatch(of: pattern)?.output[1].substring }.first.map(String.init)
    }

    /// The bullets under the `OFFSIDER_TIMINGS=1` paragraph of `docs/building.md`.
    static func documented() throws -> String {
        let url = SourceLines.root.deletingLastPathComponent().appendingPathComponent("docs/building.md")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(where: { $0.contains("`OFFSIDER_TIMINGS=1` prints phase timings") }) else { return "" }
        return lines[(start + 1)...].drop { $0.isEmpty }.prefix { $0.hasPrefix("- ") }.joined(separator: "\n")
    }

    @Test("docs/building.md lists every phase OFFSIDER_TIMINGS=1 prints")
    func everyPhaseIsDocumented() throws {
        let lines = try #require(SourceLines.all)
        let (names, unread) = Self.phases(in: lines)
        #expect(unread.isEmpty, "Name these phases with a literal, an AndroidPhase case or a let in the same file: \(unread.joined(separator: ", "))")
        #expect(["total", "tree-cache", "foreground", "foreground-recheck", "settle", "runner"].allSatisfy { names[$0] != nil })
        let doc = try Self.documented()
        let missing = names.keys.filter { !doc.contains("`\($0)`") }.sorted()
        #expect(missing.isEmpty, "List these under OFFSIDER_TIMINGS=1 in docs/building.md: \(missing.map { "\($0) (\(names[$0] ?? ""))" }.joined(separator: ", "))")
    }

    @Test("the scan reads literals, Android phase cases and a phase a let chooses, and flags one it cannot read")
    func scanReadsEveryShape() {
        func lines(_ file: String, _ text: String) -> [SourceLines.Line] {
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { SourceLines.Line(file: file, number: $0.offset + 1, text: $0.element) }
        }
        let swift = lines("Offsider/Example.swift", """
            try await Timings.measure("lock") { }
            Timings.record("total", seconds: 1)
            let phase = held ? "appear-hold" : "settle"
            try await Timings.measure(phase) { }
            try await host.timing.measure(name) { }
            try await Timings.measure(
                "split"
            ) { }
            // Timings.measure("commented")
            let read = try await host.timing.measure("session") { }
            let phase = "later"
            """)
        let plumbing = lines("Offsider/Utilities/Timings.swift", "defer { emit(timings.record(phase, since: start)) }")
        let android = lines("OffsiderAndroid/Example.swift", """
            try await timing.measure(.foregroundRecheck) { }
            try await timing.measure(.unknownPhase) { }
            """)
        let (names, unread) = Self.phases(in: swift + plumbing + android)
        #expect(Set(names.keys) == ["lock", "total", "appear-hold", "settle", "session", "foreground-recheck"])
        #expect(unread == ["Offsider/Example.swift:5", "Offsider/Example.swift:6", "OffsiderAndroid/Example.swift:2"])
    }
}
