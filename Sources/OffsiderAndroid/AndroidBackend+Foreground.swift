import Foundation
import OffsiderCore

extension AndroidBackend: ForegroundReading {
    public func foreground(on id: DeviceID) async throws -> ForegroundActivities {
        try await prepare()
        let result = try await requireClient().shell(AndroidForeground.readScript, on: id.rawValue, timeout: .seconds(5), label: "dumpsys activity activities; cmd package resolve-activity")
        return AndroidForeground.parse(result.stdoutText)
    }

    public func startHomeIntent(on id: DeviceID) async throws {
        _ = try await settingsShell(AndroidForeground.homeIntent, on: id.rawValue)
    }
}

extension AndroidBackend {
    static let foregroundCheckLifetime: Duration = .seconds(1)

    /// On a USB phone only: refuses when a browser, a system app or an app outside the allowance is in front.
    /// Reads and captures share one `dumpsys` a second; each input step reads it afresh and leaves nothing cached, since the input may open another app.
    func requireDrivableForeground(_ serial: String) async throws {
        let free = appScopes[serial].map { $0.wholeDevice && $0.target == nil } ?? false
        guard DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice, !free else { return }
        let package: String?
        if !AndroidForegroundCheck.beforeInput, let cached = foregroundChecks[serial], ContinuousClock.now - cached.at < Self.foregroundCheckLifetime {
            package = cached.package
        } else {
            let id = DeviceID(rawValue: serial, platform: .android)
            let top = AndroidForegroundCheck.beforeInput
                ? try await host.timing.measure(.foregroundRecheck) { try await foreground(on: id).top }
                : try await foreground(on: id).top
            package = top.flatMap { $0.split(separator: "/").first.map(String.init) }
            foregroundChecks[serial] = AndroidForegroundCheck.beforeInput ? nil : (ContinuousClock.now, package)
        }
        guard let package else { throw AndroidError.foregroundUnknown(serial) }
        do {
            try requireDrivable(package, on: serial)
        } catch let error as AndroidError where error.kind == .otherAppInFront && SystemAppDenyList.isPermissionDialog(package, platform: .android) && appScopes[serial]?.wholeDevice != true {
            throw await permissionDialogRefusal(serial)
        }
        if AndroidForegroundCheck.beforeInput {
            systemWindowChecks[serial] = nil
            try await requireInputFocus(serial)
        }
    }

    /// An activity stays resumed beneath a system window or the notification shade, so input also asks which window would take it.
    private func requireInputFocus(_ serial: String) async throws {
        let focus = try await host.timing.measure(.foregroundRecheck) { try await windowFocus(serial) }
        guard let focus, let owner = focus.owner, try await !isKeyboard(focus, on: serial) else { return }
        do {
            try requireDrivableWindow(owner, title: focus.title, on: serial)
        } catch let error as AndroidError {
            throw await namingWindow(error, focus: focus, on: serial)
        }
    }

    /// Whether `wake` may close System UI's shade here: an emulator or a test device, never a phone in personal use.
    func closesShade(_ serial: String) -> Bool {
        !DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice || appScopes[serial]?.wholeDevice == true
    }

    /// `refusal`, or the one naming the way past the window with focus: System UI's shade, or Android's saved-password sheet. The window's owner decides, so neither is read as the other; the lock screen shares the shade's window, so the keyguard is read too.
    private func namingWindow(_ refusal: AndroidError, focus: AndroidWindowFocus?, tree: UITree? = nil, on serial: String) async -> AndroidError {
        guard refusal.kind == .otherAppInFront else { return refusal }
        guard let focus, focus.isShade else { return await passwordSheetRefusal(serial, focus: focus, tree: tree) ?? refusal }
        guard let reading = try? await awakeState(on: DeviceID(rawValue: serial, platform: .android)), reading.isUsable, reading.coveredLock == .hidden else { return refusal }
        return .shadeOpen(serial, wakeCloses: closesShade(serial))
    }

