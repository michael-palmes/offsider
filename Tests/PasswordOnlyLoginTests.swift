import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Password-only logins")
@MainActor
struct PasswordOnlyLoginTests {
    static let app = "com.example.app"
    static let password = "s3cret-token"
    static let identity = "ada+7@example.com"

    static func passwordOnly() throws -> LoginCredential {
        try #require(LoginCredential(passwordOnly: password))
    }

    static func named() throws -> LoginCredential {
        try #require(LoginCredential(username: "ada@example.com", password: password))
    }

    /// `credential add qa --password-only --app com.example.app` as `perform` runs it, the password read as a terminal or `--stdin` would.
    static func add(_ store: MemoryLoginCredentialStore, settings: LoginSettingsEdit = LoginSettingsEdit(), personConfirmed: Bool = false) throws -> String {
        try CredentialCommand.perform(.set, app: app, key: "qa", settings: settings, personConfirmed: personConfirmed, json: true, store: store) { try passwordOnly() }
    }

    /// A login saved for the app as `qa`, the default, with its unencrypted mirror unless `mirror` is false.
    static func store(_ stored: StoredLogin, mirror: Bool = true) throws -> MemoryLoginCredentialStore {
        let store = MemoryLoginCredentialStore()
        try store.saveStored(stored, app: app, key: "qa", isDefault: true, context: mirror ? LoginContext().mirroring(stored) : nil)
        return store
    }

    /// One `login qa` at `place` with `identity` as `--identity`; a screen with no form, so passing every gate ends at the form check.
    static func signIn(_ store: MemoryLoginCredentialStore, identity: String?, at place: LoginPlace = .emulator) async -> (error: (any Error)?, backend: FakeDeviceBackend) {
        let backend = place.backend(app: app)
        do {
            try await DevicePolicyGate.$current.withValue(place.gate) {
                _ = try await LoginCommand.perform(
                    on: place.route(backend), profile: nil, key: "qa", identity: identity, timeout: 5, logger: OffsiderLogger(), store: store, recordingLive: { _ in false }
                )
            }
            return (nil, backend)
        } catch {
            return (error, backend)
        }
    }

    // MARK: Storage

    @Test("a password-only login is stored as version 3 with no username key, so an Offsider that reads only version 2 refuses it instead of typing a blank")
    func storageShape() throws {
        let stored = StoredLogin(credential: try Self.passwordOnly(), confirm: true, devices: .any)
        let object = try #require(try JSONSerialization.jsonObject(with: stored.storageData()) as? [String: Any])
        #expect(object["v"] as? Int == StoredLogin.passwordOnlyVersion)
        #expect(object["passwordOnly"] as? Bool == true)
        #expect(object["username"] == nil)
        #expect(StoredLogin(storageData: stored.storageData()) == stored)

        let named = StoredLogin(credential: try Self.named())
        #expect((try JSONSerialization.jsonObject(with: named.storageData()) as? [String: Any])?["v"] as? Int == StoredLogin.version)
        for text in [
            #"{"v":3,"passwordOnly":true,"password":"x1","username":"a"}"#, #"{"v":3,"password":"x1"}"#, #"{"v":3,"passwordOnly":"yes","password":"x1"}"#,
            #"{"v":2,"passwordOnly":true,"password":"x1","username":"a"}"#, #"{"v":2,"password":"x1"}"#, #"{"passwordOnly":true,"password":"x1"}"#,
        ] {
            #expect(StoredLogin(storageData: Data(text.utf8)) == nil, "\(text)")
        }
        #expect("\(try Self.passwordOnly())" == "<credential withheld>")
        #expect(!String(reflecting: stored).contains(Self.password))
    }

