import Foundation
import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid

@Suite("appearance auto")
@MainActor
struct AndroidAppearanceAutoTests {
    @Test("Android hands night mode back to the system schedule, and says what it was")
    func setsAuto() async throws {
        let (backend, server, emulator) = try AndroidDeviceControlsTests.setUp(night: "yes")
        let device = AndroidDeviceControlsTests.device
        let before = try await AppearanceCommand.applyAuto(on: device, settings: backend, auto: backend)
        #expect(before == .fixed(.dark))
        #expect(emulator.night == "auto")
        #expect(server.services.contains("shell,v2,raw:cmd uimode night auto"))
        #expect(DeviceSettingsReport.appearance(.scheduled("auto"), previous: before?.appearance) == #"{"appearance":"auto","previous":"dark"}"#)
        #expect(AppearanceCommand.autoLine(previous: .dark) == "Appearance: auto (follows the system schedule), was dark")
    }

    @Test("a device already on auto is read and left alone")
    func alreadyAuto() async throws {
        let (backend, server, _) = try AndroidDeviceControlsTests.setUp(night: "auto")
        let before = try await AppearanceCommand.applyAuto(on: AndroidDeviceControlsTests.device, settings: backend, auto: backend)
        #expect(before == .scheduled("auto"))
        #expect(!server.services.contains("shell,v2,raw:cmd uimode night auto"))
    }

    @Test("auto parses in any case, other words are still refused, and iOS refuses it before routing")
    func parsing() async throws {
        #expect(try AppearanceCommand.parse(["AUTO", "--device", "emulator-5554"]).isAuto)
        #expect(try AppearanceCommand.parse(["Auto", "--device", "x"]).target() == nil)
        #expect(throws: (any Error).self) { try AppearanceCommand.parse(["sepia", "--device", "x"]) }
        let refused = await #expect(throws: CLIError.self) {
            try await AppearanceCommand.parse(["auto", "--device", "00000000-0000-0000-0000-000000000001"]).run()
        }
        #expect(refused?.errorDescription?.contains("Android only. Nothing was sent.") == true)
    }

    @Test("setting auto changes device state")
    func effect() throws {
        let command = try OffsiderCommand.parseAsRoot(["appearance", "auto", "--device", "emulator-5554"])
        #expect(CommandEffect.of(command, path: "appearance") != .none)
    }
}