    /// The permission dialog's refusal, naming what the app requests and lacks from its own state, never the dialog's words; one `dumpsys package`, only on this path.
    private func permissionDialogRefusal(_ serial: String) async -> AndroidError {
        let scope = appScopes[serial]
        guard let app = scope?.target ?? scope?.permitted.onlyElement else { return .permissionDialogInFront(serial, app: nil) }
        let state = try? await permissions(of: app, on: DeviceID(rawValue: serial, platform: .android))
        return .permissionDialogInFront(serial, app: app, asked: state.map(Self.askedServices) ?? [])
    }

    /// The services a dialog may be asking for: one of whose runtime permissions the app requests, lacks and was not refused for good.
    nonisolated static func askedServices(_ state: AndroidPackagePermissions) -> [PermissionService] {
        PermissionService.offered(on: .android).filter { service in
            guard service != .all, service != .locationAlways, let names = service.androidPermissions else { return false }
            return names.contains { state.isGranted($0) == false && !state.userFixed.contains($0) }
        }
    }

    /// Buttons skip the front-app check, so Home can always leave an app this phone may not drive; a window over that app, such as the notification shade, still refuses them as it refuses a tap.
    func requireButtonFocus(_ serial: String) async throws {
        guard !readsAnyWindow(serial) else { return }
        systemWindowChecks[serial] = nil
        let focus = try await host.timing.measure(.foregroundRecheck) { try await windowFocus(serial) }
        guard let focus, let owner = focus.owner, !focus.focusedApps.contains(owner), try await !isKeyboard(focus, on: serial) else { return }
        do {
            try requireDrivableWindow(owner, title: focus.title, on: serial)
        } catch let error as AndroidError {
            throw await namingWindow(error, focus: focus, on: serial)
        }
    }

    /// `dumpsys window`'s focus; nil when no window has it.
    func windowFocus(_ serial: String) async throws -> AndroidWindowFocus? {
        let result = try await requireClient().shell(AndroidWindowFocus.readScript, on: serial, timeout: .seconds(5), label: "dumpsys window")
        return AndroidWindowFocus.parse(result.stdoutText)
    }

    /// An app sets its own window's title, so the keyboard is also the input method Android has chosen; only a window with that title pays this read.
    private func isKeyboard(_ focus: AndroidWindowFocus, on serial: String) async throws -> Bool {
        guard focus.isInputMethod else { return false }
        let chosen = try await requireClient().shell(AndroidWindowFocus.keyboardScript, on: serial, timeout: .seconds(5), label: "default_input_method")
        return chosen.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/").first.map(String.init) == focus.owner
    }

    /// One window's owner must be drivable; a system_server window is named as what it is.
    private func requireDrivableWindow(_ package: String, title: String?, on serial: String) throws {
        // A window, never an activity: the chooser, which android owns as an activity, stays refused.
        if PhoneInput.declinesSystemSheet, package == AndroidWindowFocus.systemOwner, appScopes[serial]?.wholeDevice == true { return }
        do {
            try requireDrivable(package, on: serial)
        } catch let error as AndroidError where package == AndroidWindowFocus.systemOwner {
            throw error.kind == .appNotAllowed ? error : AndroidError.systemWindowCovers(serial, title: title)
        }
    }

    /// Managed policy holds for a system window as for an app: a denied `android`, or a managed list without it, keeps it unread.
    private func requireSystemWindowPermitted(on serial: String) throws {
        let owner = AndroidWindowFocus.systemOwner
        if let refusal = SystemAppDenyList.refusal(owner, platform: .android) {
            throw AndroidError.otherAppRefused(serial, refusal: refusal)
        }
        if let ceiling = appScopes[serial]?.managedCeiling, !ceiling.contains(owner) {
            throw AndroidError.otherAppNotPermitted(serial, package: owner, byManagedPolicy: true)
        }
    }

