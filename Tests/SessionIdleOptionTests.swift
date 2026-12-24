import Foundation
import OffsiderCore
import Testing
@testable import Offsider
@testable import OffsiderAndroid
@testable import OffsiderIOSDevice

@Suite("--session-idle", .serialized)
@MainActor
struct SessionIdleOptionTests {
    @Test("it sets exactly the idle variables the three brokers read")
    func namesEveryBrokerVariable() {
        #expect(Set(SessionIdleOption.variables) == [
            SimulatorSessionSettings.idleVariable, HelperBrokerSettings.idleVariable, DeviceSessionManager.idleVariable,
        ])
    }

    @Test("a whole number from 1 to 3600 is taken, anything else refused", arguments: [
        ("1", 1), ("600", 600), (" 3600 ", 3600), ("0", nil), ("3601", nil), ("-5", nil), ("1.5", nil), ("soon", nil), ("", nil),
    ] as [(String, Int?)])
    func range(value: String, seconds: Int?) {
        #expect(SessionIdleOption.seconds(value) == seconds)
    }

    @Test("a phone in personal use is held to its broker's own default, so there a setting only shortens; a test device takes an hour")
    func personalLimitsAreTheDefaults() {
        #expect(SessionIdleOption.limit(.ios, testDevice: false) == DeviceSessionServer.defaultIdleSeconds)
        #expect(SessionIdleOption.limit(.ios, testDevice: false) == RunnerSessionManager.defaultIdleSeconds)
        #expect(SessionIdleOption.limit(.android, testDevice: false) == HelperBrokerSettings.defaultIdleSeconds)
        #expect(DevicePlatform.allCases.allSatisfy { SessionIdleOption.limit($0, testDevice: true) == 3600 })
    }

    @Test("every idle variable in the sources is the simulator's or one held to the limit on a phone in personal use")
    func everyIdleVariableIsHeld() throws {
        // The runner app's own setting is what the command hands it, already held to the limit.
        let lines = try #require(SourceLines.all).filter { $0.text.contains("IDLE") && !$0.isComment && !$0.file.hasPrefix("Offsider/Resources/runner/") }
        let named = lines.flatMap { line in
            line.text.matches(of: #/"(OFFSIDER_[A-Z_]*IDLE[A-Z_]*)"/#).map { String($0.1) }
        }
        let held = DevicePlatform.allCases.flatMap { SessionIdleOption.deviceVariables($0, environment: ["OFFSIDER_ANDROID_SESSION": "on"]) }
        #expect(Set(held) == [HelperBrokerSettings.idleVariable, DeviceSessionManager.idleVariable, RunnerSessionManager.idleVariable])
        #expect(Set(named) == Set(held).union([SimulatorSessionSettings.idleVariable]))
    }

    static func allowance(_ platform: DevicePlatform, testDevice: Bool) -> DeviceAllowance {
        let key = platform == .ios ? "00008130-0000000000000ABC" : AuditHookTests.phone().key
        return DeviceAllowance(platform: platform, key: key, name: "Test Phone", added: PolicyFixtures.added, expires: nil, apps: [AuditHookTests.pin], testDevice: testDevice)
    }

    /// Gates `allowance` as routing does, with `--session-idle seconds` on the command line `arguments`; returns the refusal, if any, and the audit lines it left.
    static func gate(_ allowance: DeviceAllowance, seconds: Int?, arguments: [String] = ["wake"]) async throws -> (refusal: CLIError?, lines: [[String: Any]]) {
        var refusal: CLIError?
        let gate = AuditHookTests.gate([allowance])
        let lines = try await AuditHookTests.recorded(gate: gate) { scope, _ in
            do {
                _ = try DeviceRouter.$sessionIdle.withValue({ seconds }) {
                    try Unattended.$arguments.withValue({ arguments }) {
                        try DeviceRouter.requireAllowed(platform: allowance.platform, key: allowance.key, rawID: allowance.key, gate: gate, scope: scope)
                    }
                }
            } catch let error as CLIError {
                refusal = error
                await #expect(throws: CLIError.self) { try await scope.run { throw error } }
            }
        }
        return (refusal, lines)
    }

    @Test("past its default on a phone in personal use is refused before anything is sent, naming the limit", arguments: [
        (DevicePlatform.ios, 301, 300), (.ios, 3600, 300), (.android, 61, 60), (.android, 3600, 60),
    ] as [(DevicePlatform, Int, Int)])
    func personalPhoneRefused(platform: DevicePlatform, seconds: Int, limit: Int) async throws {
        let allowance = Self.allowance(platform, testDevice: false)
        let arguments = ["wake", "--session-idle", String(seconds), "--device", allowance.key]
        let (refusal, lines) = try await Self.gate(allowance, seconds: seconds, arguments: arguments)
        #expect(refusal?.reason == .usage)
        #expect(refusal?.reason.exitCode.rawValue == 64)
        #expect(refusal?.errorDescription?.contains("--session-idle may be at most \(limit) seconds on it") == true)
        #expect(refusal?.errorDescription?.hasSuffix("Nothing was sent.") == true)
        #expect(refusal?.hint == "offsider wake --session-idle \(limit) --device \(allowance.key)")
        #expect(lines.count == 1 && lines[0]["outcome"] as? String == "refused" && lines[0]["refusal"] as? String == "personal_phone")
    }

    @Test("the refusal's hint is the whole command to run, wherever the option stands, or nothing when the command types text or hides a selector", arguments: [
        (["--session-idle=900", "describe-ui", "--device", "x"], "offsider '--session-idle=60' describe-ui --device x"),
        (["app", "launch", "--app", "com.example.app", "--session-idle", "900"], "offsider app launch --app com.example.app --session-idle 60"),
        (["type", "a word", "--session-idle", "900"], nil),
        (["--session-idle", "900", "type", "a word"], nil),
        (["screenshot", "--mask-text", "jane@example.com", "--session-idle", "900"], nil),
    ] as [([String], String?)])
    func refusalHint(arguments: [String], hint: String?) async throws {
        let refusal = try #require(try await Self.gate(Self.allowance(.android, testDevice: false), seconds: 900, arguments: arguments).refusal)
        #expect(refusal.hint == hint)
        #expect(refusal.errorDescription?.contains("at most 60 seconds") == true)
    }

    @Test("a phone in personal use takes the option up to its default, and with no option is not checked", arguments: [
        (DevicePlatform.ios, 300), (.ios, 30), (.android, 60), (.android, 1),
    ] as [(DevicePlatform, Int)])
    func personalPhoneShorter(platform: DevicePlatform, seconds: Int) async throws {
        #expect(try await Self.gate(Self.allowance(platform, testDevice: false), seconds: seconds).refusal == nil)
        #expect(try await Self.gate(Self.allowance(platform, testDevice: false), seconds: nil).refusal == nil)
    }

    @Test("an added test device takes up to an hour", arguments: [DevicePlatform.ios, .android])
    func testDeviceTakesAnHour(platform: DevicePlatform) async throws {
        #expect(try await Self.gate(Self.allowance(platform, testDevice: true), seconds: 3600).refusal == nil)
    }

    @Test("a simulator takes up to an hour, as does a command with no device")
    func virtualDevicesTakeAnHour() async throws {
        let route = try await DeviceRouter.$sessionIdle.withValue({ 3600 }) {
            try await DeviceRouter.route("00000000-0000-0000-0000-000000000001", logger: OffsiderLogger(), scope: CommandScope())
        }
        #expect(route.allowance == nil)
        let result = try await TestHelpers.runOffsiderCommandSeparated("--session-idle 3600 guide")
        #expect(result.exitCode == 0)
    }

    @Test("the option wins over each variable, and every broker reads the option's value")
    func winsOverTheVariables() throws {
        let saved = SessionIdleOption.variables.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        defer {
            for (name, value) in saved {
                if let value { setenv(name, value, 1) } else { unsetenv(name) }
            }
        }
        for name in SessionIdleOption.variables { setenv(name, "45", 1) }
        let options = try GlobalOptions.parse(["--session-idle", "900"])
        var chosen: Int?
        options.apply(choosing: { chosen = $0 })
        #expect(chosen == 900)
        let environment = ProcessInfo.processInfo.environment
        #expect(SimulatorSessionSettings.idleSeconds(environment) == 900)
        #expect(HelperBrokerSettings.idleSeconds(environment) == 900)
        #expect(DeviceSessionServer.idleSeconds(environment) == 900)
        #expect(ChildEnvironment.make(.offsiderBroker, from: environment)[SimulatorSessionSettings.idleVariable] == "900")
        #expect(ChildEnvironment.make(.androidBroker, from: environment)[HelperBrokerSettings.idleVariable] == "900")

        for name in SessionIdleOption.variables { setenv(name, "45", 1) }
        try GlobalOptions.parse([]).apply(choosing: { chosen = $0 })
        #expect(chosen == nil)
        #expect(SimulatorSessionSettings.idleSeconds(ProcessInfo.processInfo.environment) == 45)
    }
}

