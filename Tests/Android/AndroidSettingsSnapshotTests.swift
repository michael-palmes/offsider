import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

@Suite("Android device settings read")
@MainActor
struct AndroidSettingsSnapshotTests {
    static let shellPrefix = AndroidAwakeStateTests.shellPrefix

    /// A made-up emulator with animations off, larger text, dark mode and colour correction on, as the one script prints it.
    nonisolated static func output(
        window: String = "0", transition: String = "0", animator: String = "0", highContrast: String = "null", inversion: String = "0",
        correction: String = "1", mode: String = "11", fontScale: String = "1.3", autoRotate: String = "0", userRotation: String = "1",
        night: String = "yes", awake: String = AndroidAwakeStateTests.motoAwake
    ) -> String {
        """
        offsider-setting.window_animation_scale=\(window)
        offsider-setting.transition_animation_scale=\(transition)
        offsider-setting.animator_duration_scale=\(animator)
        offsider-setting.high_text_contrast_enabled=\(highContrast)
        offsider-setting.accessibility_display_inversion_enabled=\(inversion)
        offsider-setting.accessibility_display_daltonizer_enabled=\(correction)
        offsider-setting.accessibility_display_daltonizer=\(mode)
        offsider-setting.font_scale=\(fontScale)
        offsider-setting.accelerometer_rotation=\(autoRotate)
        offsider-setting.user_rotation=\(userRotation)
        Night mode: \(night)
        maker=Google
        \(awake)
        """
    }

    @Test("every setting reads from one script's output, unset ones as Android's defaults")
    func parsesEverySetting() {
        let snapshot = AndroidSettingsSnapshot.parse(Self.output())
        #expect(snapshot[.windowAnimationScale] == .number(0))
        #expect(snapshot[.transitionAnimationScale] == .number(0))
        #expect(snapshot[.animatorDurationScale] == .number(0))
        #expect(snapshot[.highTextContrast] == .bool(false))
        #expect(snapshot[.colourInversion] == .bool(false))
        #expect(snapshot[.colourCorrection] == .bool(true))
        #expect(snapshot[.colourCorrectionMode] == .text("protanomaly"))
        #expect(snapshot[.fontScale] == .number(1.3))
        #expect(snapshot[.contentSize] == .text("extra-extra-large"))
        #expect(snapshot[.appearance] == .text("dark"))
        #expect(snapshot[.stayAwake] == .bool(false))
        #expect(snapshot[.screen] == .text("on"))
        #expect(snapshot[.autoRotate] == .bool(false))
        #expect(snapshot[.userRotation] == .number(1))
        #expect(snapshot[.reduceMotion] == nil)
        #expect(snapshot[.increaseContrast] == nil)
        #expect(snapshot.unreadable.isEmpty)
    }

    @Test("null scales are Android's default 1, and a never-set correction mode is deuteranomaly")
    func nullDefaults() {
        let snapshot = AndroidSettingsSnapshot.parse(Self.output(
            window: "null", transition: "null", animator: "null", mode: "null", fontScale: "null", autoRotate: "null", userRotation: "null"
        ))
        #expect(snapshot[.autoRotate] == .bool(false))
        #expect(snapshot[.userRotation] == .number(0))
        #expect(snapshot[.windowAnimationScale] == .number(1))
        #expect(snapshot[.animatorDurationScale] == .number(1))
        #expect(snapshot[.fontScale] == .number(1))
        #expect(snapshot[.contentSize] == .text("large"))
        #expect(snapshot[.colourCorrectionMode] == .text("deuteranomaly"))
        #expect(snapshot.unreadable.isEmpty)
    }

    @Test("the correction mode reads null while colour correction is off, whatever the mode")
    func modeOnlyWhileOn() {
        let snapshot = AndroidSettingsSnapshot.parse(Self.output(correction: "0", mode: "nonsense"))
        #expect(snapshot[.colourCorrection] == .bool(false))
        #expect(snapshot[.colourCorrectionMode] == nil)
        #expect(snapshot.unreadable.isEmpty)
    }