    /// The window `describe-ui` or `screenshot` goes ahead under: android owns the focused window, and each focused activity and other active window is one this phone may drive.
    private func readableSystemWindow(_ focus: AndroidWindowFocus?, alongside others: [String], title: String?, on serial: String) throws -> UITreeContext.Window {
        guard let focus, focus.owner == AndroidWindowFocus.systemOwner, !focus.focusedApps.isEmpty else {
            throw AndroidError.systemWindowCovers(serial, title: title)
        }
        for package in focus.focusedApps + others {
            try requireDrivable(package, on: serial)
        }
        return UITreeContext.Window(title: AndroidWindowFocus.shown(focus.title), kind: .system, package: AndroidWindowFocus.systemOwner, readOnly: true)
    }

    /// A test device reads whatever is in front, so it needs no read of who has focus.
    private func readsAnyWindow(_ serial: String) -> Bool {
        guard DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice else { return true }
        return appScopes[serial].map { $0.wholeDevice && $0.target == nil } ?? false
    }

    /// The tree read's window check, which a read that only looks may pass under a system window; the window it went ahead under, if any.
    func requireReadableWindows(_ tree: UITree, on serial: String) async throws -> UITreeContext.Window? {
        guard !readsAnyWindow(serial) else { return nil }
        let packages = Self.activeWindowPackages(tree)
        var window: UITreeContext.Window?
        if PhoneRead.overSystemWindow, packages.contains(AndroidWindowFocus.systemOwner) {
            let title = tree.windows?.first { $0.active && $0.package == AndroidWindowFocus.systemOwner }?.title
            try requireSystemWindowPermitted(on: serial)
            window = try readableSystemWindow(try await windowFocus(serial), alongside: packages.filter { $0 != AndroidWindowFocus.systemOwner }, title: title, on: serial)
        } else {
            do {
                try requireDrivableWindows(tree, on: serial)
            } catch let error as AndroidError where error.kind == .otherAppInFront {
                var focus: AndroidWindowFocus?
                if packages.contains(AndroidWindowFocus.systemUI) { focus = try? await windowFocus(serial) }
                throw await namingWindow(error, focus: focus, tree: tree, on: serial)
            }
            window = packages.lazy.compactMap { self.provenPrompt(serial, package: $0) }.first
        }
        systemWindowChecks[serial] = (ContinuousClock.now, window)
        return window
    }

    /// A capture that read no tree still asks who has focus, at most once a second, so it refuses and names as a masked one does.
    func requireReadableFocus(_ serial: String) async throws {
        guard PhoneRead.overSystemWindow, !readsAnyWindow(serial) else { return }
        if let checked = systemWindowChecks[serial], ContinuousClock.now - checked.at < Self.foregroundCheckLifetime { return }
        var window: UITreeContext.Window?
        if let focus = try await windowFocus(serial), let owner = focus.owner, try await !isKeyboard(focus, on: serial) {
            if owner == AndroidWindowFocus.systemOwner {
                try requireSystemWindowPermitted(on: serial)
                window = try readableSystemWindow(focus, alongside: [], title: focus.title, on: serial)
            } else {
                do {
                    try requireDrivable(owner, on: serial)
                } catch let error as AndroidError {
                    throw await namingWindow(error, focus: focus, on: serial)
                }
                window = provenPrompt(serial, package: owner)
            }
        }
        systemWindowChecks[serial] = (ContinuousClock.now, window)
    }

