import Darwin
import Foundation
@testable import OffsiderCore
import Testing

@Suite("long runs: disk and run folder")
struct LongRunDiskTests {
    static let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func line(_ command: String) -> RunManifestLine {
        RunManifestLine(command: command, time: now, ms: 5, exit: 0)
    }

    @Test("under 2 GB free, a capture write fails with disk_full and its fix, and writes nothing")
    func diskFullBeforeWrite() throws {
        let root = try makePrivateLockRoot()
        let target = (root as NSString).appendingPathComponent("0001-screenshot-14.03.22.png")
        do {
            try RunFolder.writeNew(Data("png".utf8), toPath: target, free: { _ in 1_400_000_000 })
            Issue.record("expected disk_full")
        } catch let full as DiskFull {
            #expect(full.reason == .diskFull)
            #expect(full.failureMessage.hasPrefix("Only 1.4 GB is free on the disk holding \(root), and captures stop below 2 GB."))
            #expect(full.failureMessage.contains("Free space"))
        }
        #expect(!FileManager.default.fileExists(atPath: target))
        try RunFolder.writeNew(Data("png".utf8), toPath: target, free: { _ in 50_000_000_000 })
        try RunFolder.writeNew(Data("png".utf8), toPath: target + "2", free: { _ in nil })
        #expect(FileManager.default.fileExists(atPath: target + "2"))
    }

    @Test("ENOSPC from a private write is disk_full, never private_directory_unsafe; other errors keep their reason")
    func lockOnFullDisk() {
        let full = PrivateDirectoryError(.system(operation: "write", code: ENOSPC), path: "/private/offsider-501/locks/ios-X.lock")
        #expect(full.reason == .diskFull)
        #expect(full.failureMessage == "The disk holding /private/offsider-501/locks/ios-X.lock is full. Free space, such as old run folders or simulators you no longer use, then retry.")
        #expect(full.hint == "offsider doctor")
        #expect(PrivateDirectoryError(.system(operation: "write", code: EDQUOT), path: "/x").reason == .diskFull)
        #expect(PrivateDirectoryError(.system(operation: "open", code: EACCES), path: "/x").reason == .privateDirectoryUnsafe)
        #expect(PrivateDirectoryError(.unsafeDirectory, path: "/x").reason == .privateDirectoryUnsafe)
    }