    @Test("the unencrypted mirror says password-only, survives a notes edit, and a bad value reads as damaged")
    func mirror() throws {
        let stored = StoredLogin(credential: try Self.passwordOnly())
        let mirror = LoginContext().mirroring(stored)
        #expect(mirror.passwordOnly)
        #expect(LoginContext.read(mirror.storageData()) == .saved(mirror))
        let edited = try LoginContextEdit(about: "Local sign-up accounts").applied(to: mirror, now: Date(timeIntervalSince1970: 0))
        #expect(edited.passwordOnly)
        #expect(LoginContext.read(Data(#"{"v":2,"passwordOnly":1}"#.utf8)) == .damaged)
        #expect(!LoginContext().mirroring(StoredLogin(credential: try Self.named())).passwordOnly)
    }

    // MARK: credential add --password-only

    @Test("--password-only goes with add, and nothing else")
    func parsing() throws {
        #expect(try CredentialCommand.parse(["add", "qa", "--password-only", "--app", Self.app]).passwordOnly)
        for arguments in [["status", "qa"], ["remove", "qa"], ["describe", "qa", "--tag", "beta"]] {
            do {
                _ = try CredentialCommand.parse(arguments + ["--password-only", "--app", Self.app])
                Issue.record("parsed \(arguments)")
            } catch {
                #expect(CredentialCommand.message(for: error).contains("--password-only goes with add"))
            }
        }
    }

    @Test("--stdin with --password-only reads one line, the password, and never a username")
    func standardInputReadsOneLine() throws {
        var lines = [Self.password, Self.identity]
        var reads = 0
        let credential = try CredentialCommand.readFromStandardInput(passwordOnly: true) {
            reads += 1
            return lines.isEmpty ? nil : lines.removeFirst()
        }
        #expect(reads == 1)
        #expect(credential.isPasswordOnly && credential.password == Self.password)

        let empty = #expect(throws: CLIError.self) { try CredentialCommand.readFromStandardInput(passwordOnly: true) { nil } }
        #expect(empty?.failureMessage == "Standard input must be the password, on one line. Nothing was saved.")

        var pair = ["ada@example.com", Self.password]
        #expect(try CredentialCommand.readFromStandardInput { pair.isEmpty ? nil : pair.removeFirst() }.username == "ada@example.com")
        #expect(CredentialCommand.needsTerminal(passwordOnly: true).failureMessage.contains("asks for the password on a terminal"))
    }

