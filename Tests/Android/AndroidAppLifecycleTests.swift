import Foundation
import OffsiderCore
import Testing
@testable import OffsiderAndroid

@Suite("Android app lifecycle")
@MainActor
struct AndroidAppLifecycleTests {
    static let package = "com.mpalmes.offsider.playground.rn"
    static let device = AndroidBackendTests.device

    /// Android 16's layout: the install time sits under `User 0:`, and the runtime grant after it.
    static let android16Dump = """
    Activity Resolver Table:
      Non-Data Actions:
          android.intent.action.MAIN:
            2bb56f3 com.mpalmes.offsider.playground.rn/.MainActivity filter 4b4ad30

    Packages:
      Package [com.mpalmes.offsider.playground.rn] (82b83b):
        appId=10214
        versionCode=7 minSdk=24 targetSdk=36
        minExtensionVersions=[]
        versionName=1.0.0 (beta)
        flags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]
        timeStamp=2026-10-28 11:32:20
        lastUpdateTime=2026-10-28 11:32:20
        installerPackageName=com.android.vending
        initiatingPackageName=com.android.vending
        requested permissions:
          android.permission.POST_NOTIFICATIONS
        User 0: ceDataInode=344923 installed=true hidden=false suspended=false stopped=false notLaunched=false enabled=0
          firstInstallTime=2026-10-22 00:28:38
          runtime permissions:
            android.permission.POST_NOTIFICATIONS: granted=true, flags=[ USER_SET|USER_SENSITIVE_WHEN_GRANTED]
            android.permission.CAMERA: granted=false, flags=[ USER_SENSITIVE_WHEN_GRANTED]

    Queries:
      system apps queryable: false
    """

    /// Android 8.1's layout, behind the warning line some phones print first: install time at the package's level, no installer for adb.
    static let android8Dump = """
    WARNING: linker: Warning: unable to normalize ""
    Packages:
      Package [com.mpalmes.offsider.playground.rn] (4a1c2e0):
        userId=10123
        versionCode=3 minSdk=21 targetSdk=27
        versionName=0.9.1
        flags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]
        timeStamp=2026-10-27 08:59:59
        firstInstallTime=2026-10-27 09:00:01
        lastUpdateTime=2026-10-27 09:00:02
        User 0: ceDataInode=1209 installed=true hidden=false suspended=false stopped=false notLaunched=false enabled=0 instant=false
          runtime permissions:
    """

    static func infoReply(_ dump: String, zone: String, sdk: Int) -> String {
        dump + "\n\(AndroidAppPackage.zoneMarker)\n\(zone)\n\(sdk)\n"
    }

    static func setUp(_ reply: @escaping @Sendable (String) -> FakeAdbServer.Reply) throws -> (AndroidBackend, FakeAdbServer) {
        let server = FakeAdbServer(handler: FakeAdbServer.devices(
            [device.rawValue],
            host: { $0 == "host:version" ? FakeAdbServer.okay(payload: "0029") : .hang },
            device: { _, service in
                let command = service.hasPrefix("shell,v2,raw:") ? String(service.dropFirst("shell,v2,raw:".count)) : service
                return reply(command)
            }
        ))
        return (try AndroidBackendTests.backend(server), server)
    }

    static func shellCommands(_ server: FakeAdbServer) -> [String] {
        server.services.filter { $0.hasPrefix("shell,v2,raw:") }.map { String($0.dropFirst("shell,v2,raw:".count)) }
    }

    @Test("dumpsys package gives the version, build, installer, install times in the device's zone, the notification grant and the build type")
    func parsesAndroid16() throws {
        let info = try #require(AndroidAppPackage.info(Self.infoReply(Self.android16Dump, zone: "Asia/Tokyo", sdk: 36), package: Self.package))
        #expect(info.version == "1.0.0 (beta)")
        #expect(info.build == "7")
        #expect(info.installer == "com.android.vending")
        #expect(info.firstInstalled.map(ProcessStamp.timestamp) == "2026-10-21T15:28:38Z")
        #expect(info.lastUpdated.map(ProcessStamp.timestamp) == "2026-10-28T02:32:20Z")
        #expect(info.notifications == true)
        #expect(info.debuggable == false)
    }

