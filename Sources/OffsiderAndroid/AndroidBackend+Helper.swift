import Foundation
import OffsiderCore

extension AndroidBackend {
    /// How this command reads `serial`'s screen, chosen once: the helper, else uiautomator, announced on the first screen read.
    func treeSource(for serial: String, announcingFallback: Bool = true) async throws -> AndroidTreeSource {
        if let chosen = treeSources[serial] {
            if announcingFallback { announceFallback(chosen, on: serial) }
            return chosen
        }
        try await host.claimDevice(serial)
        let mode = try AndroidTreeMode.mode(host: host)
        let warm = try mode != .uiautomator && keepsHelperWarm(serial)
        if !warm {
            await stopWarmHelper(serial)
        }
        let chosen: AndroidTreeSource
        if mode == .uiautomator {
            chosen = .uiautomator(.forcedOff)
        } else {
            try await prepare()
            do {
                chosen = .helper(try await startHelper(serial))
            } catch HelperStartFailure.unavailable(let reason) {
                guard mode == .auto else {
                    throw AndroidError.helperUnavailableForced(serial, reason: reason)
                }
                chosen = .uiautomator(reason)
            }
        }
        treeSources[serial] = chosen
        if announcingFallback { announceFallback(chosen, on: serial) }
        return chosen
    }

    private func announceFallback(_ source: AndroidTreeSource, on serial: String) {
        guard case .uiautomator(let reason) = source, reason != .forcedOff, announcedFallbacks.insert(serial).inserted else { return }
        log(.warning, AndroidTreeSource.fallbackWarning(serial: serial, reason: reason))
    }

    /// For `type --replace`: one `setText` on the focused field, else `.useKeys` (with a warning unless uiautomator was forced).
    func replaceFocusedText(_ text: String, on serial: String) async throws -> TextReplacement {
        let session: HelperSession
        switch try await treeSource(for: serial, announcingFallback: false) {
        case .helper(let running):
            session = running
        case .uiautomator(.forcedOff):
            return .useKeys(warning: nil)
        case .uiautomator(let reason):
            return .useKeys(warning: "type --replace could not use the UiAutomation helper on \(serial) (\(reason)), so Offsider clears the field with Ctrl+A and Delete, then types.")
        }
        let refusal: String
        var field: AndroidFieldInfo?
        do {
            let result = try await session.setText(text)
            log(.debug, "The helper set the text of \(result.className ?? "the focused field") on \(serial)")
            if let length = result.length, length < text.utf16.count {
                return .replacedWrongLength(field: AndroidFieldInfo(className: result.className, resourceId: result.resourceId, inputType: result.inputType))
            }
            return .replaced
        } catch let error as HelperErrorBody {
            switch error.code {
            case "no-focus": throw AndroidError.noFocusedField(serial)
            case "not-editable": throw AndroidError.fieldNotEditable(serial, className: error.className, resourceId: error.resourceId)
            default:
                refusal = error.message
                if error.className != nil || error.resourceId != nil {
                    field = AndroidFieldInfo(className: error.className, resourceId: error.resourceId, inputType: error.inputType)
                }
            }
        } catch let error as HelperProtocolError {
            refusal = error.detail
        } catch HelperStartFailure.busy {
            throw await busyError(serial)
        }
        let named = field.map { " (\($0.description))" } ?? ""
        return .useKeys(warning: "The focused field on \(serial)\(named) does not accept replacement text (\(refusal)), so Offsider clears it with Ctrl+A and Delete, then types.", field: field)
    }

    /// The focused field's text, class and id and whether it is a password field, from the running helper's tree; nil without a helper.
    func focusedFieldReading(_ serial: String) async -> FocusedFieldReading? {
        guard let session = runningHelper(for: serial) else { return nil }
        do {
            let roots = try await helperRoots(serial, session: session).roots
            guard let focused = roots.flatMap({ $0.flattened() }).first(where: { $0.state.focused == true && $0.role.isTextInput }),
                  case .android(let native) = focused.native else { return nil }
            return FocusedFieldReading(
                text: focused.isSecure ? nil : native.text ?? "",
                secure: focused.isSecure,
                field: AndroidFieldInfo(className: native.className, resourceId: native.resourceId)
            )
        } catch {
            log(.debug, "Could not read the focused field on \(serial): \((error as? AndroidError)?.message ?? error.localizedDescription)")
            return nil
        }
    }