    @Test("a capture whose write fails part way leaves no partial file behind")
    func noPartialCapture() throws {
        let root = try makePrivateLockRoot()
        let target = (root as NSString).appendingPathComponent("0002-screenshot-14.03.23.png")
        var calls = 0
        let failing: RunFolder.Writer = { descriptor, data in
            calls += 1
            guard calls == 1 else { return (-1, ENOSPC) }
            return RunFolder.systemWrite(descriptor, data.prefix(3))
        }
        #expect(throws: PrivateDirectoryError.self) {
            try RunFolder.writeNew(Data(repeating: 7, count: 64), toPath: target, free: { _ in nil }, write: failing)
        }
        #expect(!FileManager.default.fileExists(atPath: target))
    }

    @Test("a short manifest write is cut back, so the next line is never glued to it and both later lines parse")
    func shortManifestWrite() throws {
        let folder = RunFolder(path: try makePrivateLockRoot())
        try folder.append(Self.line("screenshot"))
        var calls = 0
        let short: RunFolder.Writer = { descriptor, data in
            calls += 1
            guard calls == 1 else { return (-1, ENOSPC) }
            return RunFolder.systemWrite(descriptor, data.prefix(10))
        }
        #expect(throws: PrivateDirectoryError.self) { try folder.append(Self.line("tap"), write: short) }
        try folder.append(Self.line("describe-ui"))
        #expect(folder.manifest().map(\.command) == ["screenshot", "describe-ui"])
    }

    @Test("a manifest an older build left without its last newline gets one before the next line")
    func unterminatedManifest() throws {
        let folder = RunFolder(path: try makePrivateLockRoot())
        try folder.append(Self.line("screenshot"))
        let handle = try #require(FileHandle(forWritingAtPath: folder.file(RunFolder.manifestName)))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"n":2,"comm"#.utf8))
        try handle.close()
        try folder.append(Self.line("tap"))
        #expect(folder.manifest().map(\.command) == ["screenshot", "tap"])
    }

    @Test("run files carry four digits, so file 1000 lists after 999 in a plain sort, and the shown number is the name's own")
    func fourDigitNames() {
        let names = [999, 1000, 10, 1].map { RunFolder.fileName(number: $0, kind: "screenshot", at: Self.now, extension: "png", timeZone: TimeZone(identifier: "UTC")!) }
        #expect(names[0] == "0999-screenshot-14.13.20.png")
        #expect(names.sorted() == [names[3], names[2], names[0], names[1]])
        #expect(RunFolder.numberPart(of: names[1]) == "1000")
        #expect(RunFolder.numberPart(of: "123-screenshot-14.03.22.png") == "123")
    }

    @Test("unrecorded files from an older three-digit run and a four-digit one list in number order")
    func unrecordedOrder() throws {
        let folder = RunFolder(path: try makePrivateLockRoot())
        for name in ["1000-screenshot-01.00.00.png", "999-screenshot-00.59.59.png", "0998-screenshot-00.59.58.png"] {
            try RunFolder.writeNew(Data("x".utf8), toPath: folder.file(name), free: { _ in nil })
        }
        #expect(folder.unrecorded(given: []) == ["0998-screenshot-00.59.58.png", "999-screenshot-00.59.59.png", "1000-screenshot-01.00.00.png"])
    }

    @Test("a manifest over the read limit says it was cut short; one under it does not")
    func truncatedManifest() throws {
        let folder = RunFolder(path: try makePrivateLockRoot())
        try folder.append(Self.line("screenshot"))
        #expect(folder.manifestRead().truncated == false)
        let handle = try #require(FileHandle(forWritingAtPath: folder.file(RunFolder.manifestName)))
        try handle.seekToEnd()
        let filler = Data((Self.line("tap").jsonLine() + "\n").utf8)
        var block = Data()
        while block.count < 1 << 20 { block.append(filler) }
        for _ in 0..<17 { try handle.write(contentsOf: block) }
        try handle.close()
        let read = folder.manifestRead()
        #expect(read.truncated)
        #expect(read.lines.first?.command == "screenshot")
    }

    @Test("the private captures folder drops this user's files over a day old and keeps newer ones, links and folders")
    func capturesPrune() throws {
        let folder = try makePrivateLockRoot()
        let fm = FileManager.default
        func make(_ name: String, age: TimeInterval) throws -> String {
            let path = (folder as NSString).appendingPathComponent(name)
            try RunFolder.writeNew(Data("x".utf8), toPath: path, free: { _ in nil })
            try fm.setAttributes([.modificationDate: Self.now.addingTimeInterval(-age)], ofItemAtPath: path)
            return path
        }
        let old = try make("Screenshot old.png", age: 90_000)
        let fresh = try make("Screenshot new.png", age: 3_600)
        let link = (folder as NSString).appendingPathComponent("link.png")
        try fm.createSymbolicLink(atPath: link, withDestinationPath: fresh)
        try fm.createDirectory(atPath: (folder as NSString).appendingPathComponent("sub"), withIntermediateDirectories: false)
        #expect(CapturesFolder.prune(folder, now: Self.now) == 1)
        #expect(!fm.fileExists(atPath: old))
        #expect(fm.fileExists(atPath: fresh))
        #expect((try? fm.destinationOfSymbolicLink(atPath: link)) == fresh)
    }

    @Test("a capture scans the captures folder at most once an hour")
    func capturesPruneThrottled() throws {
        let folder = try makePrivateLockRoot()
        let fm = FileManager.default
        let old = (folder as NSString).appendingPathComponent("Screenshot old.png")
        func plant() throws {
            try RunFolder.writeNew(Data("x".utf8), toPath: old)
            try fm.setAttributes([.modificationDate: Self.now.addingTimeInterval(-90_000)], ofItemAtPath: old)
        }
        try plant()
        #expect(CapturesFolder.pruneIfDue(folder, now: Self.now) == 1)
        try plant()
        #expect(CapturesFolder.pruneIfDue(folder, now: Self.now.addingTimeInterval(600)) == 0)
        #expect(fm.fileExists(atPath: old))
        #expect(CapturesFolder.pruneIfDue(folder, now: Self.now.addingTimeInterval(3_700)) == 1)
    }

    @Test("free space is read from the nearest existing folder, and shown as Finder's decimal gigabytes")
    func freeSpace() throws {
        let root = try makePrivateLockRoot()
        #expect((DiskSpace.free(at: (root as NSString).appendingPathComponent("missing/deeper/file.png")) ?? 0) > 0)
        #expect(DiskSpace.gigabytes(1_400_000_000) == "1.4 GB")
        #expect(DiskSpace.gigabytes(2_000_000_000) == "2 GB")
        #expect(DiskSpace.gigabytes(123_400_000_000) == "123 GB")
    }
}
