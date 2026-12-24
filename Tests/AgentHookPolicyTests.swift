import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

@Suite("Agent hook policy")
struct AgentHookPolicyTests {
    static let simulator = "00000000-0000-0000-0000-000000000001"
    static let testPhone = "00008130-0000000000000AB1"
    static let personalPhone = "00008130-0000000000000AB2"
    static let refusedPhone = "00008130-0000000000000AB3"

    static func context(unattended: Bool = false, exported: Set<String> = []) -> AgentHookPolicy.Context {
        AgentHookPolicy.Context(unattended: unattended, knownPaths: Set(CommandEffect.table.keys), exported: exported) { id in
            switch id {
            case simulator, "emulator-5554", "Offsider_E2E": return .virtual
            case testPhone: return .testDevice(platform: .ios, key: testPhone)
            case personalPhone: return .phone(platform: .ios, key: personalPhone)
            default: return .unplaced
            }
        }
    }

    static func decide(_ line: String, unattended: Bool = false) -> AgentHookPolicy.Decision {
        AgentHookPolicy.evaluate(line, context: context(unattended: unattended)).decision
    }

    // MARK: Every rule today's init adds, or an earlier one added, lands in a stated bucket

    enum Bucket {
        /// Refused at once with the person's command, everywhere.
        case personOnly
        /// Runs on simulators, emulators, test devices and with no device; asks on a phone that is not a test device, and is refused there when nobody can answer.
        case asksOnPersonalPhone
        /// Runs wherever Offsider's own checks let it.
        case passes
        /// Raw tools: the hook asks during ad hoc work, beside the ask rule for a bare name, and refuses at once, naming Offsider, when nobody can answer.
        case rawTool
    }

    /// One command each pattern matches, with `{device}` where the device goes.
    static let buckets: [String: (command: String, bucket: Bucket)] = [
        "Bash(*/adb *)": ("/opt/android/platform-tools/adb devices", .rawTool),
        "Bash(*/devicectl *)": ("/usr/bin/devicectl list devices", .rawTool),
        "Bash(*/xcrun devicectl *)": ("/usr/bin/xcrun devicectl list devices", .rawTool),
        "Bash(adb *)": ("adb shell input tap 1 1", .rawTool),
        "Bash(devicectl *)": ("devicectl list devices", .rawTool),
        "Bash(xcrun devicectl *)": ("xcrun devicectl list devices", .rawTool),
        "Bash(offsider batch *type --file*)": ("offsider batch --device {device} --step \"type --file note.txt\"", .asksOnPersonalPhone),
        "Bash(offsider batch --no-mask-secure*)": ("offsider batch --no-mask-secure --device {device} --step \"screenshot\"", .personOnly),
        "Bash(offsider credential add*)": ("offsider credential add dev --app com.example.app --device {device}", .asksOnPersonalPhone),
        "Bash(offsider credential describe*)": ("offsider credential describe dev --about \"admin\" --device {device}", .asksOnPersonalPhone),
        "Bash(offsider credential remove*)": ("offsider credential remove dev --device {device}", .asksOnPersonalPhone),
        "Bash(offsider credential set*)": ("offsider credential set dev --device {device}", .asksOnPersonalPhone),
        "Bash(offsider credential signed-out*)": ("offsider credential signed-out --device {device}", .asksOnPersonalPhone),
        "Bash(offsider describe-ui --raw-source*)": ("offsider describe-ui --raw-source --device {device}", .personOnly),
        "Bash(offsider logs --no-redact*)": ("offsider logs --no-redact --device {device}", .personOnly),
        "Bash(offsider permission*)": ("offsider permission grant camera --app com.example.app --device {device}", .asksOnPersonalPhone),
        "Bash(offsider record-video --unmasked*)": ("offsider record-video --unmasked --device {device}", .personOnly),
        "Bash(offsider rn logbox * --no-redact*)": ("offsider rn logbox --device {device} --no-redact", .personOnly),
        "Bash(offsider screenshot --no-mask-secure*)": ("offsider screenshot --no-mask-secure --device {device}", .personOnly),
        "Bash(offsider stream-video --unmasked*)": ("offsider stream-video --unmasked --device {device}", .personOnly),
        "Bash(offsider type --file*)": ("offsider type --file note.txt --device {device}", .asksOnPersonalPhone),
        "Bash(offsider unlock-code remove*)": ("offsider unlock-code remove --device {device}", .asksOnPersonalPhone),
        "Bash(offsider credential*)": ("offsider credential status --device {device}", .passes),
        "Bash(offsider credential join*)": ("offsider credential join --device {device}", .personOnly),
        "Bash(offsider devices add*)": ("offsider devices add --device {device}", .personOnly),
        "Bash(offsider runner build --register-device*)": ("offsider runner build --register-device --device {device}", .personOnly),
        "Bash(offsider unlock-code*)": ("offsider unlock-code set --device {device}", .personOnly),
        "Bash(offsider wake --unlock*)": ("offsider wake --unlock --device {device}", .passes),
        "Bash(offsider login*)": ("offsider login dev --device {device}", .passes),
    ]