    /// The running helper's `paste` into `field` only; nil when there is no helper, it has no such op or it refused for another reason.
    func pasteIntoFocusedField(_ serial: String, expecting field: AndroidFieldInfo) async throws -> HelperTextResult? {
        guard let session = runningHelper(for: serial) else { return nil }
        do {
            return try await session.paste(expecting: field)
        } catch let error as HelperErrorBody {
            if error.code == "focus-moved" {
                throw AndroidError.pasteFocusMoved(serial, expected: field, focused: AndroidFieldInfo(className: error.className, resourceId: error.resourceId, inputType: error.inputType))
            }
            log(.debug, "The helper could not paste on \(serial): \(error.code): \(error.message)")
            return nil
        }
    }

    /// The helper for input, started if needed under the tree's rules; when not `required`, a busy or unavailable helper is nil.
    func helperForInput(_ serial: String, required: Bool) async throws -> HelperSession? {
        let source: AndroidTreeSource
        do {
            source = try await treeSource(for: serial, announcingFallback: false)
        } catch let error as AndroidError where !required && (error.kind == .helperBusy || error.kind == .helperUnavailable) {
            log(.debug, "Input on \(serial) goes through `input`: \(error.message)")
            return nil
        }
        switch source {
        case .helper(let session):
            return session
        case .uiautomator(let reason):
            guard !required else { throw AndroidError.helperUnavailableForInput(serial, reason: reason) }
            return nil
        }
    }

    /// The helper for a password or unlock code, started if needed; anything else is `helper_unavailable`, before anything is typed.
    func helperForSecret(_ serial: String) async throws -> HelperSession {
        if try AndroidInputPolicy.policy(host: host) == .input {
            throw AndroidError.secretNeedsHelper(serial, reason: "\(AndroidInputPolicy.variable) is input")
        }
        let source: AndroidTreeSource
        do {
            source = try await treeSource(for: serial, announcingFallback: false)
        } catch let error as AndroidError where error.kind == .helperBusy || error.kind == .helperUnavailable {
            throw AndroidError.secretNeedsHelper(serial, reason: error.kind == .helperBusy ? "another UiAutomation client holds it" : "it could not start")
        }
        switch source {
        case .helper(let session): return session
        case .uiautomator(let reason): throw AndroidError.secretNeedsHelper(serial, reason: reason.description)
        }
    }

    /// The helper this command already started on `serial`, for callers that must never start one.
    /// Closes this command's helper on `id`, freeing the UiAutomation slot on a phone; the next tree read chooses a source again.
    public func releaseTreeReads(on id: DeviceID) async {
        guard case .helper(let session) = treeSources.removeValue(forKey: id.rawValue) else { return }
        await session.close()
    }

    func runningHelper(for serial: String) -> HelperSession? {
        guard case .helper(let session) = treeSources[serial] else { return nil }
        return session
    }

    /// The running helper's `display` when no dump has measured the screen yet; nil leaves it to the shell probe.
    func helperGeometry(_ serial: String) async throws -> AndroidDisplayGeometry? {
        guard let session = runningHelper(for: serial), session.display == nil else { return nil }
        do {
            return AndroidDisplayGeometry(display: try await session.refreshDisplay())
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log(.debug, "The helper on \(serial) could not read the display (\(error)); probing it instead")
            return nil
        }
    }