    @Test("on a terminal --password-only asks for the password twice, as dots, and never for an email or username")
    func terminalAsksOnlyThePassword() throws {
        let terminal = try PseudoTerminal()
        terminal.type("\(Self.password)\r\(Self.password)\r")
        let credential = try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingSaved, descriptor: terminal.secondary) { prompt in
            try TerminalCredentialQuestions(prompt: prompt, passwordOnly: true).credential()
        }
        let output = terminal.finish()
        #expect(credential.isPasswordOnly && credential.password == Self.password)
        #expect(!output.contains("Email or username"))
        #expect(output.contains("Password") && output.contains("Once more"))
        #expect(!output.contains(Self.password))
        #expect(output.contains(PromptScreen.dots(Self.password.count)))
    }

    @Test("the login is saved with no identity, and status shows it password-only to a person, an agent and --json")
    func statusShowsPasswordOnly() throws {
        let store = MemoryLoginCredentialStore()
        let saved = try Self.add(store)
        #expect(saved.contains(#""username":null"#) && saved.contains(#""passwordOnly":true"#))
        #expect(!saved.contains(Self.password))
        #expect(try store.loadStored(app: Self.app, key: "qa")?.credential.username == nil)
        guard case .saved(let mirror)? = store.context(app: Self.app, key: "qa") else {
            Issue.record("no mirror")
            return
        }
        #expect(mirror.passwordOnly)

        func status(_ key: String?, json: Bool = true, styled: TerminalOutput? = nil, profile: OutputProfile = .gated) throws -> String {
            try CredentialCommand.perform(.status, app: Self.app, key: key, json: json, styled: styled, profile: profile, store: store) { try Self.passwordOnly() }
        }
        let person = try #require(try JSONSerialization.jsonObject(with: Data(try status("qa").utf8)) as? [String: Any])
        #expect(person["passwordOnly"] as? Bool == true)
        #expect(person["username"] is NSNull)
        #expect(person["usernameHidden"] == nil)

        let before = store.decrypts
        let agent = try #require(try JSONSerialization.jsonObject(with: Data(try status("qa", profile: .agent).utf8)) as? [String: Any])
        #expect(store.decrypts == before)
        #expect(agent["passwordOnly"] as? Bool == true)
        #expect(agent["usernameHidden"] == nil)

        let list = try #require(try JSONSerialization.jsonObject(with: Data(try status(nil).utf8)) as? [String: Any])
        #expect((list["users"] as? [[String: Any]])?.first?["passwordOnly"] as? Bool == true)
        #expect(try status("qa", json: false).contains("  password only: login takes --identity"))
        let styled = try status(nil, json: false, styled: TerminalOutput(style: .plain, device: ""))
        #expect(styled.contains("👥 password only: login takes --identity"))
        #expect(!styled.unicodeScalars.contains("\u{FE0F}"))
        let receipt = try CredentialCommand.perform(.set, app: Self.app, key: "qa", update: true, json: false, styled: TerminalOutput(style: .plain, device: "--device emulator-5554"), store: store) { try Self.passwordOnly() }
        #expect(receipt.contains("offsider login qa --identity <email> --device emulator-5554"))
        #expect(!receipt.contains("👤"))
    }

    @Test("add with two apps reads the password once and saves the same password-only login for each")
    func severalApps() throws {
        let store = MemoryLoginCredentialStore()
        var reads = 0
        let targets = [LoginTarget(id: Self.app, platform: .ios), LoginTarget(id: "com.example.android", platform: .android)]
        let text = try CredentialCommand.performMany(targets, key: "qa", json: true, store: store) {
            reads += 1
            return try Self.passwordOnly()
        }
        #expect(reads == 1)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.contains(#""username":null"#) && $0.contains(#""passwordOnly":true"#) })
        for target in targets {
            #expect(try store.loadStored(app: target.id, key: "qa")?.credential.isPasswordOnly == true)
        }
    }

    @Test("describe, remove, join and signed-out work on a password-only login, which stays password-only")
    func otherActionsKeepWorking() async throws {
        let store = MemoryLoginCredentialStore()
        _ = try Self.add(store)
        let tag = try #require(LoginTag(rawValue: "env=local"))
        let described = try CredentialCommand.perform(.describe, app: Self.app, key: "qa", edit: LoginContextEdit(tag: [tag]), json: true, store: store) { try Self.passwordOnly() }
        #expect(described.contains(#""tags":["env=local"]"#) && described.contains(#""passwordOnly":true"#))
        _ = try CredentialCommand.perform(.describe, app: Self.app, key: "qa", settings: LoginSettingsEdit(confirmAlways: true), json: true, store: store) { try Self.passwordOnly() }
        let always = try #require(try store.loadStored(app: Self.app, key: "qa"))
        #expect(always.credential.isPasswordOnly && always.confirmAlways)

        let linked = try await PersonPresence.$current.withValue(FakePresence()) {
            try await CredentialCommand.join(
                foreground: "com.example.android", platform: .android, requested: Self.app, json: true, store: store, chooseApp: { $0[0].canonical }, confirmLink: { _, _ in true }
            )
        }
        #expect(linked.contains(#""linked":"com.example.app""#))
        let joined = try #require(try store.loadStored(app: Self.app, key: "qa"))
        #expect(joined.links == ["com.example.android"] && joined.credential.isPasswordOnly)
        #expect(StoredLogin(storageData: joined.storageData()) == joined)

        let fixture = try SignInTrackerFixture()
        defer { fixture.remove() }
        fixture.tracker.record(app: Self.app, foreground: Self.app, key: "qa", deviceID: "emulator-5554")
        let signedOut = try CredentialCommand.perform(.signedOut, app: Self.app, key: nil, json: true, store: store, tracker: fixture.tracker, deviceID: "emulator-5554") { try Self.passwordOnly() }
        #expect(signedOut.contains(#""cleared":true"#))

        let removed = try CredentialCommand.perform(.remove, app: Self.app, key: "qa", json: true, store: store) { try Self.passwordOnly() }
        #expect(removed.contains(#""removed":true"#))
        #expect(try store.keys(app: Self.app).isEmpty)
    }

    @Test("saving still needs a person to loosen: --password-only with --devices any or --no-confirm saves nothing without one")
    func savingStillNeedsAPerson() throws {
        for loose in [LoginSettingsEdit(devices: .any), LoginSettingsEdit(confirm: false), LoginSettingsEdit(webLogin: true)] {
            let store = MemoryLoginCredentialStore()
            let refused = #expect(throws: CLIError.self) { try Self.add(store, settings: loose) }
            #expect(refused?.reason == .personRequired)
            #expect(store.slots.isEmpty)
        }
        let store = MemoryLoginCredentialStore()
        _ = try Self.add(store, settings: LoginSettingsEdit(devices: .any), personConfirmed: true)
        let saved = try #require(try store.loadStored(app: Self.app, key: "qa"))
        #expect(saved.devices == .any && saved.confirm && !saved.confirmAlways)
    }

    // MARK: login --identity

    @Test("a password-only login without --identity exits 64 naming it, before the password is read when the attributes say so, and types nothing either way")
    func signInNeedsIdentity() async throws {
        let stored = StoredLogin(credential: try Self.passwordOnly())
        for mirror in [true, false] {
            let store = try Self.store(stored, mirror: mirror)
            let attempt = await Self.signIn(store, identity: nil)
            let error = try #require(attempt.error as? CLIError)
            #expect(error.exitCode == .usage)
            #expect(error.failureMessage.contains("Pass --identity"))
            #expect(error.hint == "offsider login qa --identity '<email>' --device emulator-5554")
            #expect(store.decrypts == (mirror ? 0 : 1))
            #expect(attempt.backend.session.calls.isEmpty)
        }
        let store = try Self.store(stored)
        let signedIn = await Self.signIn(store, identity: Self.identity)
        #expect((signedIn.error as? CLIError)?.reason == .selectorNotFound, "past every gate, at the form check")
    }

    @Test("--identity on a login with its own saved email exits 64 and never replaces it, nor names the value given, before the password is read when the attributes say so")
    func identityNeverOverrides() async throws {
        for mirror in [true, false] {
            let store = try Self.store(StoredLogin(credential: try Self.named()), mirror: mirror)
            let attempt = await Self.signIn(store, identity: Self.identity)
            let error = try #require(attempt.error as? CLIError)
            #expect(error.exitCode == .usage)
            #expect(error.failureMessage.contains("has its own email or username, so --identity cannot replace it"))
            #expect(!error.failureMessage.contains(Self.identity) && !(error.hint ?? "").contains(Self.identity))
            #expect(store.decrypts == 0, "a named login's attributes never say password-only, so the refusal needs no read")
            #expect(attempt.backend.session.calls.isEmpty)
        }
    }

    @Test("the gate hands the flow the password with --identity as its email, and the saved login keeps none")
    func gateTypesTheGivenIdentity() async throws {
        let store = try Self.store(StoredLogin(credential: try Self.passwordOnly()))
        let place = LoginPlace.emulator
        let gated = try await LoginCommand.gate(
            on: place.route(place.backend(app: Self.app)), profile: nil, key: "qa", where: [], identity: Self.identity, waitTurnstile: nil, logger: OffsiderLogger(), store: store,
            step: { _, _ in }, ask: { _ in }, onPrepared: {}, keychainWillRead: { _ in }, keychainDidRead: {}, recordingLive: { _ in false }
        )
        #expect(gated.credential.username == Self.identity && gated.credential.password == Self.password)
        #expect(gated.saved.credential.isPasswordOnly)
    }

    @Test("--identity is a usage error with --fill password, empty, or untypeable, and the message never repeats it", arguments: [
        ["--identity", "ada+7@example.com", "--fill", "password"], ["--identity", "  "], ["--identity", "adä@example.com"],
    ])
    func identityRules(_ flags: [String]) throws {
        do {
            _ = try LoginCommand.parse(["qa"] + flags + ["--device", "emulator-5554"])
            Issue.record("parsed \(flags)")
        } catch {
            let message = LoginCommand.message(for: error)
            #expect(message.contains("--identity"))
            #expect(!message.contains("@example.com"))
            #expect(LoginCommand.exitCode(for: error) == .validationFailure)
        }
        #expect(try LoginCommand.parse(["qa", "--identity", Self.identity, "--fill", "identity", "--device", "emulator-5554"]).identity == Self.identity)
    }

    // MARK: Where the identity never goes

    @Test("an evidence run records the login's name and that an identity was given, never the identity or the secret")
    func runRecordsNoIdentity() async throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        let arguments = ["qa", "--fill", "identity", "--identity", Self.identity, "--app", Self.app, "--device", "emulator-5554"]
        let report = LoginFillReport(app: Self.app, key: "qa", target: .identity, fields: [LoginFillField(name: "id=signup-email", progress: .filled)])
        try await fixture.command(fixture.recorder("login", arguments: arguments)) {
            let token = try EvidenceRecorder.current.begin(device: DeviceID(rawValue: "emulator-5554", platform: .android), kind: "fill")
            EvidenceRecorder.current.update(token) { $0.fields = LoginCommand.runFields(report) }
        }
        let line = try #require(fixture.manifest().first)
        #expect(line.args == ["qa", "--fill", "identity", "--identity", "<redacted>", "--app", Self.app, "--device", "emulator-5554"])
        #expect(line.fields == [RunFieldOutcome(field: "id=signup-email", state: "filled")])
        let manifest = String(decoding: try Data(contentsOf: URL(fileURLWithPath: fixture.folder() + "/manifest.ndjson")), as: UTF8.self)
        #expect(!manifest.contains("ada+7") && !manifest.contains(Self.password))
    }

    @Test("--identity's value is withheld whole in either form, and the name after it stays", arguments: [
        (["--identity", "ada+7@example.com", "qa"], ["--identity", "<redacted>", "qa"]),
        (["--identity=ada+7@example.com", "qa"], ["--identity=<redacted>", "qa"]),
        (["qa", "--identity", "operator-7"], ["qa", "--identity", "<redacted>"]),
        (["qa", "--identity", "-ada@example.com", "--device", "emulator-5554"], ["qa", "--identity", "<redacted>", "--device", "emulator-5554"]),
    ])
    func redaction(_ tokens: [String], _ expected: [String]) {
        #expect(SelectorRedaction.redacted(tokens) == expected)
        #expect(SelectorRedaction.mentionsSelector("login qa --identity ada+7@example.com"))
    }

    @Test("the audit trail and the unified log copy of a login with --identity on a phone hold no identity")
    func auditHoldsNoIdentity() async throws {
        let place = LoginPlace.testDevice
        let allowance = try #require(place.allowance)
        let store = try Self.store(StoredLogin(credential: try Self.passwordOnly()))
        let capture = AuditCapture()
        let lines = try await AuditHookTests.recorded(command: "login", gate: place.gate, capture: capture) { scope, _ in
            let route = place.route(place.backend(app: Self.app))
            scope.noteRoute(route)
            try? await scope.run {
                _ = try await LoginCommand.perform(
                    on: route, profile: nil, key: "qa", identity: Self.identity, timeout: 5, logger: OffsiderLogger(), store: store, recordingLive: { _ in false }
                )
            }
        }
        #expect(lines.count == 1)
        #expect(lines.first?["command"] as? String == "login")
        #expect(lines.first?["device"] as? String == AuditRecord.deviceKey(platform: allowance.platform, key: allowance.key))
        let written = lines.map { String(describing: $0) }.joined()
        #expect(!written.contains("ada+7") && !written.contains(Self.password))
        #expect(!capture.records.map { String(describing: $0) }.joined().contains("ada+7"))
    }
}
