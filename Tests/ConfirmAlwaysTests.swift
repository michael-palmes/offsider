import Foundation
import OffsiderCore
import Testing
@testable import Offsider

/// Where `login` signs in: a simulator, an emulator, an added test device or another added phone, each with the route and policy a command would have.
enum LoginPlace: String, CaseIterable, CustomTestStringConvertible {
    case simulator
    case emulator
    case testDevice
    case otherPhone

    var testDescription: String { rawValue }

    var device: DeviceID {
        switch self {
        case .simulator: DeviceID(rawValue: "00000000-0000-0000-0000-000000000001", platform: .ios)
        case .emulator: DeviceID(rawValue: "emulator-5554", platform: .android)
        case .testDevice, .otherPhone: DeviceID(rawValue: PolicyFixtures.serial, platform: .android)
        }
    }

    /// A person's consent for the phones; nil for a simulator or an emulator, as routing gives.
    var allowance: DeviceAllowance? {
        switch self {
        case .simulator, .emulator: nil
        case .testDevice, .otherPhone:
            DeviceAllowance(platform: .android, key: PolicyFixtures.serial, name: "Test phone", added: PolicyFixtures.added, expires: nil, apps: [], testDevice: self == .testDevice)
        }
    }

    var gate: DevicePolicyGate {
        DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: .none, list: DeviceAllowList(entries: allowance.map { [$0] } ?? [])))
    }

    /// A screen with `app` in front and no form, so a login that passes every gate stops at the form check.
    @MainActor
    func backend(app: String) -> FakeDeviceBackend {
        let frame = UIFrame(x: 0, y: 0, width: 400, height: 800)
        let node = device.platform == .ios
            ? UINode(role: .application, frame: frame, native: .ios(IOSNativeAttributes(bundleID: app)))
            : UINode(role: .application, frame: frame, native: .android(AndroidNativeAttributes(package: app)))
        return FakeDeviceBackend(platform: device.platform, trees: [UITree(platform: device.platform, device: device.rawValue, roots: [node])])
    }

    @MainActor
    func route(_ backend: FakeDeviceBackend) -> DeviceRouter.Route {
        DeviceRouter.Route(backend: backend, device: device, allowance: allowance)
    }
}

@Suite("Saved login confirm always")
@MainActor
struct ConfirmAlwaysTests {
    static let app = "com.example.app"

    static func credential() throws -> LoginCredential {
        try #require(LoginCredential(username: "ada@example.com", password: "s3cret-token"))
    }

    /// A login saved as `stored`, its unencrypted mirror holding `mirror` (nil writes no context).
    static func store(_ stored: StoredLogin, mirror: LoginContext?) throws -> MemoryLoginCredentialStore {
        let store = MemoryLoginCredentialStore()
        try store.saveStored(stored, app: app, key: "dev", isDefault: true, context: mirror)
        return store
    }

    static func describe(_ settings: LoginSettingsEdit, store: MemoryLoginCredentialStore, person: Bool = false) throws -> String {
        try CredentialCommand.perform(.describe, app: app, key: "dev", settings: settings, personConfirmed: person, json: true, store: store) { try credential() }
    }

    /// One `login dev` at `place`, by default the test device, with `identity` as `--identity`.
    static func signIn(
        _ store: MemoryLoginCredentialStore, at place: LoginPlace = .testDevice, identity: String? = nil, presence: FakePresence
    ) async -> (error: (any Error)?, backend: FakeDeviceBackend) {
        let backend = place.backend(app: app)
        do {
            try await PersonPresence.$current.withValue(presence) {
                try await DevicePolicyGate.$current.withValue(place.gate) {
                    _ = try await LoginCommand.perform(
                        on: place.route(backend), profile: nil, key: "dev", identity: identity, timeout: 5, logger: OffsiderLogger(), store: store, recordingLive: { _ in false }
                    )
                }
            }
            return (nil, backend)
        } catch {
            return (error, backend)
        }
    }

    /// The form check is the first step after the Keychain gates, so `selector_not_found` means every gate passed.
    static func passedTheGates(_ error: (any Error)?) -> Bool {
        (error as? CLIError)?.reason == .selectorNotFound
    }