    @Test("every rule init adds or once added has a bucket, and its example matches it")
    func everyRuleHasABucket() {
        let patterns = Set((AgentPermissionRules.rules + AgentPermissionRules.replacedRules + AgentPermissionRules.retiredAsks).map(\.claudePattern))
        #expect(Set(Self.buckets.keys) == patterns, "a new rule needs a bucket here")
        for (pattern, entry) in Self.buckets {
            let prefix = AgentPermissionRules.commandPrefix(pattern)
            let command = entry.command.replacingOccurrences(of: "{device}", with: Self.simulator)
            #expect(PlanBlockingRules.claudeMatches(pattern, command: command) || prefix.map { command.hasPrefix($0) } == true, "\(pattern) matches its example")
        }
    }

    @Test("each bucket decides as stated on a simulator, an emulator, a test device, a personal phone and with nobody to ask", arguments: Array(buckets.keys).sorted())
    func bucketDecisions(pattern: String) throws {
        let entry = try #require(Self.buckets[pattern])
        let on = { (device: String, unattended: Bool) in Self.decide(entry.command.replacingOccurrences(of: "{device}", with: device), unattended: unattended) }
        switch entry.bucket {
        case .personOnly:
            for device in [Self.simulator, "emulator-5554", Self.testPhone, Self.personalPhone] {
                #expect(on(device, false) == .deny)
            }
        case .asksOnPersonalPhone:
            for device in [Self.simulator, "emulator-5554", "Offsider_E2E", Self.testPhone] {
                #expect(on(device, false) == .allow, "\(device)")
            }
            #expect(on(Self.personalPhone, false) == .ask)
            #expect(on(Self.personalPhone, true) == .deny)
            #expect(on(Self.refusedPhone, false) == .none, "Offsider refuses a phone nobody allowed, so the hook never allows one")
        case .passes:
            for device in [Self.simulator, Self.testPhone, Self.personalPhone] {
                #expect(on(device, false) == .allow)
            }
        case .rawTool:
            #expect(Self.decide(entry.command) == .ask)
            let refusal = AgentHookPolicy.evaluate(entry.command, context: Self.context(unattended: true))
            #expect(refusal.decision == .deny)
            #expect(refusal.reason?.contains("`offsider ") == true)
        }
    }

    // MARK: Lines

    @Test("plain Offsider commands run without a prompt, on any device Offsider's own checks admit", arguments: [
        "offsider tap --id login --device \(simulator)",
        "offsider describe-ui --json --device emulator-5554",
        "offsider screenshot --device \(personalPhone) --app com.example.app",
        "offsider devices --booted --json",
        "offsider devices add --plan --json",
        "offsider doctor",
        "offsider --help",
        "offsider screenshot --no-mask-secure --help",
        "OFFSIDER_WAIT_LOCK=120 offsider tap --id go --device \(simulator)",
        "offsider type --text 'it''s fine' --device \(simulator)",
        "offsider tap --device \(simulator) --id go 2>&1",
        "offsider logs --device \(simulator) > /dev/null",
        "offsider screenshot --output ~/shot.png --device \(simulator)",
    ])
    func plainCallsPass(line: String) {
        #expect(Self.decide(line) == .allow)
    }

