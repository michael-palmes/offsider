import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("device-settings")
@MainActor
struct DeviceSettingsCommandTests {
    static let simulator = DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)
    static let emulator = DeviceID(rawValue: "emulator-5554", platform: .android)

    static var simulatorSnapshot: DeviceSettingsSnapshot {
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.appearance, .text("dark"))
        snapshot.set(.contentSize, .text("large"))
        SimulatorAccessibilitySettings.apply(plist(["ReduceMotionEnabled": true]), to: &snapshot)
        return snapshot
    }

    static func plist(_ object: [String: Any]) -> String {
        String(decoding: try! PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0), as: UTF8.self)
    }

    @Test("--json prints every key of the fixed list in order, null for what the platform does not report")
    func jsonShape() {
        #expect(DeviceSettingsReport.snapshot(Self.simulatorSnapshot, on: Self.simulator) == """
        {"version":1,"device":"00000000-0000-0000-0000-000000000001","platform":"ios","settings":{"appearance":"dark","contentSize":"large",\
        "fontScale":null,"windowAnimationScale":null,"transitionAnimationScale":null,"animatorDurationScale":null,"reduceMotion":true,\
        "increaseContrast":false,"highTextContrast":null,"colourInversion":false,"colourCorrection":null,"colourCorrectionMode":null,\
        "stayAwake":null,"screen":null,"autoRotate":null,"userRotation":null},"unreadable":[]}
        """)
    }

    @Test("the plain view lists only what the device reported")
    func plainLines() {
        #expect(DeviceSettingsReport.snapshotLines(Self.simulatorSnapshot) == """
        appearance: dark
        contentSize: large
        reduceMotion: on
        increaseContrast: off
        colourInversion: off
        """)
        #expect(DeviceSettingsReport.snapshotLines(DeviceSettingsSnapshot()) == "No device settings reported.")
    }

    @Test("a value of the wrong kind never reaches the JSON: the key reads null and is named unreadable")
    func wrongKind() {
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.fontScale, .text("big"))
        snapshot.set(.stayAwake, .number(1))
        #expect(snapshot[.fontScale] == nil)
        #expect(snapshot.unreadableInOrder == [.fontScale, .stayAwake])
        snapshot.set(.fontScale, .number(1.15))
        #expect(snapshot.unreadableInOrder == [.stayAwake])
        snapshot.set(.fontScale, .bool(true))
        #expect(snapshot[.fontScale] == nil)
        snapshot.set(.fontScale, .number(1.15))
        #expect(DeviceSettingsReport.snapshot(snapshot, on: Self.emulator).hasSuffix(#""screen":null,"autoRotate":null,"userRotation":null},"unreadable":["stayAwake"]}"#))
    }

    @Test("a simulator's switches read off when never written, on when set, and unreadable when odd")
    func simulatorAccessibility() {
        var fresh = DeviceSettingsSnapshot()
        SimulatorAccessibilitySettings.apply(Self.plist(["VoiceOverTouchEnabled": false]), to: &fresh)
        #expect(fresh[.reduceMotion] == .bool(false))
        #expect(fresh[.increaseContrast] == .bool(false))
        #expect(fresh[.colourInversion] == .bool(false))

        var set = DeviceSettingsSnapshot()
        SimulatorAccessibilitySettings.apply(Self.plist(["ReduceMotionEnabled": 1, "DarkenSystemColors": true, "InvertColorsEnabled": 0]), to: &set)
        #expect(set[.reduceMotion] == .bool(true))
        #expect(set[.increaseContrast] == .bool(true))
        #expect(set[.colourInversion] == .bool(false))

        var odd = DeviceSettingsSnapshot()
        SimulatorAccessibilitySettings.apply(Self.plist(["ReduceMotionEnabled": "yes"]), to: &odd)
        #expect(odd.unreadableInOrder == [.reduceMotion])

        var none = DeviceSettingsSnapshot()
        SimulatorAccessibilitySettings.apply("not a property list", to: &none)
        SimulatorAccessibilitySettings.apply(nil, to: &none)
        #expect(none.unreadableInOrder == [.reduceMotion, .increaseContrast, .colourInversion])
    }

    @Test("the command reads through the backend once, takes no setting name and sends nothing else")
    func readsOnce() async throws {
        let backend = FakeDeviceBackend(platform: .android, trees: [])
        backend.settingsSnapshot.set(.stayAwake, .bool(true))
        let snapshot = try await DeviceSettingsCommand.read(on: Self.emulator, backend: backend)
        #expect(snapshot[.stayAwake] == .bool(true))
        #expect(backend.stateCalls == ["settings read"])
        #expect(throws: (any Error).self) { try DeviceSettingsCommand.parse(["window_animation_scale", "--device", "emulator-5554"]) }
        #expect(CommandEffect.of("device-settings") == .none)
        #expect(AuditCoverage.table["device-settings"] == .routed)
    }

    @Test("an unreadable setting adds one stderr note naming it, and the JSON stays one object")
    func unreadableNote() {
        var snapshot = DeviceSettingsSnapshot()
        snapshot.set(.windowAnimationScale, nil)
        let output = DeviceSettingsCommand.output(snapshot, json: true, on: Self.emulator)
        #expect(output.text.hasPrefix("{") && !output.text.contains("\n"))
        #expect(output.notices.map(AgentRenderer.notice) == ["Warning: emulator-5554 gave windowAnimationScale in a form Offsider does not recognise, so it reads null.\n"])
        #expect(DeviceSettingsCommand.output(Self.simulatorSnapshot, json: false, on: Self.simulator).notices.isEmpty)
    }

    /// The `## Device settings` table in docs/device-state.md: one row per setting, `| \`key\` | kind | ...`.
    static func docsRows() throws -> [(key: String, kind: String)] {
        let page = try String(contentsOf: ErrorContractDocsTests.root.appendingPathComponent("docs/device-state.md"), encoding: .utf8)
        let section = try #require(page.components(separatedBy: "\n## Device settings\n").dropFirst().first)
        let body = section.components(separatedBy: "\n## ").first ?? section
        return body.split(separator: "\n").compactMap { line in
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2, cells[0].hasPrefix("`"), cells[0].hasSuffix("`") else { return nil }
            return (String(cells[0].dropFirst().dropLast()), cells[1])
        }
    }

    @Test("every setting in the fixed list has its docs row with its type, in order, and the docs name no other")
    func docsMatchList() throws {
        let rows = try Self.docsRows()
        #expect(rows.map(\.key) == DeviceSetting.allCases.map(\.rawValue))
        for (row, setting) in zip(rows, DeviceSetting.allCases) {
            #expect(row.kind == setting.kind.rawValue, "\(setting.rawValue)")
        }
    }
}