    @Test("an agent marks a login always with no person, and always turns confirm on")
    func agentSetsAlways() throws {
        let store = try Self.store(StoredLogin(credential: try Self.credential()), mirror: nil)
        let parsed = try CredentialCommand.parse(["describe", "dev", "--confirm-always", "--app", Self.app])
        #expect(parsed.settingsEdit.loosening.isEmpty)

        let text = try Self.describe(parsed.settingsEdit, store: store)
        #expect(text.contains(#""confirm":true,"confirmAlways":true"#))
        let saved = try #require(try store.loadStored(app: Self.app, key: "dev"))
        #expect(saved.confirm && saved.confirmAlways)
        guard case .saved(let mirror)? = store.context(app: Self.app, key: "dev") else {
            Issue.record("no mirror")
            return
        }
        #expect(mirror.confirm && mirror.confirmAlways)

        let added = MemoryLoginCredentialStore()
        _ = try CredentialCommand.perform(.set, app: Self.app, key: "qa", settings: LoginSettingsEdit(confirmAlways: true), json: true, store: added) { try Self.credential() }
        #expect(try added.loadStored(app: Self.app, key: "qa")?.confirmAlways == true)
    }

    @Test("clearing always without a person is person_required and saves nothing; with one, each flag clears what it says")
    func clearingNeedsAPerson() throws {
        let always = StoredLogin(credential: try Self.credential(), confirmAlways: true)
        for flag in ["--no-confirm-always", "--no-confirm"] {
            let store = try Self.store(always, mirror: LoginContext().mirroring(always))
            let settings = try CredentialCommand.parse(["describe", "dev", flag, "--app", Self.app]).settingsEdit
            #expect(!settings.loosening.isEmpty, "\(flag) must need a person")
            let refused = #expect(throws: CLIError.self) { try Self.describe(settings, store: store) }
            #expect(refused?.reason == .personRequired)
            #expect(refused?.failureMessage.hasSuffix("Nothing was saved.") == true)
            #expect(try store.loadStored(app: Self.app, key: "dev") == always)
            #expect(store.context(app: Self.app, key: "dev") == .saved(LoginContext(confirmAlways: true)))
        }

        let plain = try Self.store(always, mirror: nil)
        _ = try Self.describe(LoginSettingsEdit(confirmAlways: false), store: plain, person: true)
        let kept = try #require(try plain.loadStored(app: Self.app, key: "dev"))
        #expect(kept.confirm && !kept.confirmAlways)

        let off = try Self.store(always, mirror: nil)
        _ = try Self.describe(LoginSettingsEdit(confirm: false), store: off, person: true)
        let cleared = try #require(try off.loadStored(app: Self.app, key: "dev"))
        #expect(!cleared.confirm && !cleared.confirmAlways)
    }

    @Test("contradictory confirm flags are a one-line usage error; confirm with no-confirm-always is fine", arguments: [
        ["--confirm-always", "--no-confirm"], ["--no-confirm", "--confirm-always"], ["--confirm-always", "--no-confirm-always"],
    ])
    func contradictions(_ flags: [String]) throws {
        do {
            _ = try CredentialCommand.parse(["describe", "dev"] + flags + ["--app", Self.app])
            Issue.record("parsed \(flags)")
        } catch {
            let message = CredentialCommand.message(for: error)
            #expect(message.contains("contradict each other: pass one."), "\(message)")
            #expect(!message.contains("\n"))
            #expect(CredentialCommand.exitCode(for: error) == .validationFailure)
        }
        let plain = try CredentialCommand.parse(["describe", "dev", "--confirm", "--no-confirm-always", "--app", Self.app])
        #expect(plain.settingsEdit == LoginSettingsEdit(confirm: true, confirmAlways: false))
        #expect(throws: (any Error).self) { try CredentialCommand.parse(["status", "--confirm-always", "--app", Self.app]) }
    }

    @Test("on a test device a login marked always asks exactly once, and a refused ask reads and types nothing")
    func alwaysAsksOnTestDevice() async throws {
        let always = StoredLogin(credential: try Self.credential(), confirmAlways: true)
        let store = try Self.store(always, mirror: LoginContext().mirroring(always))

        let person = FakePresence()
        let signedIn = await Self.signIn(store, presence: person)
        #expect(Self.passedTheGates(signedIn.error), "stopped by \(String(describing: signedIn.error))")
        #expect(person.reasons == ["type the saved login dev into \(Self.app) on \(PolicyFixtures.serial)"])

        let before = store.decrypts
        let declined = FakePresence(failure: PersonPresence.error(for: .userCancel))
        let refused = await Self.signIn(store, presence: declined)
        #expect((refused.error as? CLIError)?.reason == .personRequired)
        #expect(declined.reasons.count == 1)
        #expect(store.decrypts == before)
        #expect(refused.backend.session.calls.isEmpty)
    }