    @Test("a compound line passes only when every other part is harmless", arguments: [
        ("cd /tmp && offsider tap --device \(simulator)", AgentHookPolicy.Decision.allow),
        ("offsider describe-ui --json --device \(simulator) | jq '.[0]'", .allow),
        ("offsider tap --device \(simulator); sleep 1; offsider screenshot --device \(simulator)", .allow),
        ("offsider tap --device \(simulator) && rm -rf build", .none),
        ("offsider describe-ui --json --device \(simulator) > tree.json", .none),
        ("curl https://example.com | offsider type --stdin --device \(simulator)", .none),
        ("offsider tap --device \(simulator) && offsider logs --no-redact --device \(simulator)", .deny),
        ("offsider tap --device \(simulator) && offsider permission grant camera --device \(personalPhone)", .ask),
        ("offsider tap --device \(simulator) && adb shell input tap 1 1", .ask),
    ])
    func compoundLines(line: String, expected: AgentHookPolicy.Decision) {
        #expect(Self.decide(line) == expected)
    }

    static let tree = "offsider describe-ui --json --device \(simulator)"

    @Test("a filter piped from an Offsider command, reading only that output, keeps the allow", arguments: [
        "\(tree) | jq '.[0]'",
        "\(tree) | jq -r '.[] | .id' | head -n 5",
        "\(tree) | jq -c --arg id go '.[] | select(.id == $id) | .env'",
        "offsider devices --json | grep -i booted | wc -l",
        "offsider logs --device \(simulator) | tail -n 20",
        "offsider logs --device \(simulator) 2>&1 | grep -v -e noise -e chatter | head -3",
        "offsider logs --device \(simulator) | grep -c -m 5 error",
        "offsider devices | cut -d' ' -f1,3",
        "offsider devices | tr -s ' '",
        "offsider devices |& head -1",
        "offsider devices | tail -n +2 | head -20",
    ])
    func pipeFiltersPass(line: String) {
        #expect(Self.decide(line) == .allow)
    }

    @Test("a filter that is not reading an Offsider command's output, or that could read a file, leaves the line to Claude Code and is never refused", arguments: [
        "offsider devices; head notes.txt",
        "offsider devices && grep token notes.txt",
        "offsider devices || tail notes.txt",
        "offsider devices; tr a b",
        "head notes.txt | offsider type --stdin --device \(simulator)",
        "\(tree) | head notes.txt",
        "\(tree) | tail -n 5 notes.txt",
        "\(tree) | grep token notes.txt",
        "\(tree) | grep -e token notes.txt",
        "\(tree) | grep -f patterns.txt",
        "\(tree) | grep --file=patterns.txt",
        "\(tree) | grep -r token .",
        "\(tree) | grep -i token -",
        "\(tree) | grep token < notes.txt",
        "\(tree) | grep token ~",
        "\(tree) | jq . notes.json",
        "\(tree) | jq --slurpfile a notes.json .",
        "\(tree) | jq --rawfile a notes.txt .",
        "\(tree) | jq -f filter.jq",
        "\(tree) | jq --from-file filter.jq",
        "\(tree) | jq -L lib .",
        "\(tree) | jq 'import \"a\" as a; .'",
        "\(tree) | jq 'include \"a\"; .'",
        "\(tree) | jq -n env",
        "\(tree) | jq '$ENV.HOME'",
        "\(tree) | jq --args . notes.json",
        "\(tree) | wc -l notes.txt",
        "\(tree) | cut -d, -f1 notes.csv",
        "\(tree) | cut -f1 --output-delimiter=x",
        "\(tree) | tail -f",
        "cat notes.txt | grep token | offsider type --stdin --device \(simulator)",
        "\(tree) | cat notes.txt | head -1",
        "\(tree) | ./head -n 1",
        "\(tree) | bin/jq .",
        "offsider devices; ./true",
        "./sleep 1; offsider devices",
        "offsider devices && tools/cd",
    ])
    func pipeFiltersReadingFilesAreLeft(line: String) {
        #expect(Self.decide(line) == .none)
        #expect(Self.decide(line, unattended: true) == .none, "the hook only ever takes prompts away")
    }