@Suite("Idle variables on a phone in personal use")
@MainActor
struct SessionIdleLimitTests {
    static let longIOS = ["OFFSIDER_IOS_SESSION_IDLE": "3600", "OFFSIDER_IOS_RUNNER_IDLE": "900"]
    static let longAndroid = ["OFFSIDER_ANDROID_SESSION": "on", "OFFSIDER_ANDROID_SESSION_IDLE": "3600"]

    static func policy(_ entries: [DeviceAllowance]) -> PhysicalDevicePolicy {
        PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: entries))
    }

    @Test("an iPhone broker is held to 300 s in personal use, keeps a shorter setting, and takes up to an hour on a test device", arguments: [
        ("3600", false, 300), ("301", false, 300), ("45", false, 45), (nil, false, 300), ("3600", true, 3600), ("9999", true, 3600), (nil, true, 300),
    ] as [(String?, Bool, Int)])
    func iOSBroker(value: String?, testDevice: Bool, seconds: Int) {
        let allowance = SessionIdleOptionTests.allowance(.ios, testDevice: testDevice)
        let environment = value.map { [DeviceSessionManager.idleVariable: $0] } ?? [:]
        #expect(DeviceSessionServe.idleSeconds(for: allowance, policy: Self.policy([allowance]), environment: environment) == seconds)
    }

    @Test("an Android phone's warm helper is held to 60 s in personal use and with no policy to vouch for it, and takes up to an hour on a test device and an emulator", arguments: [
        ("3600", false, 60), ("45", false, 45), ("3600", nil, 60), ("3600", true, 3600),
    ] as [(String, Bool?, Int)])
    func androidHelper(value: String, testDevice: Bool?, seconds: Int) {
        let environment = ["OFFSIDER_ANDROID_SESSION": "on", HelperBrokerSettings.idleVariable: value]
        let backend = AndroidBackend(host: AndroidTestHost.make(environment: environment), log: { _, _ in })
        if let testDevice {
            let allowance = SessionIdleOptionTests.allowance(.android, testDevice: testDevice)
            backend.appScopes[allowance.key] = DeviceRouter.appScope(for: allowance, policy: Self.policy([allowance]), profilePackage: { nil })
        }
        #expect(backend.warmIdleSeconds(PolicyFixtures.serial) == seconds)
        #expect(backend.warmIdleSeconds("emulator-5554") == Int(value))
    }

    /// What `noteRoute` says on stderr for `allowance` under `environment`, to a person or to an agent that has or has not read it.
    static func said(_ allowance: DeviceAllowance, environment: [String: String], person: Bool = false, seen: Bool = false) -> [String] {
        let (shown, console) = person ? DevicePersonOutputTests.person() : DevicePersonOutputTests.agent()
        BannerOnce.$firstTime.withValue({ _ in !seen }) {
            Console.$current.withValue(console) {
                DevicePolicyGate.$current.withValue(AuditHookTests.gate([allowance])) {
                    let scope = CommandScope()
                    scope.idleEnvironment = { environment }
                    scope.noteRoute(AuditHookTests.route(allowance))
                    scope.noteRoute(AuditHookTests.route(allowance))
                }
            }
        }
        #expect(shown.out.isEmpty)
        return shown.err.split(separator: "\n").map(String.init).filter { $0.contains("seconds") }
    }

    @Test("a longer variable is said once per command to an agent, naming each variable, the limit and the phone, and not again in a session that has read it")
    func noteForAnAgent() throws {
        let iPhone = SessionIdleOptionTests.allowance(.ios, testDevice: false)
        let said = Self.said(iPhone, environment: Self.longIOS)
        #expect(said.count == 1)
        #expect(said.first?.contains("OFFSIDER_IOS_SESSION_IDLE=3600 and OFFSIDER_IOS_RUNNER_IDLE=900 are held to 300 seconds on \(iPhone.key)") == true)
        #expect(Self.said(iPhone, environment: Self.longIOS, seen: true).isEmpty)
        let android = Self.said(SessionIdleOptionTests.allowance(.android, testDevice: false), environment: Self.longAndroid)
        #expect(android.count == 1 && android.first?.contains("OFFSIDER_ANDROID_SESSION_IDLE=3600 is held to 60 seconds on \(PolicyFixtures.serial)") == true)
    }

    @Test("a person reads it in a few words, on every command")
    func noteForAPerson() {
        let said = Self.said(SessionIdleOptionTests.allowance(.ios, testDevice: false), environment: Self.longIOS, person: true, seen: true)
        #expect(said.count == 1 && said.first?.contains("Warm sessions here end after 300 seconds") == true)
    }

    @Test("nothing is said on a test device, for a setting within the limit, or for a phone whose helper is not kept warm")
    func noNoteWithoutACap() {
        #expect(Self.said(SessionIdleOptionTests.allowance(.ios, testDevice: true), environment: Self.longIOS).isEmpty)
        #expect(Self.said(SessionIdleOptionTests.allowance(.android, testDevice: true), environment: Self.longAndroid).isEmpty)
        let iPhone = SessionIdleOptionTests.allowance(.ios, testDevice: false), phone = SessionIdleOptionTests.allowance(.android, testDevice: false)
        #expect(Self.said(iPhone, environment: ["OFFSIDER_IOS_SESSION_IDLE": "300", "OFFSIDER_IOS_RUNNER_IDLE": "20", "OFFSIDER_ANDROID_SESSION_IDLE": "3600"]).isEmpty)
        #expect(Self.said(phone, environment: ["OFFSIDER_ANDROID_SESSION_IDLE": "3600"]).isEmpty)
    }

    /// Watches a session of `idleSeconds` while the allow-list changes from `before` to `after` at the second check; returns the checks made and whether it stopped.
    static func watch(_ platform: DevicePlatform, idleSeconds: Int, before: DeviceAllowance, after: DeviceAllowance?) async -> (checks: Int, stops: Int) {
        let list = PolicyScript(first: policy([before]), then: policy(after.map { [$0] } ?? []))
        var stops = 0
        let task = Task { @MainActor in
            await SessionIdleWatch.run(
                platform: platform, key: before.key, idleSeconds: idleSeconds, gate: DevicePolicyGate(policy: { list.read() }, now: { PolicyFixtures.now }),
                sleep: { interval in
                    #expect(interval == .seconds(30))
                    if list.reads >= 4 { withUnsafeCurrentTask { $0?.cancel() } }
                }, stop: { stops += 1 }
            )
        }
        await task.value
        return (list.reads, stops)
    }

    @Test("a session longer than a phone in personal use takes ends at the first check after its device stops being a test device", arguments: DevicePlatform.allCases)
    func watchStopsALongSession(platform: DevicePlatform) async {
        let whole = SessionIdleOptionTests.allowance(platform, testDevice: true), personal = SessionIdleOptionTests.allowance(platform, testDevice: false)
        let ended = await Self.watch(platform, idleSeconds: 3600, before: whole, after: personal)
        #expect(ended.checks == 2 && ended.stops == 1)
        let kept = await Self.watch(platform, idleSeconds: 3600, before: whole, after: whole)
        #expect(kept.checks == 4 && kept.stops == 0)
        let short = await Self.watch(platform, idleSeconds: SessionIdleOption.limit(platform, testDevice: false), before: whole, after: personal)
        #expect(short.checks == 0 && short.stops == 0)
        let removed = await Self.watch(platform, idleSeconds: 3600, before: whole, after: nil)
        #expect(removed.stops == 0)
    }
}

/// A policy that changes after its first read, counting reads from any thread.
private final class PolicyScript: @unchecked Sendable {
    private let lock = NSLock()
    private let first: PhysicalDevicePolicy
    private let then: PhysicalDevicePolicy
    private var count = 0

    init(first: PhysicalDevicePolicy, then: PhysicalDevicePolicy) {
        self.first = first
        self.then = then
    }

    var reads: Int { lock.withLock { count } }

    func read() -> PhysicalDevicePolicy {
        lock.withLock {
            count += 1
            return count == 1 ? first : then
        }
    }
}