    @Test("a plain confirm login still signs in on a test device with no ask, and asks on another phone")
    func plainConfirmSkipsTestDevice() async throws {
        let plain = StoredLogin(credential: try Self.credential(), confirm: true, devices: .any)
        let store = try Self.store(plain, mirror: LoginContext().mirroring(plain))
        let test = FakePresence()
        let onTest = await Self.signIn(store, presence: test)
        #expect(Self.passedTheGates(onTest.error))
        #expect(test.reasons.isEmpty)

        let other = FakePresence()
        _ = await Self.signIn(store, at: .otherPhone, presence: other)
        #expect(other.reasons.count == 1)
    }

    @Test("a --devices any login asks no person on a simulator, an emulator or a test device, and asks once on another phone, mirror or not", arguments: LoginPlace.allCases)
    func noAskWhereNothingIsPersonal(_ place: LoginPlace) async throws {
        let plain = StoredLogin(credential: try Self.credential(), confirm: true, devices: .any)
        for mirror in [LoginContext().mirroring(plain), nil] {
            let store = try Self.store(plain, mirror: mirror)
            let person = FakePresence()
            let attempt = await Self.signIn(store, at: place, presence: person)
            #expect(Self.passedTheGates(attempt.error), "stopped by \(String(describing: attempt.error))")
            #expect(person.reasons.count == (place == .otherPhone ? 1 : 0))
        }
    }

    @Test("a login marked always asks once wherever it signs in, and a declined ask reads and types nothing", arguments: LoginPlace.allCases)
    func alwaysAsksEverywhere(_ place: LoginPlace) async throws {
        let always = StoredLogin(credential: try Self.credential(), confirmAlways: true, devices: .any)
        let store = try Self.store(always, mirror: LoginContext().mirroring(always))
        let person = FakePresence()
        let attempt = await Self.signIn(store, at: place, presence: person)
        #expect(Self.passedTheGates(attempt.error), "stopped by \(String(describing: attempt.error))")
        #expect(person.reasons == ["type the saved login dev into \(Self.app) on \(place.device.rawValue)"])

        let before = store.decrypts
        let declined = FakePresence(failure: PersonPresence.error(for: .userCancel))
        let refused = await Self.signIn(store, at: place, presence: declined)
        #expect((refused.error as? CLIError)?.reason == .personRequired)
        #expect(store.decrypts == before)
        #expect(refused.backend.session.calls.isEmpty)
    }

    @Test("a password-only login takes the same rule: no ask where nothing is personal, an ask on another phone, and always asks everywhere", arguments: LoginPlace.allCases)
    func passwordOnlyTakesTheSameRule(_ place: LoginPlace) async throws {
        let password = try #require(LoginCredential(passwordOnly: "s3cret-token"))
        for (stored, asks) in [(StoredLogin(credential: password, confirm: true, devices: .any), place == .otherPhone), (StoredLogin(credential: password, confirmAlways: true, devices: .any), true)] {
            let store = try Self.store(stored, mirror: LoginContext().mirroring(stored))
            let person = FakePresence()
            let attempt = await Self.signIn(store, at: place, identity: "ada+7@example.com", presence: person)
            #expect(Self.passedTheGates(attempt.error), "stopped by \(String(describing: attempt.error))")
            #expect(person.reasons.count == (asks ? 1 : 0))
        }
    }

    @Test("a test device that managed policy has turned off asks like any other phone", arguments: [ManagedDevicePolicy(allowTestDevices: false), ManagedDevicePolicy(allowPhysicalDevices: true)])
    func managedTestDeviceAsks(_ managed: ManagedDevicePolicy) async throws {
        let backend = LoginPlace.testDevice.backend(app: Self.app)
        let route = LoginPlace.testDevice.route(backend)
        let allowance = try #require(route.allowance)
        let gate = DevicePolicyGate.fixed(PhysicalDevicePolicy(managed: managed, list: DeviceAllowList(entries: [allowance])))
        #expect(!LoginCommand.holdsNothingPersonal(route, gate: gate))
        #expect(LoginCommand.holdsNothingPersonal(route, gate: LoginPlace.testDevice.gate))
        #expect(LoginCommand.holdsNothingPersonal(LoginPlace.simulator.route(backend)))
        #expect(LoginCommand.holdsNothingPersonal(LoginPlace.emulator.route(backend)))
        #expect(!LoginCommand.holdsNothingPersonal(DeviceRouter.Route(backend: backend, device: LoginPlace.otherPhone.device)), "a phone with no allowance never counts as free")
    }

