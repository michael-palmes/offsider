import Foundation
import Testing
import OffsiderCore

@Suite("Doctor Report Tests")
struct DoctorReportTests {
    private func report(_ statuses: [CheckStatus], udid: String? = nil) -> DoctorReport {
        DoctorReport(
            offsiderVersion: "0.2.0",
            udid: udid,
            xcode: XcodeSummary(developerDir: nil, version: "27.0", build: nil, coreSimulator: nil),
            booted: [],
            checks: statuses.enumerated().map { index, status in
                DoctorCheckResult(id: DoctorCheckID.allCases[index], status: status, detail: "detail")
            }
        )
    }

    private func jsonObject(_ report: DoctorReport) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: try report.jsonData())
        return try #require(object as? [String: Any])
    }

    @Test("The worst status wins and skip counts as pass")
    func aggregation() {
        #expect(CheckStatus.aggregate([.pass, .warn]) == .warn)
        #expect(CheckStatus.aggregate([.pass, .warn, .fail]) == .fail)
        #expect(CheckStatus.aggregate([.pass, .skip]) == .pass)
        #expect(CheckStatus.aggregate([.skip]) == .pass)
        #expect(CheckStatus.aggregate([]) == .pass)
    }

    @Test("Exit codes are 0 for pass, 3 for warnings and 4 for failures")
    func exitCodes() {
        #expect(report([.pass, .skip]).exitCode.rawValue == 0)
        #expect(report([.pass, .warn]).exitCode.rawValue == 3)
        #expect(report([.warn, .fail]).exitCode.rawValue == 4)
    }

    @Test("JSON has exactly the documented top-level keys")
    func topLevelKeys() throws {
        let object = try jsonObject(report([.warn]))
        #expect(Set(object.keys) == ["version", "offsiderVersion", "status", "udid", "device", "xcode", "booted", "android", "checks", "fixes", "host"])
        #expect(object["version"] as? Int == 1)
        #expect(object["status"] as? String == "warn")
        #expect((object["fixes"] as? [Any])?.isEmpty == true)
    }

    @Test("Missing values encode as explicit nulls")
    func explicitNulls() throws {
        let object = try jsonObject(report([.pass]))
        #expect(object["udid"] is NSNull)
        let xcode = try #require(object["xcode"] as? [String: Any])
        #expect(Set(xcode.keys) == ["developerDir", "version", "build", "coreSimulator"])
        #expect(xcode["build"] is NSNull)
        let check = try #require((object["checks"] as? [[String: Any]])?.first)
        #expect(Set(check.keys) == ["id", "title", "status", "detail", "hint", "fixable"])
        #expect(check["hint"] is NSNull)
    }

    @Test("A report with a UDID carries it")
    func udidIsEncoded() throws {
        let object = try jsonObject(report([.pass], udid: "ABC"))
        #expect(object["udid"] as? String == "ABC")
    }

    @Test("JSON keys are sorted so output is stable")
    func sortedKeys() throws {
        let text = try #require(String(data: try report([.pass]).jsonData(), encoding: .utf8))
        let booted = try #require(text.range(of: "\"booted\""))
        let version = try #require(text.range(of: "\"version\" : 1"))
        #expect(booted.lowerBound < version.lowerBound)
    }

    @Test("Check ids are the documented contract strings")
    func checkIdentifiers() {
        #expect(DoctorCheckID.allCases.map(\.rawValue) == [
            "xcode.developer-dir",
            "xcode.trust",
            "xcode.version",
            "xcode.frameworks",
            "coresimulator.version",
            "xcode.private-api",
            "host.simulator-app",
            "host.device-hub",
            "hid.stabilization",
            "hid.broker-dir",
            "simulators.booted",
            "simulators.crash-loop",
            "simulator.state",
            "simulator.device-window",
            "simulator.resize-mode",
            "simulator.dtuhidd",
            "simulator.dtuhidd-active-flag",
            "simulator.hid-transport",
            "simulator.keyboard",
            "simulator.accessibility",
            "simulator.crash-loop",
            "simulator.slowdown",
            "android.sdk",
            "android.adb",
            "android.adb-server",
            "android.adb-mdns",
            "android.emulator",
            "android.helper-bundle",
            "android.devices",
            "android-device.state",
            "android-device.image",
            "android-device.memory",
            "android-device.host-memory",
            "android-device.screen",
            "android-device.lock",
            "android-device.stay-awake",
            "android-device.grpc",
            "android-device.uiautomation",
            "android-device.helper",
            "android-device.metro-reverse",
            "android-device.webview",
            "android-device.adb-expiry",
            "android-device.system-updates",
            "android-device.battery",
            "ios-device.xcode",
            "ios-device.coredevice",
            "ios-device.listed",
            "ios-device.transport",
            "ios-device.pairing",
            "ios-device.developer-mode",
            "ios-device.ddi",
            "ios-device.tunnel",
            "ios-device.lock-state",
            "ios-device.hid",
            "ios-device.ui-automation",
            "ios-device.session",
            "ios-device.usbmuxd",
            "ios-device.runner-signing",
            "ios-device.runner-build",
            "ios-device.runner-trust",
            "device.lease",
            "device.recording",
            "device.screen-reader",
            "device.policy",
            "audit.file",
            "audit.chain",
            "host.load",
            "host.disk",
            "host.sessions",
            "install.bundle",
            "install.skill",
            "install.rules",
            "install.hook",
            "install.deny-rules",
            "managed.policy",
            "harness.managed",
            "unattended.session",
            "unattended.sleep",
            "unattended.keychain",
            "unattended.logins",
            "unattended.device",
            "unattended.lease",
            "unattended.wait-lock",
            "unattended.variable",
            "unattended.guard",
            "unattended.prompts",
            "unattended.auto-mode",
        ])
        #expect(DoctorCheckID.allCases.filter(\.isPerSimulator).count == 10)
        #expect(DoctorCheckID.allCases.filter(\.isAndroidHost).count == 7)
        #expect(DoctorCheckID.allCases.filter(\.isPerAndroidDevice).count == 15)
    }

    @Test("an iOS report encodes device and android as null")
    func iosReportNulls() throws {
        let object = try jsonObject(report([.pass]))
        #expect(object["device"] is NSNull)
        #expect(object["android"] is NSNull)
    }

    static let androidReport = DoctorReport(
        offsiderVersion: "0.5.0",
        udid: nil,
        device: DoctorDevice(id: "emulator-5556", platform: "android", name: "Offsider_E2E", kind: "emulator"),
        xcode: XcodeSummary(developerDir: nil, version: nil, build: nil, coreSimulator: nil),
        booted: [],
        android: AndroidSummary(
            sdkRoot: "/sdk",
            sdkSource: "default location",
            adbPath: "/sdk/platform-tools/adb",
            adbVersion: "37.0.0-14910828",
            adbServer: "127.0.0.1:5037",
            adbServerVersion: 41,
            emulatorRevision: nil,
            devices: [AndroidDeviceRow(serial: "emulator-5556", kind: "emulator", state: "Booted", avd: "Offsider_E2E", apiLevel: 36)]
        ),
        checks: [DoctorCheckResult(id: .androidDeviceGrpc, status: .pass, detail: "127.0.0.1:8556, token auth, getStatus 9 ms; commands use gRPC")]
    )

    @Test("an Android report keeps version 1 and fills device and android, with explicit nulls")
    func androidReportShape() throws {
        let object = try jsonObject(Self.androidReport)
        #expect(object["version"] as? Int == 1)
        let device = try #require(object["device"] as? [String: Any])
        #expect(device["platform"] as? String == "android")
        #expect(device["kind"] as? String == "emulator")
        #expect(Set(device.keys) == ["id", "platform", "name", "kind", "source", "lock"])
        #expect(device["source"] is NSNull)
        #expect(device["lock"] is NSNull)
        let android = try #require(object["android"] as? [String: Any])
        #expect(Set(android.keys) == ["sdkRoot", "sdkSource", "adbPath", "adbVersion", "adbServer", "adbServerVersion", "emulatorRevision", "devices"])
        #expect(android["emulatorRevision"] is NSNull)
        let row = try #require((android["devices"] as? [[String: Any]])?.first)
        #expect(Set(row.keys) == ["serial", "kind", "state", "avd", "apiLevel"])
        #expect(try JSONDecoder().decode(DoctorReport.self, from: try Self.androidReport.jsonData()) == Self.androidReport)
    }

    @Test("A report round-trips through JSON")
    func roundTrip() throws {
        let original = DoctorReport(
            offsiderVersion: "0.2.0",
            udid: nil,
            xcode: XcodeSummary(developerDir: "/dev", version: "27.0", build: "27A1", coreSimulator: "1155.4"),
            booted: [BootedSimulator(udid: "U", name: "iPhone", osVersion: "iOS 27.0", deviceType: "iPhone")],
            checks: [DoctorCheckResult(id: .deviceHub, status: .warn, detail: "d", hint: "h", fixable: true)],
            fixes: [DoctorFixResult(id: .deviceHub, action: "Open Device Hub", outcome: .applied, detail: "Opened")]
        )
        let decoded = try JSONDecoder().decode(DoctorReport.self, from: try original.jsonData())
        #expect(decoded == original)
    }
}