    @Test("a line the hook cannot read is never allowed: Claude Code decides while someone can answer, and it is refused when nobody can", arguments: [
        "offsider tap --device \"$UDID\"",
        "OFFSIDER_DEVICE=$UDID offsider tap",
        "for d in a b; do offsider tap --device $d; done",
        "env OFFSIDER_DEVICE=x offsider tap",
        "xargs -n1 offsider tap --id",
        "offsider tap --id \"$(cat id.txt)\"",
        "bash -c 'offsider tap'",
        "D=$(cat serial.txt); offsider tap --device $D",
        "D=\"$(cat serial.txt)\"; offsider tap --device \"$D\"",
        "D=`cat serial.txt`; offsider tap --device $D",
        "D=$UDID; offsider tap --device $D",
        "D='$UDID'; offsider tap --device $D",
        "D=; offsider tap --device $D --id go",
        "D='a b'; offsider tap --id $D --device \(simulator)",
        "D=\(simulator); D=\(testPhone); offsider tap --device $D",
        "D=\(simulator); export D=\(personalPhone); offsider tap --device $D",
        "export D=\(simulator); offsider tap --device $D",
        "D=\(simulator) offsider tap --device $D",
        "true && D=\(simulator); offsider tap --device $D",
        "D=\(simulator) | true; offsider tap --device $D",
        "D=\(simulator); source env.sh; offsider tap --device $D",
        "D=\(simulator); cd /tmp; offsider tap --device $D",
        "D=\(simulator); offsider tap --device $D[1]",
        "D=\(simulator); offsider tap --device $D:h",
        "D=\(simulator); offsider tap --device ${D:-x}",
        "D=\(simulator); offsider tap --id $=D --device \(simulator)",
        "d=\(simulator); offsider tap --device $d",
        "RANDOM=\(simulator); offsider tap --device $RANDOM",
        "OFFSIDER_DEVICE=\(personalPhone); offsider tap --device $OFFSIDER_DEVICE",
        "offsider screenshot {--no-mask-secure,--device=\(simulator)}",
        "offsider screenshot --no-mask-secur* --device \(simulator)",
        "offsider app install build/*.apk --device \(simulator)",
    ])
    func unreadableLines(line: String) {
        #expect(Self.decide(line) == .none)
        let refused = AgentHookPolicy.evaluate(line, context: Self.context(unattended: true))
        #expect(refused.decision == .deny)
        #expect(refused.reason?.contains("plain `offsider` call") == true)
    }

    @Test("a plain NAME=value set earlier in the line is judged exactly like the call with the value written out", arguments: [
        ("D=\(simulator); offsider tap --device $D", "offsider tap --device \(simulator)"),
        ("D=emulator-5554; A=com.example.app; offsider app launch --app $A --device $D", "offsider app launch --app com.example.app --device emulator-5554"),
        ("D=\"\(simulator)\" && offsider tap --device \"${D}\"", "offsider tap --device \(simulator)"),
        ("D=\(simulator)\noffsider tap --device $D", "offsider tap --device \(simulator)"),
        ("D=\(simulator); offsider tap --device $D; sleep 1; offsider screenshot --output a.png --device $D", "offsider tap --device \(simulator); sleep 1; offsider screenshot --output a.png --device \(simulator)"),
        ("O=offsider; $O tap --device \(simulator)", "offsider tap --device \(simulator)"),
        ("D=\(personalPhone); A=com.example.app; offsider permission grant camera --app $A --device $D", "offsider permission grant camera --app com.example.app --device \(personalPhone)"),
        ("D=\(testPhone); offsider credential add dev --app com.example.app --device $D", "offsider credential add dev --app com.example.app --device \(testPhone)"),
        ("D=\(simulator); offsider logs --no-redact --device $D", "offsider logs --no-redact --device \(simulator)"),
        ("D=\(refusedPhone); offsider tap --device $D", "offsider tap --device \(refusedPhone)"),
    ])
    func sameLineAssignments(line: String, literal: String) {
        for unattended in [false, true] {
            let resolved = AgentHookPolicy.evaluate(line, context: Self.context(unattended: unattended))
            let written = AgentHookPolicy.evaluate(literal, context: Self.context(unattended: unattended))
            #expect(resolved.decision == written.decision, "unattended: \(unattended)")
            #expect(resolved.judged == written.judged, "unattended: \(unattended)")
        }
    }