    /// One dump mapped to dp; a dump with no app window is read once more after 500 ms, unless the first already waited seconds on it, then `noWindow`.
    /// `everyView` adds views not important for accessibility, and leaves the session's node index as the last plain read set it.
    func helperRoots(_ serial: String, session: HelperSession, everyView: Bool = false) async throws -> (
        roots: [UINode], truncated: Bool, windows: [UIWindowInfo], hidden: Int?, namedHidden: [UITreeContext.HiddenBranch]?, toasts: [UIToast]?
    ) {
        var options = HelperDumpOptions(notImportant: everyView)
        options.toasts = everyView ? nil : toastScope(serial)
        var dump = try await helperDump(serial, session: session, options: options)
        if HelperTreeMapping.appWindow(in: dump) == nil {
            guard !dump.waitedOnSilentWindow else {
                log(.debug, "The app's window on \(serial) gave no tree in \(dump.walkMs ?? 0) ms, so it is not read again")
                throw AndroidError.noWindow(serial)
            }
            log(.debug, "The helper found no window on \(serial); reading the screen again")
            try await host.sleep(.milliseconds(500))
            dump = try await helperDump(serial, session: session, options: options)
            guard HelperTreeMapping.appWindow(in: dump) != nil else {
                throw AndroidError.noWindow(serial)
            }
        }
        let geometry: AndroidDisplayGeometry
        if let measured = AndroidDisplayGeometry(display: dump.display) {
            geometries[serial] = measured
            geometry = measured
        } else {
            geometry = try await self.geometry(for: serial)
        }
        if dump.truncated, warnedAboutTruncation.insert(serial).inserted {
            log(.warning, AndroidTreeSource.truncationWarning(serial: serial, cutForTime: dump.cutForTime))
        }
        let mapped = host.timing.measure(.treeMap) {
            HelperTreeMapping.roots(from: dump, scale: geometry.scale, pid: session.ready.pid)
        }
        if !everyView { session.remember(mapped.index) }
        return (
            mapped.roots, dump.truncated, HelperTreeMapping.windows(from: dump, scale: geometry.scale), dump.skippedInvisible,
            HelperTreeMapping.hiddenBranches(from: dump, scale: geometry.scale), HelperTreeMapping.toasts(from: dump, pid: session.ready.pid)
        )
    }

    /// Whose toasts a read may list, so the helper drops every other app's before its reply: the command's app, else on a phone
    /// the allowed app the foreground check just passed (or the only one pinned), else the app window the dump reads; nil lists none.
    func toastScope(_ serial: String) -> String? {
        let scope = appScopes[serial]
        if let target = scope?.target { return target }
        guard DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice, scope?.wholeDevice != true else { return HelperDumpOptions.frontApp }
        if let checked = foregroundChecks[serial]?.package, scope?.permitted.contains(checked) == true { return checked }
        return scope.flatMap { $0.permitted.count == 1 ? $0.permitted.first : nil }
    }

    /// Marks windows that may be the copy preview after one read of every window on an emulator; a phone (reads kept to its app) or a failed read marks them all.
    func markCopyPreview(in tree: inout UITree, serial: String) async {
        guard var windows = tree.windows else { return }
        let candidates = Set(CopyPreview.candidates(in: windows).map(\.id))
        guard !candidates.isEmpty else { return }
        var found = candidates
        if phones[serial] == nil, HelperBrokerSettings.isEmulatorSerial(serial), case .helper(let session)? = try? await treeSource(for: serial),
           let dump = try? await helperDump(serial, session: session, options: HelperDumpOptions(windows: "all", idleQuietMs: 0, idleTimeoutMs: 0)) {
            found = Set(dump.windows.filter { window in candidates.contains(window.id) && (window.root.map(HelperTreeMapping.isCopyPreview) ?? true) }.map(\.id))
        }
        for index in windows.indices where found.contains(windows[index].id) {
            windows[index].copyPreview = true
        }
        tree.windows = windows
    }

    /// The helper's dump reply as it arrived, without its `id` and `ok`; uiautomator has no such reply.
    public func rawAccessibilitySource(for id: DeviceID) async throws -> Data {
        let serial = id.rawValue
        guard case .helper(let session) = try await treeSource(for: serial) else {
            throw AndroidError.helperFailed(serial, message: "the raw tree needs the UiAutomation helper, which is not running")
        }
        return try await session.rawDump()
    }