    /// What no app in front can change first (an app this phone may not drive named, or none named), then the deny-list and the allowance's scope for one package on a phone.
    func requireDrivable(_ package: String, on serial: String) throws {
        let scope = appScopes[serial]
        if let scope, scope.wholeDevice {
            // A named app still holds its command to it, so a login's keys never reach what comes up over it.
            if let target = scope.target, package != target, provenPrompt(serial, package: package) == nil {
                throw Self.otherThanTarget(package, target, on: serial)
            }
            return
        }
        if let scope { try requireDrivableTarget(of: scope, on: serial) }
        if SystemAppDenyList.isPermissionDialog(package, platform: .android) {
            throw AndroidError.permissionDialogInFront(serial, app: scope?.target ?? scope?.permitted.onlyElement)
        }
        if let refusal = SystemAppDenyList.refusal(package, platform: .android) {
            throw AndroidError.otherAppRefused(serial, refusal: refusal)
        }
        guard let scope else { return }
        if let ceiling = scope.managedCeiling, !ceiling.contains(package) {
            throw AndroidError.otherAppNotPermitted(serial, package: package, byManagedPolicy: true)
        }
        if !scope.needsTarget, !scope.permitted.contains(package) {
            throw AndroidError.otherAppNotPermitted(serial, package: package, byManagedPolicy: false, pinned: scope.permitted.sorted())
        }
        if let target = scope.target, package != target { throw Self.otherThanTarget(package, target, on: serial) }
    }

    private static func otherThanTarget(_ package: String, _ target: String, on serial: String) -> AndroidError {
        if SystemAppDenyList.isPermissionDialog(package, platform: .android) {
            let show = "offsider alert show --app \(target) --device \(serial)"
            return AndroidError(
                .otherAppInFront,
                "A permission dialog is in front on \(serial), not \(target), the app this command drives, so Offsider did nothing. Read it with `\(show)`, which answers it too when \(target) raised it.",
                hint: show
            )
        }
        return AndroidError(
            .otherAppInFront,
            "\(package) is in front on \(serial), not \(target), the app this command drives, so Offsider did nothing. Bring \(target) to the front, then retry."
        )
    }

    /// `login` on a test device holds to the app it signs in to, as a named app does; no other scope changes, since they already check.
    public func holdToApp(_ package: String, on serial: String) {
        guard appScopes[serial]?.wholeDevice == true else { return }
        appScopes[serial]?.target = package
    }

    /// The refusals that stand whichever app is in front, so a wait need not sit them out.
    private func requireDrivableTarget(of scope: AndroidAppScope, on serial: String) throws {
        guard let target = scope.target else {
            guard scope.needsTarget else { return }
            throw AndroidError(
                .appNotAllowed,
                "\(serial) is allowed for any app, so each command names the app it drives, and none was named. Offsider did nothing. "
                    + "Name it in offsider.login.json's package, pass --app <package>, or pin one app with `offsider devices add`.",
                hint: "offsider devices add"
            )
        }
        if let refusal = SystemAppDenyList.refusal(target, platform: .android) {
            throw AndroidError.appNotAllowed(serial, refusal: refusal)
        }
        if let ceiling = scope.managedCeiling, !ceiling.contains(target) {
            throw AndroidError.appNotPermitted(serial, package: target, byManagedPolicy: true)
        }
        if !scope.needsTarget, !scope.permitted.contains(target) {
            throw AndroidError.appNotPermitted(serial, package: target, byManagedPolicy: false, pinned: scope.permitted.sorted())
        }
    }

    /// On a phone, the active window from a tree read must belong to a drivable app: the notification shade or quick settings over an allowed app is refused.
    /// Uses the windows the helper listed, else the uiautomator root's package; adds no device read.
    func requireDrivableWindows(_ tree: UITree, on serial: String) throws {
        guard DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice else { return }
        for package in Self.activeWindowPackages(tree) {
            let title = tree.windows?.first { $0.active && $0.package == package }?.title
            try requireDrivableWindow(package, title: title, on: serial)
        }
    }

    /// The packages of the windows that hold focus, keyboards aside; the `application` roots' packages when the source listed no windows.
    nonisolated static func activeWindowPackages(_ tree: UITree) -> [String] {
        if let windows = tree.windows, !windows.isEmpty {
            let active = windows.filter { ($0.active || $0.focused) && $0.kind != "inputMethod" }.compactMap(\.package)
            if !active.isEmpty { return Array(Set(active)).sorted() }
        }
        let roots = tree.roots.filter { $0.role == .application }.compactMap { node -> String? in
            guard case .android(let native) = node.native else { return nil }
            return native.package
        }
        return Array(Set(roots)).sorted()
    }