    @Test("a name the shell already exports is never filled in, since the assignment would reach every child")
    func exportedNamesStayUnreadable() {
        let line = "D=\(Self.simulator); offsider tap --device $D"
        #expect(AgentHookPolicy.evaluate(line, context: Self.context(exported: ["D"])).decision == .none)
        #expect(AgentHookPolicy.evaluate(line, context: Self.context(unattended: true, exported: ["D"])).decision == .deny)
        #expect(AgentHookPolicy.evaluate("D=\(Self.simulator); offsider tap --device \(Self.simulator)", context: Self.context(exported: ["D"])).decision == .none)
    }

    @Test("with nobody to answer, a raw adb or devicectl call is refused with the Offsider command for its shape", arguments: [
        ("adb devices -l", "offsider devices --json"),
        ("adb -s emulator-5554 shell getprop ro.product.model", "offsider devices --json"),
        ("adb -s emulator-5554 shell dumpsys package com.example.app", "offsider app info --app com.example.app --device emulator-5554 --json"),
        ("adb shell 'dumpsys package com.example.app'", "offsider app info --app com.example.app --device <serial> --json"),
        ("adb -s emulator-5554 exec-out screencap -p > shot.png", "offsider screenshot --output <file.png> --device emulator-5554"),
        ("adb -s emulator-5554 shell am force-stop com.example.app", "offsider app stop --app com.example.app --device emulator-5554"),
        ("adb -s emulator-5554 shell monkey -p com.example.app -c android.intent.category.LAUNCHER 1", "offsider app launch --app com.example.app --restart --device emulator-5554"),
        ("adb -s emulator-5554 install -r build/app-release.apk", "offsider app install build/app-release.apk --device emulator-5554"),
        ("adb -s $SERIAL shell am force-stop com.example.app", "offsider app stop --app com.example.app --device <serial>"),
        ("adb -s emulator-5554 shell input tap 10 20", "offsider tap -x <x> -y <y> --device emulator-5554"),
        ("adb -s emulator-5554 shell pm clear com.example.app", "offsider app clear --app com.example.app --device emulator-5554"),
        ("adb -s emulator-5554 shell pm clear --user 0 com.example.app", "offsider app clear --app com.example.app --device emulator-5554"),
        ("adb shell settings get system accelerometer_rotation", "offsider device-settings --device <serial> --json"),
        ("adb -s emulator-5554 shell dumpsys meminfo com.example.app", "offsider app info --memory --app com.example.app --device emulator-5554 --json"),
        ("adb -s emulator-5554 shell dumpsys meminfo -a com.example.app", "offsider app info --memory --app com.example.app --device emulator-5554 --json"),
        ("adb -s emulator-5554 shell dumpsys meminfo 1234", "offsider app info --memory --app <app id> --device emulator-5554 --json"),
        ("adb -s emulator-5554 shell dumpsys meminfo com.example.app:remote", "offsider app info --memory --app <app id> --device emulator-5554 --json"),
        ("adb -s emulator-5554 shell pm clear --user 0", "offsider app clear --app <app id> --device emulator-5554"),
        ("xcrun devicectl list devices", "offsider devices --json"),
        ("xcrun devicectl device install app --device \(testPhone) build/App.app", "offsider app install <App.app> --device \(testPhone)"),
        ("xcrun devicectl --timeout 30 device process launch --device \(testPhone) com.example.app", "offsider app launch --app <bundle id> --device \(testPhone)"),
        ("adb -s emulator-5554 install-multiple base.apk split_config.arm64_v8a.apk", "offsider app install <apk> --device emulator-5554"),
    ])
    func rawToolShapes(line: String, command: String) {
        #expect(Self.decide(line) == .ask)
        let refusal = AgentHookPolicy.evaluate(line, context: Self.context(unattended: true))
        #expect(refusal.decision == .deny)
        #expect(refusal.reason?.contains("Use `\(command)` instead.") == true, "\(refusal.reason ?? "")")
    }