    @Test("Android 8.1's dump reads the same fields, with no installer and no notification grant before Android 13")
    func parsesAndroid8() throws {
        let info = try #require(AndroidAppPackage.info(Self.infoReply(Self.android8Dump, zone: "Etc/UTC", sdk: 27), package: Self.package))
        #expect(info.version == "0.9.1")
        #expect(info.build == "3")
        #expect(info.installer == nil)
        #expect(info.firstInstalled.map(ProcessStamp.timestamp) == "2026-10-27T09:00:01Z")
        #expect(info.notifications == nil)
        #expect(info.debuggable == true)
    }

    @Test("without the device's time zone the install times are left out rather than guessed")
    func noZoneNoTimes() throws {
        let info = try #require(AndroidAppPackage.info(Self.infoReply(Self.android16Dump, zone: "", sdk: 36), package: Self.package))
        #expect(info.firstInstalled == nil && info.lastUpdated == nil)
        #expect(info.version == "1.0.0 (beta)")
    }

    @Test("a package header outside the Packages section is not read as the app's")
    func headerBeforePackagesIgnored() throws {
        let dump = "Hidden-ish:\n  Package [\(Self.package)] (1):\n    versionName=9.9.9\n" + Self.android16Dump
        let info = try #require(AndroidAppPackage.info(Self.infoReply(dump, zone: "Etc/UTC", sdk: 36), package: Self.package))
        #expect(info.version == "1.0.0 (beta)")
    }

    @Test("another package's section is never read as this app's")
    func otherPackageIgnored() {
        let dump = Self.android16Dump.replacingOccurrences(of: "Package [\(Self.package)]", with: "Package [com.example.other]")
        #expect(AndroidAppPackage.info(Self.infoReply(dump, zone: "Etc/UTC", sdk: 36), package: Self.package) == nil)
    }

