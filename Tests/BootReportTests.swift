import Foundation
import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid

@Suite("boot report")
@MainActor
struct BootReportTests {
    @Test("boot help names the log file boot writes, in the private logs folder, and no temporary path")
    func helpNamesTheLog() {
        let help = Boot.configuration.discussion.replacingOccurrences(of: "\n", with: " ")
        #expect(help.contains("logs/boot-<avd>.log in Offsider's private directory"))
        #expect(!help.contains("TMPDIR"))
        #expect(EmulatorBooter.logPath(avdName: "<avd>", directory: EmulatorBooter.logsDirectoryName) == "logs/boot-<avd>.log")
    }

    static let pinLocked = AwakeReading(screen: .on, lockScreen: .secure, credential: "pin", userUnlocked: false, memTotalKB: 4_000_000)
    static let unlocked = AwakeReading(screen: .on, lockScreen: .hidden, credential: "none", userUnlocked: true, memTotalKB: 6_149_664)

    static func ledger() throws -> UnlockAttemptLedger {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-boot-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return UnlockAttemptLedger(root: root)
    }

    @Test("JSON keys come in the documented order, with explicit nulls and no error on success")
    func keyOrder() throws {
        let report = BootReport(
            avd: "Offsider_E2E", serial: "emulator-5554", alreadyRunning: true, grpc: true, logPath: nil, memoryMB: 6005, ignored: [],
            bootedBy: ProcessStamp(pid: 4242, startedAt: Date(timeIntervalSince1970: 1_790_000_000)), lock: LockReport(Self.unlocked, savedCode: false, lastAttempt: nil)
        )
        #expect(report.jsonLine() == #"{"version":1,"ok":true,"avd":"Offsider_E2E","serial":"emulator-5554","alreadyRunning":true,"grpc":true,"logPath":null,"memoryMB":6005,"ignored":[],"bootedBy":{"pid":4242,"startedAt":"2026-09-21T14:13:20Z"},"lock":{"type":"none","savedCode":false,"lastAttemptFailed":false,"lastAttempt":null,"userUnlocked":true,"screen":"on","lockScreen":"hidden"},"exitCode":0,"error":null}"#)
    }

    @Test("the lock JSON names the last attempt's outcome and time, never the code")
    func attemptJSON() throws {
        let attempt = UnlockAttemptRecord(outcome: .rejected, at: Date(timeIntervalSince1970: 1_790_000_000), credential: "pin")
        let report = BootReport(avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: true, grpc: true, logPath: nil, memoryMB: nil, ignored: [], lock: LockReport(Self.pinLocked, savedCode: true, lastAttempt: attempt))
        #expect(report.jsonLine().contains(#""lastAttemptFailed":true,"lastAttempt":{"outcome":"rejected","at":"2026-09-21T14:13:20Z","credential":"pin"},"#))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let doctor = String(decoding: try encoder.encode(LockReport(Self.pinLocked, savedCode: true, lastAttempt: attempt)), as: UTF8.self)
        #expect(doctor.contains(#""lastAttempt":{"at":"2026-09-21T14:13:20Z","credential":"pin","outcome":"rejected"},"lastAttemptFailed":true"#))
    }

    @Test("an unreadable state gives null lock fields")
    func unreadableLock() throws {
        let lock = Boot.lockReport(nil, key: "X", store: MemoryUnlockCodeStore(), ledger: try Self.ledger())
        #expect(lock == LockReport(type: nil, savedCode: false, lastAttempt: nil, userUnlocked: nil, screen: nil, lockScreen: nil))
        #expect(BootReport.firstUnlockFailure(avd: "X", serial: "emulator-5554", alreadyRunning: false, reading: nil, lock: lock) == nil)
    }