    @Test("odd values read null and are named unreadable, leaving the rest", arguments: [
        ("window", "abc"), ("window", "-1"), ("window", "nan"), ("window", "inf"), ("window", ""),
        ("highContrast", "2"), ("highContrast", "true"), ("fontScale", "0"), ("mode", "99"), ("night", "maybe"),
        ("autoRotate", "2"), ("userRotation", "4"), ("userRotation", "-1"), ("userRotation", "1.5"), ("userRotation", ""),
    ])
    func oddValues(field: String, value: String) {
        let output: String
        let expected: [DeviceSetting]
        switch field {
        case "autoRotate": output = Self.output(autoRotate: value); expected = [.autoRotate]
        case "userRotation": output = Self.output(userRotation: value); expected = [.userRotation]
        case "window": output = Self.output(window: value); expected = [.windowAnimationScale]
        case "highContrast": output = Self.output(highContrast: value); expected = [.highTextContrast]
        case "fontScale": output = Self.output(fontScale: value); expected = [.contentSize, .fontScale]
        case "mode": output = Self.output(mode: value); expected = [.colourCorrectionMode]
        default: output = Self.output(night: value); expected = [.appearance]
        }
        let snapshot = AndroidSettingsSnapshot.parse(output)
        #expect(snapshot.unreadableInOrder == expected)
        for setting in expected { #expect(snapshot[setting] == nil) }
        #expect(snapshot[.screen] == .text("on"))
    }

    @Test("a missing line, or no power and keyguard lines, reads unreadable rather than a default")
    func missingLines() {
        let withoutFontScale = Self.output().split(separator: "\n").filter { !$0.contains("font_scale") }.joined(separator: "\n")
        #expect(AndroidSettingsSnapshot.parse(withoutFontScale).unreadableInOrder == [.contentSize, .fontScale])
        let asleepUnknown = AndroidSettingsSnapshot.parse(Self.output(awake: ""))
        #expect(asleepUnknown.unreadableInOrder == [.stayAwake, .screen])
        #expect(AndroidSettingsSnapshot.parse("").unreadableInOrder == DeviceSetting.allCases.filter { ![.reduceMotion, .increaseContrast, .colourCorrectionMode].contains($0) })
    }

    @Test("stay awake on and a dozing screen read from the awake lines")
    func awakeLines() {
        let awake = AndroidAwakeStateTests.motoAwake
            .replacingOccurrences(of: "mWakefulness=Awake", with: "mWakefulness=Dozing")
            .replacingOccurrences(of: "mStayOnWhilePluggedInSetting=0", with: "mStayOnWhilePluggedInSetting=15")
        let snapshot = AndroidSettingsSnapshot.parse(Self.output(awake: awake))
        #expect(snapshot[.stayAwake] == .bool(true))
        #expect(snapshot[.screen] == .text("dozing"))
    }

    @Test("the screen and stay awake need only the power lines, and a dark panel reads off while wakefulness says awake")
    func powerLinesOnly() {
        let power = "  mWakefulness=Awake\n  mStayOnWhilePluggedInSetting=0\nDisplay Power: state=OFF\n"
        let snapshot = AndroidSettingsSnapshot.parse(Self.output(awake: power))
        #expect(snapshot[.screen] == .text("off"))
        #expect(snapshot[.stayAwake] == .bool(false))
        #expect(snapshot.unreadable.isEmpty)
        #expect(!AndroidSettingsSnapshot.script.contains("lock_settings"))
        #expect(!AndroidSettingsSnapshot.script.contains("window policy"))
    }

    @Test("the script reads only the fixed keys, each a plain settings name, and writes nothing")
    func fixedScript() {
        #expect(AndroidSettingsSnapshot.sources.map(\.key) == [
            "window_animation_scale", "transition_animation_scale", "animator_duration_scale", "high_text_contrast_enabled",
            "accessibility_display_inversion_enabled", "accessibility_display_daltonizer_enabled", "accessibility_display_daltonizer", "font_scale",
            "accelerometer_rotation", "user_rotation",
        ])
        for source in AndroidSettingsSnapshot.sources {
            #expect(["global", "secure", "system"].contains(source.namespace))
            #expect(source.key.allSatisfy { $0.isASCII && ($0.isLowercase || $0 == "_") })
        }
        let script = AndroidSettingsSnapshot.script
        for write in ["settings put", "settings delete", "input ", "cmd uimode night yes", "cmd uimode night no", "svc "] {
            #expect(!script.contains(write), "\(write)")
        }
    }

    @Test("the backend reads every setting in one shell round trip")
    func oneRoundTrip() async throws {
        let server = AndroidAwakeStateTests.server(states: ScriptedOutputs([])) { command in
            command == AndroidSettingsSnapshot.script ? FakeAdbServer.shell(stdout: Self.output()) : nil
        }
        let backend = try AndroidAwakeStateTests.backend(server)
        let snapshot = try await backend.deviceSettings(on: AndroidAwakeStateTests.device)
        #expect(snapshot[.appearance] == .text("dark"))
        #expect(AndroidAwakeStateTests.shellCommands(server) == [AndroidSettingsSnapshot.script])
    }
}