    /// `ACTION_SET_PROGRESS` on `node` from this command's latest dump; a node that moved since is `.stale`.
    public func setRangeValue(_ fraction: Double, of node: UINode, on id: DeviceID) async throws -> RangeActionOutcome {
        let serial = id.rawValue
        let session: HelperSession
        switch try await treeSource(for: serial) {
        case .helper(let running): session = running
        case .uiautomator(let reason): throw AndroidError.sliderNeedsHelper(serial, reason: reason)
        }
        guard let index = session.index, index.pid == session.ready.pid,
              let entry = index.entries.first(where: { $0.node == node }) else {
            log(.debug, "The slider is not in the latest helper dump of \(serial)")
            return .stale
        }
        guard let range = entry.range, range.type != "indeterminate", range.min.isFinite, range.max.isFinite, range.max > range.min else {
            return .unsupported(reason: "\(entry.ref.className ?? "the element") reports no range")
        }
        let target = SliderMath.target(fraction: fraction, range: range)
        do {
            _ = try await session.setProgress(entry.ref, value: target.value, expecting: range)
        } catch let error as HelperErrorBody where error.code == "stale-node" {
            log(.debug, "The helper on \(serial) refused a stale slider: \(error.message)")
            return .stale
        } catch let error as HelperErrorBody {
            return .unsupported(reason: error.message)
        } catch let error as HelperProtocolError {
            return .unsupported(reason: error.detail)
        } catch HelperStartFailure.busy {
            throw await busyError(serial)
        }
        return .performed(reachable: target.reachable)
    }

    /// Wakes on the first relevant event after the latest dump; with no helper running, or when the wait fails, sleeps `timeout`.
    public func waitForAccessibilityChange(on id: DeviceID, timeout: Duration) async throws -> Bool {
        let serial = id.rawValue
        if let session = runningHelper(for: serial) {
            do {
                return try await !session.events(waitingUpTo: timeout).isEmpty
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log(.debug, "Waiting for accessibility events on \(serial) failed (\(error)); waiting \(timeout) instead")
            }
        }
        try await host.sleep(timeout)
        return false
    }

    private func helperDump(_ serial: String, session: HelperSession, options: HelperDumpOptions = HelperDumpOptions()) async throws -> HelperDump {
        do {
            return try await session.dump(options)
        } catch HelperStartFailure.busy {
            throw await busyError(serial)
        }
    }

    /// Starts the helper; when the slot is busy with an Offsider helper, waits up to 2 s for it to go and tries once more.
    private func startHelper(_ serial: String) async throws -> HelperSession {
        let dex: HelperDex
        do {
            dex = try host.helperDex()
        } catch let error as HelperDexError {
            log(.debug, "The bundled helper cannot be used: \(error)")
            throw HelperStartFailure.unavailable(HelperUnavailableReason(error))
        }
        let client = try requireClient()
        do {
            return try await openHelper(serial, client: client, dex: dex)
        } catch HelperStartFailure.busy(let detail) {
            log(.debug, "UiAutomation is busy on \(serial): \(detail)")
        }
        var pids = await helperPids(serial)
        guard !pids.isEmpty else {
            throw AndroidError.helperBusy(serial)
        }
        var polls = 0
        while !pids.isEmpty, polls < 8 {
            try await host.sleep(.milliseconds(250))
            polls += 1
            pids = await helperPids(serial)
        }
        if let stale = pids.first {
            throw await warmHelperPid(serial) == stale ? AndroidError.helperBusyWarm(serial) : AndroidError.helperBusy(serial, stalePid: stale)
        }
        do {
            return try await openHelper(serial, client: client, dex: dex)
        } catch HelperStartFailure.busy {
            throw await busyError(serial)
        }
    }

    /// The warm helper when this serial keeps one, else a helper for this command; a broker that cannot be reached or started falls back to the latter.
    private func openHelper(_ serial: String, client: AdbClient, dex: HelperDex) async throws -> HelperSession {
        if try keepsHelperWarm(serial), let broker = brokerClient(serial, dex: dex) {
            do {
                return try await HelperSession.attach(broker, log: log)
            } catch let error as HelperBrokerUnavailable {
                log(.debug, "The warm helper on \(serial) is unavailable (\(error.detail)); starting one for this command")
            }
        }
        return try await HelperSession.start(client: client, serial: serial, dex: dex, log: log, timing: host.timing, toastPackages: heldToastPackages(serial))
    }

