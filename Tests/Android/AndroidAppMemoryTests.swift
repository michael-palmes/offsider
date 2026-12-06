import Foundation
import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid

@Suite("app info --memory")
@MainActor
struct AndroidAppMemoryTests {
    nonisolated static let package = "com.mpalmes.offsider.playground.rn"

    nonisolated static func meminfo(package: String = package, total: String = "           TOTAL PSS:    41234            TOTAL RSS:    98765       TOTAL SWAP PSS:      120") -> String {
        """
        Applications Memory Usage (in Kilobytes):
        Uptime: 1000 Realtime: 1000

        ** MEMINFO in pid 4120 [\(package)] **
                           Pss  Private  Private  SwapPss      Rss     Heap     Heap     Heap
                         Total    Dirty    Clean    Dirty    Total     Size    Alloc     Free
                        ------   ------   ------   ------   ------   ------   ------   ------
          Native Heap    12000    11900        0       40    13000    20000    15000     5000
          Dalvik Heap     6000     5900        0       20     7000    10000     8000     2000
                TOTAL    41234    30000     5000      120    98765    30000    23000     7000

         App Summary
                               Pss(KB)                        Rss(KB)
                                ------                         ------
                   Java Heap:     6543                          17000
                 Native Heap:    12001                          13000
                        Code:     9000                          30000
                       Stack:      500                            510

        \(total)

         Objects
                       Views:       42         ViewRootImpl:        1
        """
    }

    @Test("Android reads total PSS, Java heap, native heap and resident size from the App Summary alone")
    func parsesSummary() {
        #expect(AndroidAppMemory.parse(Self.meminfo(), package: Self.package) == .memory(AppMemory(totalPss: 41234, javaHeap: 6543, nativeHeap: 12001, resident: 98765)))
    }

    @Test("older Android's TOTAL: line gives the PSS and leaves the resident size null")
    func olderTotal() {
        let reading = AndroidAppMemory.parse(Self.meminfo(total: "               TOTAL:    41234       TOTAL SWAP PSS:      120"), package: Self.package)
        #expect(reading == .memory(AppMemory(totalPss: 41234, javaHeap: 6543, nativeHeap: 12001, resident: nil)))
    }

    @Test("an app with a second process reads its own process's section alone, before or after the other")
    func secondProcess() {
        let remote = Self.meminfo(package: "\(Self.package):remote", total: "           TOTAL PSS:    777            TOTAL RSS:    888")
        let expected = AndroidAppMemory.Reading.memory(AppMemory(totalPss: 41234, javaHeap: 6543, nativeHeap: 12001, resident: 98765))
        #expect(AndroidAppMemory.parse(remote + "\n" + Self.meminfo(), package: Self.package) == expected)
        #expect(AndroidAppMemory.parse(Self.meminfo() + "\n" + remote, package: Self.package) == expected)
    }

    @Test("an app whose own process is not running reads as not running, even while a helper process of it runs")
    func notRunning() {
        #expect(AndroidAppMemory.parse("No process found for: \(Self.package)\n", package: Self.package) == .notRunning)
        #expect(AndroidAppMemory.parse(Self.meminfo(package: "\(Self.package):remote"), package: Self.package) == .notRunning)
    }

    @Test("another process's section, two sections for its own process, no summary or an odd number is unreadable, never a guess", arguments: [
        meminfo(package: "com.example.other"),
        meminfo(package: "\(package).main"),
        meminfo() + "\n" + meminfo(),
        "** MEMINFO in pid 1 [\(package)] **\nTOTAL PSS: 5\n",
        meminfo(total: "           TOTAL PSS:    4e3            TOTAL RSS:    1"),
        meminfo(total: "           TOTAL PSS:    -1"),
    ])
    func unreadable(_ output: String) {
        #expect(AndroidAppMemory.parse(output, package: Self.package) == .unreadable)
    }

    @Test("the read is one quoted dumpsys call that changes nothing")
    func script() {
        #expect(AndroidAppMemory.script(package: Self.package) == "dumpsys meminfo 'com.mpalmes.offsider.playground.rn' 2>&1")
    }

    @Test("--memory adds a memory object at the end of the JSON, and null when nothing was read; without it there is none")
    func report() {
        let device = DeviceID(rawValue: "emulator-5554", platform: .android)
        let info = AppInfo(app: Self.package, running: true)
        let memory = AppMemory(totalPss: 1, javaHeap: 2, nativeHeap: 3, resident: 4)
        #expect(AppReport.info(info, memory: .some(memory), on: device).hasSuffix(#","memory":{"totalPssKb":1,"javaHeapKb":2,"nativeHeapKb":3,"residentKb":4}}"#))
        #expect(AppReport.info(info, memory: .some(nil), on: device).hasSuffix(#","memory":null}"#))
        #expect(!AppReport.info(info, on: device).contains("memory"))
    }

    @Test("a simulator reads this process's own resident size, and a pid that is not running reads nothing")
    func simulatorResident() throws {
        let own = try #require(IOSBackend.residentKilobytes(pid: Int(getpid())))
        #expect(own > 0)
        #expect(IOSBackend.residentKilobytes(pid: 0) == nil)
        #expect(IOSBackend.residentKilobytes(pid: Int(Int32.max)) == nil)
    }

    @Test("the person view names each figure, and says when nothing was read")
    func personLine() {
        #expect(AppInfoCommand.memoryLine(AppMemory(totalPss: 10, resident: 20)) == "PSS 10 KB, resident 20 KB")
        #expect(AppInfoCommand.memoryLine(nil).hasPrefix("not read"))
    }
}