    @Test("app info on a device without the app is app_not_installed")
    func infoNotInstalled() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "Dexopt state:\n\n\(AndroidAppPackage.zoneMarker)\nEtc/UTC\n36\n") }
        let error = await #expect(throws: AndroidError.self) { _ = try await backend.appInfo(Self.package, on: Self.device) }
        #expect(error?.kind == .appNotInstalled)
    }

    @Test("launch starts the launcher activity with the launcher's flags and reports a cold start and its time")
    func launchCold() async throws {
        let (backend, server) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: """
            offsider: stopped
            Starting: Intent { act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] cmp=com.mpalmes.offsider.playground.rn/.MainActivity }
            Status: ok
            LaunchState: COLD
            Activity: com.mpalmes.offsider.playground.rn/.MainActivity
            TotalTime: 412
            WaitTime: 420
            Complete
            """)
        }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch == AppLaunch(app: Self.package, start: .cold, restarted: false, milliseconds: 412, waitMilliseconds: 420, launchState: "COLD"))
        let script = try #require(Self.shellCommands(server).last)
        #expect(script.contains("am start -W -f 0x10200000 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n \"$c\""))
        #expect(script.contains("case \"$c\" in \"$p\"/*)"))
        #expect(!script.contains("am force-stop"))
    }

    @Test("launch of a running app is warm, from LaunchState or, before Android 10, from the process check")
    func launchWarm() async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "offsider: running\nWarning: Activity not started, its current task has been brought to the front\nStatus: ok\nThisTime: 0\nComplete\n")
        }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.start == .warm)
        #expect(AndroidAppPackage.start(launchState: "HOT", wasRunning: false, restarted: false) == .warm)
        #expect(AndroidAppPackage.start(launchState: "UNKNOWN", wasRunning: false, restarted: false) == .cold)
        #expect(AndroidAppPackage.start(launchState: nil, wasRunning: true, restarted: true) == .cold)
    }

    @Test("a new process id after the start is cold, even when Android says WARM and the app read as running before")
    func launchNewProcessIsCold() async throws {
        let (backend, server) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: """
            offsider: running
            offsider: pids-before 4120
            Status: ok
            LaunchState: WARM
            Activity: com.mpalmes.offsider.playground.rn/.MainActivity
            TotalTime: 380
            offsider: pids-after 4388
            Complete
            """)
        }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.start == .cold)
        #expect(launch.launchState == "WARM")
        #expect(launch.pid == 4388)
        let script = try #require(Self.shellCommands(server).last)
        let before = try #require(script.range(of: "offsider: pids-before"))
        let start = try #require(script.range(of: "am start -W"))
        let after = try #require(script.range(of: "offsider: pids-after"))
        #expect(before.upperBound <= start.lowerBound && start.upperBound <= after.lowerBound)
    }

    @Test("the same process id before and after is warm, even when Android says COLD")
    func launchSameProcessIsWarm() async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "offsider: running\noffsider: pids-before 4120\nStatus: ok\nLaunchState: COLD\nTotalTime: 200\noffsider: pids-after 4120\n")
        }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.start == .warm)
        #expect(launch.launchState == "COLD")
    }

    @Test("no process before and one after is cold; no process after leaves Android's launch state to decide")
    func launchPidFallbacks() async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "offsider: stopped\noffsider: pids-before\nStatus: ok\nLaunchState: WARM\noffsider: pids-after 77\n")
        }
        #expect(try await backend.launchApp(Self.package, restart: false, on: Self.device).start == .cold)
        #expect(AndroidAppPackage.start(launchState: "WARM", wasRunning: true, restarted: false, pidsBefore: [12], pidsAfter: []) == .warm)
        #expect(AndroidAppPackage.start(launchState: nil, wasRunning: true, restarted: false, pidsBefore: [12], pidsAfter: []) == .warm)
        #expect(AndroidAppPackage.start(launchState: "WARM", wasRunning: true, restarted: false, pidsBefore: [12], pidsAfter: [12, 40]) == .cold)
    }

    @Test("a link that starts a new process is cold and keeps Android's launch state")
    func openNewProcessIsCold() async throws {
        let (backend, server) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "offsider: running\noffsider: pids-before 900\nStatus: ok\nLaunchState: WARM\noffsider: pids-after 901\n")
        }
        let launch = try await backend.openLink("offsiderplayground://settings", in: Self.package, restart: false, on: Self.device)
        #expect(launch.start == .cold && launch.launchState == "WARM" && launch.pid == 901)
        let script = try #require(Self.shellCommands(server).last)
        #expect(script.contains("offsider: pids-before") && script.contains("offsider: pids-after"))
    }

    @Test("an app already in front reports a warm start and no launch time, as Android starts nothing")
    func launchAlreadyInFront() async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: """
            offsider: running
            Warning: Activity not started, intent has been delivered to currently running top-most instance.
            Status: ok
            LaunchState: UNKNOWN (0)
            TotalTime: 0
            WaitTime: 1
            Complete
            """)
        }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.start == .warm && launch.milliseconds == nil)
    }

    @Test("launch --restart force-stops the app in the same shell call, before it starts")
    func launchRestart() async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\nLaunchState: COLD\nTotalTime: 900\n") }
        let launch = try await backend.launchApp(Self.package, restart: true, on: Self.device)
        #expect(launch.start == .cold && launch.restarted)
        let script = try #require(Self.shellCommands(server).last)
        let stop = try #require(script.range(of: "am force-stop \"$p\""))
        let start = try #require(script.range(of: "am start -W"))
        #expect(stop.lowerBound < start.lowerBound)
    }

    @Test("an app with no launcher activity is refused with a pointer to app open")
    func noLauncher() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: stopped\noffsider: no-launcher\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .noLauncher)
        #expect(error?.message.contains("offsider app open") == true)
    }

    @Test("launch --restart looks for the launcher before it stops the app, so a refusal stops nothing")
    func restartChecksLauncherFirst() async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\noffsider: no-launcher\n") }
        await #expect(throws: AppLifecycleError.self) { _ = try await backend.launchApp(Self.package, restart: true, on: Self.device) }
        let script = try #require(Self.shellCommands(server).last)
        let resolve = try #require(script.range(of: "resolve-activity"))
        let stop = try #require(script.range(of: "am force-stop"))
        #expect(resolve.lowerBound < stop.lowerBound)
        #expect(script.contains("echo 'offsider: no-launcher'; exit 0"))
    }

    @Test("a launch whose am start printed no Status is a failure, not a launch")
    func launchWithoutStatusFails() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: stopped\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .failed)
    }

    @Test("an app that is not installed is app_not_installed, and nothing is started")
    func launchNotInstalled() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: not-installed\n") }
        let error = await #expect(throws: AndroidError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .appNotInstalled)
    }

    @Test("stop says whether the app was running")
    func stop() async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: stopped\noffsider: after 1 \n") }
        #expect(try await backend.terminateApp(Self.package, on: Self.device) == AppStop(app: Self.package, wasRunning: false, stopped: true))
        #expect(try #require(Self.shellCommands(server).last).contains("am force-stop \"$p\""))
    }

    @Test("open sends the link single-quoted, so & ; and ' reach the app whole, and limits the intent to the package")
    func openQuotesLink() async throws {
        let link = "https://example.com/offer?id=7&ref=push;x=it's"
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\nLaunchState: WARM\nTotalTime: 120\n") }
        let launch = try await backend.openLink(link, in: Self.package, restart: false, on: Self.device)
        #expect(launch.start == .warm && launch.milliseconds == 120)
        let script = try #require(Self.shellCommands(server).last)
        #expect(script.contains(#"am start -W -a android.intent.action.VIEW -d 'https://example.com/offer?id=7&ref=push;x=it'\''s' "$p""#))
        #expect(script.contains("p='\(Self.package)'"))
    }

    @Test("a link the app has no screen for is link_not_handled")
    func openUnresolved() async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "offsider: stopped\nStarting: Intent { act=android.intent.action.VIEW dat=https://example.com/... pkg=com.mpalmes.offsider.playground.rn }\nError: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW dat=https://example.com/... flg=0x10000000 pkg=com.mpalmes.offsider.playground.rn }\n")
        }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("https://example.com/a", in: Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .linkNotHandled)
    }

    @Test("a refused scheme never reaches the device")
    func openRefusedScheme() async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\n") }
        await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("intent://x#Intent;component=com.example/.Evil;end", in: Self.package, restart: false, on: Self.device) }
        #expect(Self.shellCommands(server).isEmpty)
    }

    /// `am start -W` on Android 16 for a screen the app does not export, captured from an emulator with a stock app's id changed.
    static let notExportedReply = """
    offsider: running
    Starting: Intent { cmp=com.mpalmes.offsider.playground.rn/.SubScreen }

    Exception occurred while executing 'start':
    java.lang.SecurityException: Permission Denial: starting Intent { flg=0x10000000 xflg=0x4 cmp=com.mpalmes.offsider.playground.rn/.SubScreen } from null (pid=21054, uid=2000) not exported from uid 10214
    \tat com.android.server.wm.ActivityTaskSupervisor.checkStartAnyActivityPermission(ActivityTaskSupervisor.java:1211)
    \tat com.android.server.wm.ActivityStarter.executeRequest(ActivityStarter.java:1231)
    """

    @Test("a link that lands on Android's chooser is link_not_handled, not opened")
    func openChooser() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: stopped\nStarting: Intent { act=android.intent.action.VIEW }\nStatus: ok\nLaunchState: COLD\nActivity: android/com.android.internal.app.ResolverActivity\nTotalTime: 90\nComplete\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("https://example.com/a", in: Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .linkNotHandled)
        #expect(error?.message.contains("chooser") == true)
    }

    @Test("the app's own screen named like the chooser counts as opened, and --restart is not refused for it")
    func ownResolverNamedScreen() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\nActivity: \(Self.package)/.LinkResolverActivity\n") }
        #expect(try await backend.openLink("https://example.com/a", in: Self.package, restart: false, on: Self.device).linkHandled == true)
        let output = try Self.runOpenScript(resolved: "\(Self.package)/.LinkResolverActivity", restart: true)
        #expect(!AndroidAppPackage.hasChooser(output))
        #expect(output.contains("am force-stop") && output.contains("am start"))
    }

    @Test("a link another app took is link_not_handled, naming what took it")
    func openOtherApp() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\nActivity: com.example.other/.Main\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("https://example.com/a", in: Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .linkNotHandled)
        #expect(error?.message.contains("com.example.other/.Main") == true)
    }

    @Test("a link the app's own screen took, or a reply with no Activity line, counts as opened", arguments: ["Activity: \(Self.package)/.MainActivity\n", ""])
    func openOwnScreen(_ activity: String) async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\nStatus: ok\n\(activity)") }
        #expect(try await backend.openLink("https://example.com/a", in: Self.package, restart: false, on: Self.device).linkHandled == true)
    }

    @Test("an am start exception names the refusal and the fix, not an unknown status")
    func exceptionNamesTheCause() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: Self.notExportedReply) }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .failed)
        #expect(error?.message.contains("not exported") == true)
        #expect(error?.message.contains("export it") == true)
        #expect(error?.message.contains("status unknown") == false)
        #expect(AndroidAppPackage.startReply(Self.notExportedReply).error?.hasPrefix("java.lang.SecurityException") == true)
    }

    @Test("Status: timeout says the app may still be starting, not that it did not launch")
    func timeoutMayStillBeStarting() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: stopped\nStatus: timeout\nActivity: \(Self.package)/.MainActivity\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.kind == .failed)
        #expect(error?.message.contains("may still be starting") == true)
        #expect(error?.message.contains("did not launch") == false)
    }

    /// `AndroidAwakeState.screenScript`'s lines, as a start script prints them ahead of `am start`'s reply.
    nonisolated static func screenLines(_ wakefulness: String = "Awake", display: String = "ON", showing: Bool = false) -> String {
        "  mWakefulness=\(wakefulness)\nDisplay Power: state=\(display)\n      showing=\(showing)\n"
    }

    @Test("launch and open say whether the screen could be used, read in the start's own shell call", arguments: [
        (screenLines(), true), (screenLines(showing: true), false),
        (screenLines("Dreaming"), false), (screenLines("Asleep", display: "OFF"), false), (screenLines(display: "OFF"), false), ("", nil),
    ] as [(String, Bool?)])
    func startReadsTheScreen(lines: String, ready: Bool?) async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "\(lines)offsider: stopped\nStatus: ok\nLaunchState: COLD\nTotalTime: 412\n") }
        #expect(try await backend.launchApp(Self.package, restart: true, on: Self.device).screenReady == ready)
        #expect(try await backend.openLink("offsiderplayground://settings", in: Self.package, restart: false, on: Self.device).screenReady == ready)
        let reads = Self.shellCommands(server).filter { $0.contains("dumpsys window policy") }
        #expect(reads.count == 2 && reads.allSatisfy { $0.contains("am start -W") })
    }

    @Test("an app already over the lock screen, such as an alarm, does not make the start read as unlocked", arguments: [true, false])
    func occludedLockScreenIsLocked(restart: Bool) throws {
        let policy = AndroidDisplayPowerTests.windowPolicyDump.replacingOccurrences(of: "showing=false", with: "showing=true").replacingOccurrences(of: "occluded=false", with: "occluded=true")
        let power = AndroidDisplayPowerTests.powerDump.replacingOccurrences(of: "Display Power: state=OFF", with: "Display Power: state=ON")
        let sandbox = try DeviceShellSandbox(dumps: ["power": power, "window": policy])
        let unlocked = try DeviceShellSandbox(dumps: ["power": power, "window": AndroidDisplayPowerTests.windowPolicyDump])
        for script in [
            AndroidAppPackage.launchScript(package: Self.package, restart: restart),
            AndroidAppPackage.openScript(url: "offsiderplayground://settings", package: Self.package, restart: restart),
            "(\(AndroidBackend.devClientScript(url: "exp+playground://expo-development-client/?url=x", package: Self.package)))",
        ] {
            let stubbed = Self.stubs(resolved: "\(Self.package)/.MainActivity") + "\n" + script
            #expect(AndroidAwakeState.screenReady(in: try sandbox.run(stubbed)) == false)
            #expect(AndroidAwakeState.screenReady(in: try unlocked.run(stubbed)) == true)
        }
    }

    @Test("Status: timeout behind a lock screen comes back unfinished, for the command to name the lock or, once it has cleared, the timeout")
    func timeoutBehindALockScreen() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "\(Self.screenLines(showing: true))offsider: running\nStatus: timeout\nActivity: \(Self.package)/.MainActivity\n") }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.screenReady == false)
        #expect(launch.unfinished?.kind == .failed && launch.unfinished?.message.contains("may still be starting") == true)
        let open = try await backend.openLink("offsiderplayground://settings", in: Self.package, restart: true, on: Self.device)
        #expect(open.unfinished?.message.contains("\(Self.package) was stopped first.") == true)
        let (started, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "\(Self.screenLines(showing: true))offsider: stopped\nStatus: ok\n") }
        #expect(try await started.launchApp(Self.package, restart: false, on: Self.device).unfinished == nil)
        let (usable, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "\(Self.screenLines())offsider: stopped\nStatus: timeout\n") }
        await #expect(throws: AppLifecycleError.self) { _ = try await usable.launchApp(Self.package, restart: false, on: Self.device) }
    }

    /// A shell that prints `stdout` and then nothing more, not even an exit status.
    nonisolated static func unanswered(_ stdout: String) -> FakeAdbServer.Reply {
        .bytes(Data("OKAY".utf8) + (stdout.isEmpty ? Data() : FakeAdbServer.packet(1, Data(stdout.utf8))), thenClose: false)
    }

    @Test("a start Android never answers behind a dark or locked screen comes back unfinished, says the app was stopped first, and is sent once", arguments: [
        screenLines(display: "OFF"), screenLines(showing: true),
    ])
    func unansweredBehindTheScreen(lines: String) async throws {
        let (backend, server) = try Self.setUp { _ in Self.unanswered("\(lines)offsider: running\noffsider: pids-before 12\nStarting: Intent { act=android.intent.action.VIEW }\n") }
        for launch in [
            try await backend.launchApp(Self.package, restart: true, on: Self.device),
            try await backend.openLink("offsiderplayground://settings", in: Self.package, restart: true, on: Self.device),
        ] {
            #expect(launch.screenReady == false)
            let message = try #require(launch.unfinished?.message)
            #expect(message.contains("no answer within 30 s") && message.contains("\(Self.package) may still be starting"))
            #expect(message.contains("offsider describe-ui --device \(Self.device.rawValue)"))
            #expect(message.components(separatedBy: "\(Self.package) was stopped first.").count == 2)
        }
        let kept = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(kept.unfinished?.message.contains("stopped first") == false)
        #expect(Self.shellCommands(server).filter { $0.contains("am start -W") }.count == 3)
    }

    @Test("a start Android never answers on a usable or unread screen fails as adb's timeout, saying what may have happened", arguments: [screenLines(), ""])
    func unansweredOnAUsableScreen(lines: String) async throws {
        let (backend, _) = try Self.setUp { _ in Self.unanswered("\(lines)offsider: running\noffsider: pids-before 12\n") }
        let error = await #expect(throws: AndroidError.self) { _ = try await backend.openLink("offsiderplayground://settings", in: Self.package, restart: true, on: Self.device) }
        #expect(error?.kind == .adbCommandFailed)
        #expect(error?.message.contains("\(Self.package) may still be starting") == true && error?.message.contains("\(Self.package) was stopped first.") == true)
    }

    @Test("a start script cut off before it sent the start never says the app may be starting", arguments: ["", "\(screenLines(display: "OFF"))offsider: running\n"])
    func cutBeforeTheStart(output: String) async throws {
        let (backend, _) = try Self.setUp { _ in Self.unanswered(output) }
        let error = await #expect(throws: AndroidError.self) { _ = try await backend.launchApp(Self.package, restart: false, on: Self.device) }
        #expect(error?.message.contains("no answer within 30 s") == true && error?.message.contains("may still be starting") == false)
    }

    @Test("a start Android called ok is a start, though the shell was cut off after it")
    func cutAfterTheStart() async throws {
        let (backend, _) = try Self.setUp { _ in Self.unanswered("\(Self.screenLines())offsider: stopped\noffsider: pids-before\nStatus: ok\nLaunchState: COLD\nTotalTime: 412\n") }
        let launch = try await backend.launchApp(Self.package, restart: false, on: Self.device)
        #expect(launch.unfinished == nil && launch.milliseconds == 412 && launch.start == .cold)
    }

    @Test("the first-unlock read is one round trip that says whether the phone was unlocked since it started up")
    func firstUnlockRead() async throws {
        let (backend, server) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "\(Self.screenLines(showing: true))  CredentialType: PIN\nuser_state=RUNNING_LOCKED\nce_available=false\n") }
        let reading = try await backend.firstUnlockState(on: Self.device)
        #expect(reading.userUnlocked == false && reading.credential == "pin" && reading.lockScreen == .secure)
        #expect(Self.shellCommands(server).filter { $0.contains("get-started-user-state") && $0.contains("dumpsys lock_settings") }.count == 1)
    }

    @Test("the screen is read before am start in every start script, so the app's own start time never holds it", arguments: [true, false])
    func screenReadBeforeStart(restart: Bool) throws {
        let sandbox = try DeviceShellSandbox(dumps: ["power": AndroidDisplayPowerTests.powerDump, "window": AndroidDisplayPowerTests.windowPolicyDump])
        let stubs = Self.stubs(resolved: "\(Self.package)/.MainActivity")
        for script in [
            AndroidAppPackage.launchScript(package: Self.package, restart: restart),
            AndroidAppPackage.openScript(url: "offsiderplayground://settings", package: Self.package, restart: restart),
        ] {
            let output = try sandbox.run(stubs + "\n" + script)
            let start = try #require(output.range(of: "am start"))
            #expect(AndroidAwakeState.screenReady(in: String(output[..<start.lowerBound])) == false)
        }
    }

    @Test("a dev client link reads the screen in its own call and keeps am start's exit status")
    func devClientLinkReadsTheScreen() throws {
        let sandbox = try DeviceShellSandbox(dumps: ["power": AndroidDisplayPowerTests.powerDump, "window": AndroidDisplayPowerTests.windowPolicyDump])
        let script = AndroidBackend.devClientScript(url: "exp+playground://expo-development-client/?url=x", package: Self.package)
        let output = try sandbox.run("am() { echo \"am $1\"; return 3; }\n(\(script))\necho status=$?")
        #expect(output.contains("am start"))
        #expect(output.contains("status=3"))
        #expect(AndroidAwakeState.screenReady(in: output) == false)
    }

    static func stubs(resolved: String) -> String {
        """
        pm() { echo package:/data/app/base.apk; }
        pidof() { echo 1234; }
        cmd() { echo "\(resolved)"; }
        am() { echo "am $1"; }
        """
    }

    /// Runs the device script under /bin/sh with `resolve-activity` answering `resolved`, and logs each `am` call.
    static func runOpenScript(resolved: String, restart: Bool) throws -> String {
        let stubs = stubs(resolved: resolved)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", stubs + "\n" + AndroidAppPackage.openScript(url: "offsider-nowhere://x", package: Self.package, restart: restart)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test("open --restart of a link Android would refuse or send to a chooser stops nothing", arguments: ["No activity found", "android/com.android.internal.app.ResolverActivity"])
    func restartChecksTheLinkFirst(_ resolved: String) throws {
        let output = try Self.runOpenScript(resolved: resolved, restart: true)
        #expect(!output.contains("am force-stop"))
        #expect(!output.contains("am start"))
        #expect(AndroidAppPackage.hasNoActivity(output) || AndroidAppPackage.hasChooser(output))
    }

    @Test("open --restart of a link the app takes stops the app, then opens it")
    func restartStopsThenOpens() throws {
        let output = try Self.runOpenScript(resolved: "\(Self.package)/.MainActivity", restart: true)
        let stop = try #require(output.range(of: "am force-stop"))
        let start = try #require(output.range(of: "am start"))
        #expect(stop.lowerBound < start.lowerBound)
    }

    @Test("open without --restart asks Android nothing first, so it costs no extra call")
    func openWithoutRestartSkipsTheCheck() {
        #expect(!AndroidAppPackage.openScript(url: "a://b", package: Self.package, restart: false).contains("resolve-activity"))
    }

    @Test("open --restart refused before the stop maps to link_not_handled, with no word of a stop")
    func restartRefusedBeforeStop() async throws {
        let (backend, _) = try Self.setUp { _ in FakeAdbServer.shell(stdout: "offsider: running\noffsider: no-activity\n") }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("offsider-nowhere://x", in: Self.package, restart: true, on: Self.device) }
        #expect(error?.kind == .linkNotHandled)
        #expect(error?.message.contains("stopped first") == false)
    }

    @Test("a refusal after --restart stopped a running app says it was stopped, and only then", arguments: [("offsider: running", true), ("offsider: stopped", false)])
    func restartSaysItStopped(state: String, says: Bool) async throws {
        let (backend, _) = try Self.setUp { _ in
            FakeAdbServer.shell(stdout: "\(state)\nError: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW }\n")
        }
        let error = await #expect(throws: AppLifecycleError.self) { _ = try await backend.openLink("offsider-nowhere://x", in: Self.package, restart: true, on: Self.device) }
        #expect(error?.kind == .linkNotHandled)
        #expect(error?.message.contains("\(Self.package) was stopped first.") == says)
    }
}