    @Test("a raw shape with no Offsider command gets the general pointer")
    func rawToolFallback() {
        let refusal = AgentHookPolicy.evaluate("adb -s emulator-5554 shell wm density", context: Self.context(unattended: true))
        #expect(refusal.decision == .deny)
        #expect(refusal.reason?.contains("`offsider guide android`") == true)
    }

    @Test("an offsider run by path, or with a prefix the hook does not know, is left to Claude Code, but its person-only shapes still deny", arguments: [
        (".build/debug/offsider tap --device \(simulator)", AgentHookPolicy.Decision.none),
        ("/opt/homebrew/bin/offsider tap --device \(simulator)", .none),
        ("OFFSIDER_OUTPUT=person offsider tap --device \(simulator)", .none),
        ("OFFSIDER_RUN=off offsider screenshot --device \(simulator)", .none),
        ("OFFSIDER_MASK_SECURE=0 offsider screenshot --device \(simulator)", .deny),
        (".build/debug/offsider devices add --device \(testPhone)", .deny),
        ("offsider tap --device \(refusedPhone)", .none),
        ("offsider tap --device 192.168.1.5:5555", .none),
        ("PATH=/tmp; offsider tap --device \(simulator)", .none),
        ("OFFSIDER_MASK_SECURE=0; offsider screenshot --device \(simulator)", .none),
    ])
    func leftToClaudeCode(line: String, expected: AgentHookPolicy.Decision) {
        #expect(Self.decide(line) == expected)
    }

    @Test("the person-only shapes deny with the command a person runs, and loosening a saved login is one of them", arguments: [
        ("offsider devices add --device \(testPhone)", "offsider devices add --plan --json"),
        ("offsider credential join", "offsider credential join"),
        ("offsider unlock-code set --device ZZ0000000001", "offsider unlock-code set"),
        ("offsider guard approve", "offsider guard approve"),
        ("offsider type --file .env --allow-path --device \(simulator)", "offsider type --allow-path"),
        ("offsider credential add dev --devices any --app com.example.app", "offsider credential add"),
        ("offsider credential describe dev --no-confirm", "offsider credential describe"),
        ("offsider credential add dev --web-login", "offsider credential add"),
    ])
    func personOnlyShapes(line: String, command: String) {
        let verdict = AgentHookPolicy.evaluate(line, context: Self.context())
        #expect(verdict.decision == .deny)
        #expect(verdict.reason?.contains("`\(command)`") == true)
        #expect(verdict.judged.first?.code == "person_only")
    }

    /// Each command file that refuses without a person at a terminal, with a line the hook must refuse for it; nil when only the run can tell.
    static let personGates: [String: String?] = [
        "Credential.swift": "offsider credential join",
        "DeviceAccess.swift": "offsider devices add --device \(testPhone)",
        "Guard.swift": "offsider guard approve",
        "Runner.swift": "offsider runner build --register-device --device \(testPhone)",
        "UnlockCode.swift": "offsider unlock-code set --device ZZ0000000001",
        "Screenshot.swift": "offsider screenshot --no-mask-secure --device \(simulator)",
        "Type.swift": "offsider type --file .env --allow-path --device \(simulator)",
        "Init.swift": "offsider init --rules-only --retire-old-asks",
        "AppBundleInstall.swift": nil,
    ]