    /// The app `--app` or offsider.login.json names for this command on a phone; the foreground checks then require exactly it.
    /// False when the device has no allowance scope or already targets that app.
    @discardableResult
    public func selectApp(_ package: String, on serial: String) -> Bool {
        guard var scope = appScopes[serial], scope.target != package else { return false }
        scope.target = package
        appScopes[serial] = scope
        return true
    }
}

extension AndroidBackend: SystemWindowOwnerReading {
    public func appBeneathSystemWindow(on id: DeviceID) async throws -> String? {
        try await prepare()
        guard let focus = try await windowFocus(id.rawValue) else { return nil }
        return Self.appBeneath(focus)
    }

    /// The one focused app beneath a window system_server owns and focuses, such as the autofill sheet.
    nonisolated static func appBeneath(_ focus: AndroidWindowFocus) -> String? {
        let apps = Set(focus.focusedApps)
        guard focus.owner == AndroidWindowFocus.systemOwner, apps.count == 1, let app = apps.first, app != AndroidWindowFocus.systemOwner else { return nil }
        return app
    }

    /// On a test device held to one app, Android's saved-password sheet over that app, named with the command that declines it; nil for any other window. Read only on the way to a refusal, never shown.
    func passwordSheetRefusal(_ serial: String, focus known: AndroidWindowFocus? = nil, tree: UITree? = nil) async -> AndroidError? {
        guard let scope = appScopes[serial], scope.wholeDevice, let target = scope.target else { return nil }
        let focus: AndroidWindowFocus?
        if let known { focus = known } else { focus = try? await windowFocus(serial) }
        guard let focus, Self.appBeneath(focus) == target else { return nil }
        let screen: UITree?
        if let tree { screen = tree } else { screen = try? await readTree(DeviceID(rawValue: serial, platform: .android), point: nil, recording: false) }
        guard let screen, SavePrompts.fillDialog(in: screen, beneath: target) != nil else { return nil }
        let deny = "offsider alert deny --app \(target) --device \(serial)"
        return AndroidError(
            .otherAppInFront,
            "Android's saved-password sheet is over \(target) on \(serial) and holds the focus, so Offsider did nothing. Decline it with `\(deny)`, which taps its no button, never Continue or a saved login.",
            hint: deny
        )
    }
}

extension AndroidBackend: SystemWindowReporting {
    public func systemWindow(for id: DeviceID) -> UITreeContext.Window? {
        systemWindowChecks[id.rawValue]?.window
    }
}

extension AndroidBackend: AppTargetSelecting {
    @discardableResult
    public func selectApp(_ appID: String, on id: DeviceID) -> Bool {
        selectApp(appID, on: id.rawValue)
    }

    public func selectedApp(on id: DeviceID) -> String? {
        appScopes[id.rawValue]?.target
    }
}

private extension Set {
    var onlyElement: Element? { count == 1 ? first : nil }
}

/// Set by an input session around its foreground check, so every input step on a phone reads the front app again.
enum AndroidForegroundCheck {
    @TaskLocal static var beforeInput = false
}

/// The apps a phone's allowance permits, already narrowed by any managed `allowedBundleIDs` ceiling.
public struct AndroidAppScope: Equatable, Sendable {
    public let permitted: Set<String>
    public let managedCeiling: Set<String>?
    /// True for a phone allowed for any app: each command names its one app.
    public let needsTarget: Bool
    /// The one app this command drives; any other app in front is refused.
    public var target: String?
    /// A test device: every app, the launcher and system windows, with no front-app check.
    public let wholeDevice: Bool

    public init(permitted: Set<String>, managedCeiling: Set<String>?, needsTarget: Bool = false, target: String? = nil, wholeDevice: Bool = false) {
        self.permitted = permitted
        self.managedCeiling = managedCeiling
        self.needsTarget = needsTarget
        self.target = target
        self.wholeDevice = wholeDevice
    }
}