    @Test("a PIN device waiting for its first unlock fails as device_locked naming the serial, with ok false and exit 7")
    func firstUnlockFailure() throws {
        let lock = Boot.lockReport(Self.pinLocked, key: "Pixel_PIN", store: MemoryUnlockCodeStore(), ledger: try Self.ledger())
        let failure = try #require(BootReport.firstUnlockFailure(avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, reading: Self.pinLocked, lock: lock))
        #expect(failure.message == "Pixel_PIN booted as emulator-5560 but is waiting for its first unlock (PIN); apps cannot start until it is unlocked.")
        var report = BootReport(avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, grpc: true, logPath: "/tmp/x.log", memoryMB: 3906, ignored: [], lock: lock)
        report.error = ErrorPayload(reason: .deviceLocked, message: failure.message, hint: failure.hint)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(report.jsonLine().utf8)) as? [String: Any])
        #expect(object["ok"] as? Bool == false)
        #expect(object["exitCode"] as? Int == 7)
        #expect((object["error"] as? [String: Any])?["reason"] as? String == "device_locked")
        #expect((object["lock"] as? [String: Any])?["userUnlocked"] as? Bool == false)
    }

    @Test("the hint saves a code under the AVD name, types the saved one, or saves it again when Offsider won't type it")
    func hintChoice() throws {
        let store = MemoryUnlockCodeStore()
        let ledger = try Self.ledger()
        let none = Boot.lockReport(Self.pinLocked, key: "Pixel_PIN", store: store, ledger: ledger)
        #expect(none.savedCode == false)
        #expect(none.unlockHint(deviceID: "emulator-5560", codeKey: "Pixel_PIN").contains("offsider unlock-code set --device Pixel_PIN"))
        #expect(none.unlockHint(deviceID: "emulator-5560", codeKey: "Pixel_PIN").contains("offsider wake --unlock --device emulator-5560"))

        store.codes["Pixel_PIN"] = try #require(UnlockCode("1234"))
        let saved = Boot.lockReport(Self.pinLocked, key: "Pixel_PIN", store: store, ledger: ledger)
        #expect(saved.savedCode)
        #expect(saved.unlockHint(deviceID: "emulator-5560", codeKey: "Pixel_PIN").hasPrefix("Run `offsider wake --unlock --device emulator-5560`"))

        try ledger.record(UnlockAttemptRecord(outcome: .started, at: Date(), credential: "pin"), for: "Pixel_PIN")
        let unknown = Boot.lockReport(Self.pinLocked, key: "Pixel_PIN", store: store, ledger: ledger)
        #expect(unknown.lastAttemptFailed)
        #expect(unknown.unlockHint(deviceID: "emulator-5560", codeKey: "Pixel_PIN") == "Save it again: `offsider unlock-code set --device Pixel_PIN`")

        try ledger.record(UnlockAttemptRecord(outcome: .rejected, at: Date(), credential: "pin"), for: "Pixel_PIN")
        let wrong = Boot.lockReport(Self.pinLocked, key: "Pixel_PIN", store: store, ledger: ledger)
        #expect(wrong.unlockHint(deviceID: "emulator-5560", codeKey: "Pixel_PIN") == "Save the right one: `offsider unlock-code set --device Pixel_PIN`")
    }

    @Test("a boot stuck on a wrong saved PIN says so, and its Try command runs on an emulator")
    func firstUnlockWithWrongCode() throws {
        let attempt = UnlockAttemptRecord(outcome: .rejected, at: nil, credential: "pin")
        let lock = LockReport(Self.pinLocked, savedCode: true, lastAttempt: attempt)
        let failure = try #require(BootReport.firstUnlockFailure(avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, reading: Self.pinLocked, lock: lock))
        #expect(failure.message == "Pixel_PIN booted as emulator-5560 but is waiting for its first unlock (PIN); apps cannot start until it is unlocked.\nThe saved PIN is wrong: Pixel_PIN stayed locked after Offsider typed it.\nSave the right one: `offsider unlock-code set --device Pixel_PIN`\nOffsider won't type it again: repeated wrong PINs can lock a phone out.")
        #expect(failure.hint == "offsider unlock-code set --device Pixel_PIN")
        #expect(failure.ask == "Can you save the right PIN for \(PersonAsk.devicePlaceholder)? Run this in your own terminal: `offsider unlock-code set --device Pixel_PIN`")

        let saved = LockReport(Self.pinLocked, savedCode: true, lastAttempt: nil)
        #expect(try #require(BootReport.firstUnlockFailure(avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, reading: Self.pinLocked, lock: saved)).ask == nil)
    }

    @Test("a boot waiting for its first unlock asks a person only when no saved code will be typed")
    func firstUnlockAsk() throws {
        let unsaved = try #require(BootReport.firstUnlockFailure(
            avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, reading: Self.pinLocked, lock: LockReport(Self.pinLocked, savedCode: false, lastAttempt: nil)
        ))
        let saved = try #require(BootReport.firstUnlockFailure(
            avd: "Pixel_PIN", serial: "emulator-5560", alreadyRunning: false, reading: Self.pinLocked, lock: LockReport(Self.pinLocked, savedCode: true, lastAttempt: nil)
        ))

        #expect(unsaved.ask == FailureReason.deviceLocked.personAsk)
        #expect(CLIError(errorDescription: saved.message, reason: .deviceLocked, hint: saved.hint, ask: saved.ask, asksPerson: saved.ask != nil).ask == nil)
        #expect(saved.hint == "Run `offsider wake --unlock --device emulator-5560` once to type the saved code; on a phone that is not a test device it asks for Touch ID first.")
    }

    @Test("a device with no credential never reads the Keychain")
    func noCredentialSkipsKeychain() throws {
        let store = MemoryUnlockCodeStore()
        store.codes["X"] = try #require(UnlockCode("1234"))
        #expect(Boot.lockReport(Self.unlocked, key: "X", store: store, ledger: try Self.ledger()).savedCode == false)
    }

    @Test("an unlocked device with its lock screen up gets a wake note, and little RAM a warning; an agent reads each as one line")
    func notes() throws {
        let showing = AwakeReading(screen: .on, lockScreen: .swipe, credential: "none", userUnlocked: true, memTotalKB: 2_000_000)
        let screen = try #require(BootReport.screenNotice(avd: "X", serial: "emulator-5554", reading: showing))
        #expect(AgentRenderer.notice(screen) == "Note: X is on, swipe lock screen showing; run `offsider wake --device emulator-5554` before sending input.\n")
        #expect(screen.command == "offsider wake --device emulator-5554")
        #expect(BootReport.screenNotice(avd: "X", serial: "emulator-5554", reading: Self.unlocked) == nil)
        let memory = try #require(BootReport.memoryNotice(avd: "X", reading: showing))
        #expect(AgentRenderer.notice(memory) == "Warning: X has 1.9 GB of RAM, which is tight for a React Native debug build. Close it, then run `offsider boot X --memory 4096`.\n")
        #expect(memory.command == "offsider boot X --memory 4096")
        #expect(BootReport.memoryNotice(avd: "X", reading: Self.unlocked) == nil)
        let boundary = AwakeReading(screen: .on, lockScreen: .hidden, memTotalKB: BootReport.lowMemoryKB)
        #expect(BootReport.memoryNotice(avd: "X", reading: boundary) == nil)
    }

    @Test("a process stamp reads as a pid, an age and a local time, with the date once it is over a day old")
    func stampSummary() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let started = Date(timeIntervalSince1970: 1_790_000_000)
        let stamp = ProcessStamp(pid: 4242, startedAt: started)
        #expect(stamp.summary(now: started.addingTimeInterval(4), timeZone: utc) == "pid 4242, started 4 s ago at 14:13:20")
        #expect(stamp.summary(now: started.addingTimeInterval(840), timeZone: utc) == "pid 4242, started 14 min ago at 14:13:20")
        #expect(stamp.summary(now: started.addingTimeInterval(7_300), timeZone: utc) == "pid 4242, started 2 h ago at 14:13:20")
        #expect(stamp.summary(now: started.addingTimeInterval(3 * 86_400), timeZone: utc) == "pid 4242, started 3 days ago at 21 Sep 14:13")
        #expect(stamp.summary(now: started.addingTimeInterval(-5), timeZone: utc) == "pid 4242, started 0 s ago at 14:13:20")
    }

    @Test("a simulator neither Offsider nor simctl boots names its runtime, both causes and a person's fix, and never a raw simctl command")
    func simulatorBootFailure() {
        let udid = "00000000-0000-0000-0000-000000000001"
        let failure = SimulatorBootTarget.bootFailure(
            name: "Old Phone", udid: udid, runtime: "iOS 26.5",
            offsider: SimulatorBootTarget.cause("The operation couldn’t be completed. Invalid argument\n"),
            simctl: "Unable to boot device because we cannot determine the runtime bundle."
        )
        #expect(failure.message == """
        Old Phone (\(udid), iOS 26.5) did not boot, through Offsider or simctl.
        Offsider: The operation couldn’t be completed. Invalid argument
        simctl: Unable to boot device because we cannot determine the runtime bundle.
        Its runtime, iOS 26.5, may need installing or repairing: a person can check Xcode > Settings > Components. Or boot a simulator on another runtime: `offsider devices` lists them.
        """)
        #expect(failure.hint == "offsider devices")
        #expect(!failure.message.contains("xcrun"))

        let bare = SimulatorBootTarget.bootFailure(name: "Old Phone", udid: udid, runtime: nil, offsider: SimulatorBootTarget.cause(" \n"), simctl: "exit status 1").message
        #expect(bare.hasPrefix("Old Phone (\(udid)) did not boot, through Offsider or simctl.\nOffsider: no reason given\nsimctl: exit status 1\nIts runtime may need installing or repairing: "))
    }
}