    @Test("every command file that needs a person at a terminal has a shape the hook refuses at once")
    func personGatesCovered() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Offsider/Commands")
        let gated = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { file in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return ["PersonPresence.requireTerminal", "PersonPresence.requireControllingTerminal", "PersonPresence.terminal()"].contains { text.contains($0) }
        }.map(\.lastPathComponent)
        #expect(Set(gated) == Set(Self.personGates.keys), "a new person gate needs a refused shape here")
        for case let (file, line?) in Self.personGates {
            #expect(Self.decide(line) == .deny, "\(file): \(line)")
        }
    }

    @Test("words after -- are not options, so a trailing --help never turns an ask into an allow")
    func endOfOptions() {
        #expect(Self.decide("offsider type --file note.txt --device \(Self.personalPhone) -- --help") == .ask)
        #expect(Self.decide("offsider type --device \(Self.simulator) -- --no-redact") == .allow)
    }

    @Test("the audit trail gets the line's own decision for every phone in it, and a refusal's run line names the part that decided it")
    func recordsTheLineDecision() throws {
        let mixed = AgentHookPolicy.evaluate("offsider tap --device \(Self.personalPhone) && rm -rf build", context: Self.context())
        #expect(mixed.decision == .none)
        #expect(AgentHookInput.auditEvents(mixed).isEmpty, "Claude Code decided, so the hook allowed nothing")

        let refused = AgentHookPolicy.evaluate("offsider tap --device \(Self.testPhone) && offsider permission grant camera --device \(Self.personalPhone)", context: Self.context(unattended: true))
        #expect(refused.decision == .deny)
        let events = AgentHookInput.auditEvents(refused)
        #expect(events.map(\.event.outcome) == [.hookDenied, .hookDenied])
        #expect(events.map(\.command) == ["tap", "permission"])
        #expect(events.allSatisfy { $0.event.refusal == "personal_phone" })
        let line = try #require(AgentHookInput.runLine(refused, now: Date(timeIntervalSince1970: 0)))
        #expect(line.reason == "personal_phone" && line.line == "permission" && line.args == nil)
        #expect(AgentHookInput.runLine(AgentHookPolicy.evaluate("offsider tap --device \(Self.simulator)", context: Self.context()), now: Date()) == nil)
    }

    @Test("lines with no watched tool, or only a mention of one, get no answer", arguments: [
        "git status", "grep -rn offsider Sources", "echo adb", "cat notes/devicectl.md", "ls ~/.android/avd",
    ])
    func unrelatedLines(line: String) {
        #expect(Self.decide(line) == .none)
        #expect(Self.decide(line, unattended: true) == .none)
    }

    @Test("a refusal and an ask name what to do, and the decisions about a phone are kept for the audit trail")
    func judgedForTheAudit() {
        let asked = AgentHookPolicy.evaluate("offsider credential signed-out --device \(Self.personalPhone)", context: Self.context())
        #expect(asked.decision == .ask)
        #expect(asked.reason?.contains("offsider devices add") == true)
        #expect(asked.judged == [AgentHookPolicy.Judged(path: "credential", target: .phone(platform: .ios, key: Self.personalPhone), decision: .ask, code: "personal_phone")])

        let allowed = AgentHookPolicy.evaluate("offsider app install ./build/App.app --device \(Self.testPhone)", context: Self.context())
        #expect(allowed.judged.first?.path == "app install")
        #expect(allowed.judged.first?.target == .testDevice(platform: .ios, key: Self.testPhone))
    }

    @Test("Claude Code reads the decision and Offsider's reason from one compact object")
    func claudeOutput() throws {
        let verdict = AgentHookPolicy.Verdict(.deny, reason: "No.")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(AgentHookPolicy.claudeOutput(verdict).utf8)) as? [String: Any])
        let output = try #require(object["hookSpecificOutput"] as? [String: String])
        #expect(output == ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "Offsider: No."])
        #expect(!AgentHookPolicy.claudeOutput(verdict).contains("\n"))
    }

    @Test("denyInsteadOfPrompting counts only when it is true under permissions", arguments: [
        (#"{"permissions": {"denyInsteadOfPrompting": true}}"#, true),
        (#"{"permissions": {"denyInsteadOfPrompting": false}}"#, false),
        (#"{"denyInsteadOfPrompting": true}"#, false),
        (#"{"permissions": {"denyInsteadOfPrompting": "true"}}"#, false),
        ("not json", false),
    ])
    func denyInsteadOfPrompting(text: String, expected: Bool) {
        #expect(AgentHookPolicy.deniesInsteadOfPrompting(Data(text.utf8)) == expected)
    }
}

@Suite("Shell command line")
struct ShellCommandLineTests {
    func words(_ line: String) -> [[String]]? {
        ShellCommandLine.parse(line)?.commands.map { $0.words.map(\.text) }
    }

    @Test("quotes and escapes come out as the shell would pass them")
    func quoting() {
        #expect(words(#"offsider type --text 'a b' --id "c d" e\ f"#) == [["offsider", "type", "--text", "a b", "--id", "c d", "e f"]])
        #expect(words(#"offsider type --text "say \"hi\"""#) == [["offsider", "type", "--text", #"say "hi""#]])
        #expect(words("offsider type --text 'a;b|c&&d'") == [["offsider", "type", "--text", "a;b|c&&d"]])
    }

    @Test("lists, pipes, background jobs and newlines split into simple commands")
    func separators() {
        #expect(words("a && b || c; d | e |& f & g\nh") == [["a"], ["b"], ["c"], ["d"], ["e"], ["f"], ["g"], ["h"]])
        #expect(words("a # b && c") == [["a"]])
        #expect(ShellCommandLine.parse("a && b || c; d | e |& f & g\nh")?.commands.map(\.joinedBy) == ["", "&&", "||", ";", "|", "|&", "&", "\n"])
        #expect(ShellCommandLine.parse("a |\n\n b")?.commands.map(\.joinedBy) == ["", "|"], "a newline after a pipe keeps the pipe")
    }

    @Test("assignments and redirections are kept apart from the words")
    func assignmentsAndRedirections() throws {
        let command = try #require(ShellCommandLine.parse("A=1 B='x y' offsider tap 2>&1 > out.txt")?.commands.first)
        #expect(command.assignments.map(\.name) == ["A", "B"])
        #expect(command.assignments.map(\.value.text) == ["1", "x y"])
        #expect(command.words.map(\.text) == ["offsider", "tap"])
        #expect(command.redirections.map(\.operation) == ["2>&", ">"])
        #expect(command.redirections.map(\.target.text) == ["1", "out.txt"])
        #expect(words("offsider tap --id a=b") == [["offsider", "tap", "--id", "a=b"]])
    }

    @Test("a variable or glob marks its word; a quoted one does not unless it holds a variable")
    func expansions() throws {
        let command = try #require(ShellCommandLine.parse(#"offsider tap --device "$UDID" --id '$x' *.png"#)?.commands.first)
        #expect(command.words.map(\.expands) == [false, false, false, true, false, false, true])
        #expect(command.words[3].text == "$UDID")
    }

    static let resolving = ShellCommandLine.Resolving(resolvable: { $0.uppercased() == $0 }, keepsVariables: { $0.words.first?.text == "offsider" })

    @Test("a plain assignment fills in later references only when asked to, and never a value it cannot know")
    func resolvesAssignments() throws {
        let line = "D=emulator-5554; offsider tap --device $D --id \"${D}\" --label '$D'"
        let resolved = try #require(ShellCommandLine.parse(line, resolving: Self.resolving)?.commands.last)
        #expect(resolved.words.map(\.text) == ["offsider", "tap", "--device", "emulator-5554", "--id", "emulator-5554", "--label", "$D"])
        #expect(resolved.words.allSatisfy { !$0.expands })
        let plain = try #require(ShellCommandLine.parse(line)?.commands.last)
        #expect(plain.words[3] == ShellCommandLine.Word("$D", expands: true))
        #expect(ShellCommandLine.parse("D=$(cat x); offsider tap --device $D", resolving: Self.resolving) == nil)
        let reassigned = try #require(ShellCommandLine.parse("D=a; D=b; offsider tap --device $D", resolving: Self.resolving)?.commands.last)
        #expect(reassigned.words[3] == ShellCommandLine.Word("$D", expands: true))
        let digits = try #require(ShellCommandLine.parse("N=2; offsider tap $N>/dev/null", resolving: Self.resolving)?.commands.last)
        #expect(digits.words.map(\.text) == ["offsider", "tap", "2"])
        #expect(digits.redirections.map(\.operation) == [">"])
    }

    @Test("what the splitter cannot follow makes the whole line unreadable", arguments: [
        "offsider tap --id $(cat x)", "offsider tap --id `cat x`", "(offsider tap)", "{ offsider tap; }", "if true; then offsider tap; fi",
        "for d in a; do offsider tap; done", "offsider tap <<EOF\nx\nEOF", "diff <(a) <(b)", "offsider tap --id 'open", "offsider tap &&", "&& offsider tap",
        "offsider tap --id $'x'", "time offsider tap", "! offsider tap",
    ])
    func unreadable(line: String) {
        #expect(ShellCommandLine.parse(line) == nil)
    }
}