    @Test("a mirror that says not always, or a newer or damaged one, still asks once from the encrypted item", arguments: [
        Data(#"{"v":2,"confirm":true}"#.utf8), Data(#"{"v":2}"#.utf8), Data(#"{"v":9}"#.utf8), Data("not json".utf8),
    ])
    func encryptedItemDecides(_ mirror: Data) async throws {
        let store = try Self.store(StoredLogin(credential: try Self.credential(), confirmAlways: true), mirror: nil)
        store.slots[LoginCredential.account(app: Self.app, key: "dev")]?.context = mirror

        let person = FakePresence()
        let signedIn = await Self.signIn(store, presence: person)
        #expect(Self.passedTheGates(signedIn.error), "stopped by \(String(describing: signedIn.error))")
        #expect(person.reasons.count == 1)

        let declined = FakePresence(failure: PersonPresence.error(for: .userCancel))
        let refused = await Self.signIn(store, presence: declined)
        #expect((refused.error as? CLIError)?.reason == .personRequired)
        #expect(refused.backend.session.calls.isEmpty)
    }

    @Test("status shows always in a few words to a person and an agent, and as confirmAlways in --json")
    func statusShowsAlways() throws {
        let always = StoredLogin(credential: try Self.credential(), confirmAlways: true)
        let store = try Self.store(always, mirror: LoginContext(about: "Admin on staging").mirroring(always))
        func status(_ key: String?, json: Bool, styled: TerminalOutput? = nil) throws -> String {
            try CredentialCommand.perform(.status, app: Self.app, key: key, json: json, styled: styled, store: store) { try Self.credential() }
        }

        let one = try #require(try JSONSerialization.jsonObject(with: Data(try status("dev", json: true).utf8)) as? [String: Any])
        #expect(one["confirm"] as? Bool == true)
        #expect(one["confirmAlways"] as? Bool == true)
        let list = try #require(try JSONSerialization.jsonObject(with: Data(try status(nil, json: true).utf8)) as? [String: Any])
        let users = try #require(list["users"] as? [[String: Any]])
        #expect(users.first?["confirmAlways"] as? Bool == true)

        #expect(try status(nil, json: false).contains("  asks you first everywhere"))
        let person = try status(nil, json: false, styled: TerminalOutput(style: .plain, device: ""))
        #expect(person.contains("🔏 asks you first everywhere"))
        #expect(!person.unicodeScalars.contains("\u{FE0F}"))

        let plain = try Self.store(StoredLogin(credential: try Self.credential(), confirm: true), mirror: LoginContext(confirm: true))
        let plainJSON = try CredentialCommand.perform(.status, app: Self.app, key: "dev", json: true, store: plain) { try Self.credential() }
        #expect(plainJSON.contains(#""confirm":true"#))
        #expect(!plainJSON.contains("confirmAlways"))
    }

    @Test("an item or mirror saved before always existed reads as not always, and a bad value is refused")
    func storedFormat() throws {
        let old = try #require(StoredLogin(storageData: Data(#"{"v":2,"username":"a","password":"x1","links":[],"confirm":true,"devices":"virtual","webLogin":false}"#.utf8)))
        #expect(old.confirm && !old.confirmAlways)
        #expect(!old.asksFirst(nothingPersonal: true) && old.asksFirst(nothingPersonal: false))

        let always = StoredLogin(credential: try Self.credential(), confirmAlways: true)
        let object = try #require(try JSONSerialization.jsonObject(with: always.storageData()) as? [String: Any])
        #expect(object["v"] as? Int == 2)
        #expect(object["confirmAlways"] as? Bool == true)
        #expect(StoredLogin(storageData: always.storageData()) == always)
        #expect(always.asksFirst(nothingPersonal: true))
        #expect(StoredLogin(storageData: Data(#"{"v":2,"username":"a","password":"x1","confirmAlways":"yes"}"#.utf8)) == nil)

        #expect(LoginContext.read(Data(#"{"v":2,"confirm":true}"#.utf8)) == .saved(LoginContext(confirm: true)))
        let mirror = LoginContext(confirmAlways: true)
        #expect(String(decoding: mirror.storageData(), as: UTF8.self) == #"{"v":2,"confirm":true,"confirmAlways":true}"#)
        #expect(LoginContext.read(mirror.storageData()) == .saved(mirror))
        #expect(LoginContext.read(Data(#"{"v":2,"confirmAlways":1}"#.utf8)) == .damaged)
    }
}