    /// On a phone, the only packages whose toasts a helper started for this command holds at all, none when no app is known, so no other app's text is kept in its memory; nil (every package) on an emulator or a test device.
    func heldToastPackages(_ serial: String) -> [String]? {
        guard DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice, appScopes[serial]?.wholeDevice != true else { return nil }
        guard let scope = appScopes[serial] else { return [] }
        if let target = scope.target { return [target] }
        return scope.permitted.sorted()
    }

    /// Emulators keep the helper warm unless `OFFSIDER_ANDROID_SESSION` is off; a USB phone only when it is on.
    func keepsHelperWarm(_ serial: String) throws -> Bool {
        guard host.helperBroker != nil else { return false }
        let isEmulator = phones[serial] == nil && HelperBrokerSettings.isEmulatorSerial(serial)
        return HelperBrokerSettings.keepsWarm(try HelperBrokerSettings.mode(host: host), isEmulator: isEmulator)
    }

    /// How long `serial`'s warm helper may stay idle: what the environment asks for, held to the limit on a phone in personal use, or one no policy vouches for.
    func warmIdleSeconds(_ serial: String) -> Int {
        let testDevice = !DeviceID(rawValue: serial, platform: .android).isPhysicalAndroidDevice || appScopes[serial]?.wholeDevice == true
        return min(HelperBrokerSettings.idleSeconds(host.environment), SessionIdleOption.limit(.android, testDevice: testDevice))
    }

    func brokerClient(_ serial: String, dex: HelperDex) -> HelperBrokerClient? {
        guard let broker = host.helperBroker else { return nil }
        do {
            return try HelperBrokerClient(
                serial: serial, dexSha256: dex.sha256, idleSeconds: warmIdleSeconds(serial), host: broker, log: log,
                timing: host.timing
            )
        } catch {
            log(.debug, "The warm helper cannot serve \(serial): \(error)")
            return nil
        }
    }

    /// How long a command that reads another way waits for the warm helper to finish serving others before it stops it.
    static let warmHelperFreeWait: Duration = .seconds(2)

    /// Stops Offsider's own warm helper on `serial` once no other command uses it, so this command finds the UiAutomation slot free.
    func stopWarmHelper(_ serial: String) async {
        guard let socket = host.warmHelperSocket(for: serial), UnixSocket.answers(socket) else { return }
        switch await HelperBrokerClient.stopWhenFree(at: socket, wait: Self.warmHelperFreeWait) {
        case .stopped: log(.debug, "Stopped the warm helper on \(serial), which this command does not use")
        case .inUse: log(.debug, "The warm helper on \(serial) is serving another command, so this one leaves it running")
        case .stillServing: log(.debug, "The warm helper on \(serial) did not stop when asked")
        }
    }

    /// The device pid of the warm helper on `serial`, read without counting as use.
    private func warmHelperPid(_ serial: String) async -> Int32? {
        guard let socket = host.warmHelperSocket(for: serial) else { return nil }
        return await HelperBrokerClient.status(at: socket)?.helperPid
    }

    private func busyError(_ serial: String) async -> AndroidError {
        if let pid = await helperPids(serial).first {
            return await warmHelperPid(serial) == pid ? .helperBusyWarm(serial) : .helperBusy(serial, stalePid: pid)
        }
        return .helperBusy(serial)
    }

    /// Offsider helpers running on `serial`, by their process name; never killed here, as another command may own them.
    private func helperPids(_ serial: String) async -> [Int32] {
        guard let result = try? await requireClient().shell("pidof \(HelperLauncher.processName)", on: serial, timeout: .seconds(2)) else {
            return []
        }
        return result.stdoutText.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }
}

extension AndroidBackend: RawAccessibilitySource {}
