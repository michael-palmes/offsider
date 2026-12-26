import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore
import Synchronization

struct Type: AsyncParsableCommand, VerifiableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Type text by entering a sequence of characters.",
        discussion: """
        Input Methods:
        1. Direct text: offsider type "Hello World" --device DEVICE_ID
        2. From stdin: echo "Hello World!" | offsider type --stdin --device DEVICE_ID
        3. From file: offsider type --file text.txt --device DEVICE_ID (a regular UTF-8 file of at most 64 KiB;
           files under ~/.ssh, ~/.aws, ~/.config and similar, and names such as .env or id_rsa, need --allow-path, which a person confirms at a terminal with Touch ID or the password)

        Focus: with no named field, text is typed only when a text field has focus (or a keyboard shows); otherwise
        nothing is sent (exit 1, no_focused_field), since keys that reach no field can act as app shortcuts, and a
        React Native dev build reloads on r. Tap the field first, or name it with --into-id. On an iOS simulator a
        focused field the tree leaves out is found by reading points on the screen. On Android, a real editor hidden
        from accessibility, with its keyboard up, needs --unlisted-field.

        Password fields: text given as an argument is refused (exit 64, secure_field_argument) when the field it
        names with --into-id, --into-label or --into-label-contains, or the field with focus, is a password field;
        use `offsider login`, or --stdin. While record-video or stream-video records the device, --stdin and --file
        text is refused (exit 8, device_busy) when a password field is on screen or the screen cannot be read. On a
        physical iPhone or iPad, a password field takes only US keyboard text through the session broker, since XCTest
        logs what it types: other text, --replace, or no broker (Xcode 26, no desktop login) exits 1, secure_paste_refused.

        Replacing a field's text:
        • offsider type --replace "new text" --device DEVICE_ID sets the focused field to exactly "new text"
        • offsider type --replace "" --device DEVICE_ID clears it
        
        Examples:
        • Simple text: offsider type "Hello World" --device DEVICE_ID
        • With spaces: offsider type "Hello, how are you?" --device DEVICE_ID
        • Special characters: offsider type 'Hello!' --device DEVICE_ID
        
        Shell Escaping Tips:
        • Use double quotes for text with spaces: "Hello World"
        • Use single quotes for text with special characters: 'Hello!'
        • For complex text or automation, prefer --stdin or --file methods
        
        Character Support:
        • Only US keyboard characters are supported via HID keycodes
        • Supported: A-Z, a-z, 0-9, and symbols: !@#$%^&*()_+-={}[]|\\:";'<>?,./`~
        • Not supported: International characters (£€¥), accented letters (éñü), etc.
        • This is a limitation of the underlying HID keyboard protocol
        
        Note: iOS may apply smart punctuation spacing to some characters. On an iOS simulator, keys into a React Native
        app go 30 ms apart, so a field that sets its text from each change keeps up. After the keys the field they
        went to is read back: text that reached it but is not all there, in order, is typed once more (in a React
        Native app one key at a time, each waiting until the field holds it), and a field that still differs, or
        never changed, exits 5 (text_not_accepted). A password field is never read, and text ending in Return is
        not judged. A USB iPhone or iPad does the same for US keyboard text, --replace included: its keys go 30 ms
        apart through the session broker in every app, and the field is read back through the runner.

        Typing into a named field:
        • offsider type --into-id email-field --replace "a@b.c" --device DEVICE_ID taps the field, waits up to 2 s
          until it has focus, then types; no text is sent when it never does (exit 5, focus_not_confirmed), and
          nothing at all when the keyboard covers the field (exit 1, target_under_keyboard). --into-label works the
          same by label, and --into-label-contains by part of a label. With several matches, --nth <n> or --topmost
          chooses, as they do for tap. On iOS, a control that never reports focus, as a button over a hidden
          one-time-code input does not, counts once the keyboard has risen after the tap and the control is still
          listed.
        • --require-focus-id email-field types only when that field already has focus (exit 2, focus_mismatch,
          otherwise).
        • On a physical iPhone or iPad, --app <bundle-id> names the app whose field these find and the text goes to.

        Android emulators: printable ASCII, newlines and tabs are typed as key events. Text with any other
        character needs the emulator's gRPC endpoint. --replace sets the text in one accessibility action
        (any Unicode, no gRPC needed); a trailing newline is then pressed as Return.
        On Android nothing is typed while a field inside the keyboard has focus, such as Gboard's stylus
        handwriting tutorial (exit 2, focus_mismatch). After the keys, the field they went to (the named one, else
        the one with focus) is read back, and text that did not reach it exits 5 (text_not_accepted). --replace
        works past the tutorial.

        With --verify, the field is read back after a change, on iOS first as without it, so keys a busy field dropped
        are typed once more, one at a time; one that still does not hold the text sent, in order, exits 5 and nothing
        more is sent. It is compared in process, so a masked field says only match or mismatch. A formatter's
        separators and capitals still pass.
        """
    )
    
    @Argument(help: "The text to type. Use quotes for text with spaces or special characters.")
    var text: String?
    
    @Flag(name: .customLong("stdin"), help: "Read text from standard input.")
    var useStdin: Bool = false
    
    @Option(name: .customLong("file"), help: "Read text from the specified file (UTF-8, at most 64 KiB).")
    var inputFile: String?

    @Flag(name: .customLong("allow-path"), help: "Let --file read a file in a folder or with a name that usually holds secrets, such as ~/.ssh or .env; a person confirms the path at a terminal with Touch ID or the password.")
    var allowPath = false

    @Flag(name: .customLong("replace"), help: "Replace the focused field's text instead of adding to it (an empty TEXT clears it).")
    var replace = false

    @Option(name: .customLong("into-id"), help: ArgumentHelp("Tap the field with this describe-ui id and wait until it has focus before typing; nothing is typed if it never does.", valueName: "id"))
    var intoID: String?

    @Option(name: .customLong("into-label"), help: ArgumentHelp("Like --into-id, for the field with this label.", valueName: "text"))
    var intoLabel: String?

    @Option(name: .customLong("into-label-contains"), help: ArgumentHelp("Like --into-id, for the field whose label holds this text, in the same case.", valueName: "text"))
    var intoLabelContains: String?

    @Option(name: .customLong("require-focus-id"), help: ArgumentHelp("Type only when the field with this id already has focus; exit 2 otherwise.", valueName: "id"))
    var requireFocusID: String?

    @Option(name: .customLong("nth"), help: ArgumentHelp("With several on-screen matches for the field, use the nth in tree order (1-based) instead of failing as ambiguous.", valueName: "n"))
    var nth: Int?

    @Flag(name: .customLong("topmost"), help: "With several on-screen matches for the field, use the one drawn on top, as tap --topmost does.")
    var topmost = false

    @Flag(name: .customLong("unlisted-field"), help: "Type though the keyboard is up for a field the screen does not list, as a real editor hidden from accessibility is. Android only: an app's own keypad looks the same and ignores keys, so check with --verify.")
    var unlistedField = false
    
    @OptionGroup
    var verification: VerificationOptions

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    func validate() throws {
        let sourceCount = [text != nil, useStdin, inputFile != nil].filter { $0 }.count
        if sourceCount > 1 {
            throw ValidationError("Please specify only one input source: text argument, --stdin, or --file.")
        }

        if sourceCount == 0 {
            throw ValidationError("No input provided. Provide text as argument, or use --stdin, or --file.")
        }
        if allowPath, inputFile == nil {
            throw ValidationError("--allow-path applies only to --file.")
        }
        let focusOptions = [intoID != nil, intoLabel != nil, intoLabelContains != nil, requireFocusID != nil].filter { $0 }.count
        if focusOptions > 1 {
            throw ValidationError("Use only one of --into-id, --into-label, --into-label-contains or --require-focus-id.")
        }
        for (name, value) in [("--into-id", intoID), ("--into-label", intoLabel), ("--into-label-contains", intoLabelContains), ("--require-focus-id", requireFocusID)] {
            if let value, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ValidationError("\(name) must not be empty.")
            }
        }
        if nth != nil || topmost {
            guard intoQuery != nil else {
                throw ValidationError("--nth and --topmost choose among --into-id, --into-label or --into-label-contains matches.")
            }
            guard nth == nil || !topmost else {
                throw ValidationError("Use only one of --nth or --topmost.")
            }
            if let nth, nth < 1 {
                throw ValidationError("--nth must be 1 or more; got \(nth).")
            }
        }
        if unlistedField, focusOptions > 0 {
            throw ValidationError("--unlisted-field is for a field the screen does not list, so it takes no --into-* or --require-focus-id.")
        }
    }

    var intoQuery: AccessibilityQuery? {
        SelectorQuery.make(id: intoID, label: intoLabel, labelContains: intoLabelContains, value: nil)
    }

    static let focusTimeout: TimeInterval = 2
    static let focusPoll: Duration = .milliseconds(250)

    /// What `ensureFocus` learnt: the password-field verdict of a read with no tap after it, for the input session to reuse, and the last tree it read.
    struct FocusCheck {
        var secure: KnownSecureFocus?
        var tree: UITree?
        /// `tree`, when no tap came before it, so the verifier need not read the same screen again.
        var untappedTree: UITree?
        /// The field the text goes into, as read before it went; nil when none could be named.
        var field: UINode?
    }

    /// `--into-*` taps the field and waits for focus, `--require-focus-id` checks it, and plain text needs one; each throws before sending.
    @MainActor
    @discardableResult
    func ensureFocus(
        backend: any DeviceBackend,
        device: DeviceID,
        logger: OffsiderLogger,
        clock: PollClock = .live,
        warn: @MainActor (String) -> Void = { Console.current.notice(.warning(InputPersonView.sentence($0), agent: $0)) },
        beforeTap: @MainActor (UITree) async throws -> Void = { _ in },
        refusingSecureTarget secureRefusal: CLIError? = nil,
        tap: @MainActor (InputEvent) async throws -> Void
    ) async throws -> FocusCheck {
        let simulator = device.platform == .ios && !device.isPhysicalIOSDevice
        // On iOS a keyboard that rises after the tap can stand for focus: a control over a hidden input, as a one-time-code entry is, never reports it.
        let keyboardRule = device.platform == .ios
        guard requireFocusID != nil || intoQuery != nil else {
            return try await Self.checkTextFocus(
                readTree: { try await DeviceWatchdog.make().guardingInputRead(of: device) { try await backend.accessibilityTree(for: device) } }, device: device, clock: clock, warn: warn, refusingSecureTarget: secureRefusal,
                hitTester: backend as? any PointHitTesting, unlistedField: unlistedField, replacing: replace, adb: Self.adbPath(of: backend)
            )
        }
        if let requireFocusID {
            let tree = try await backend.accessibilityTree(for: device)
            var focused = Self.focusedField(in: tree)
            if focused == nil, let swept = await Self.sweptField(in: tree, hitTester: backend as? any PointHitTesting, device: device) { focused = swept }
            guard focused?.normalizedID == requireFocusID else {
                let viewport = tree.viewport
                throw CLIError(
                    errorDescription: focused.map { "--require-focus-id '\(requireFocusID)' does not have focus; \(MatchSummary($0, viewport: viewport).text) does. No text was typed." }
                        ?? "--require-focus-id '\(requireFocusID)' does not have focus, and no field does. No text was typed.",
                    reason: .focusMismatch,
                    hint: "offsider type --into-id \(requireFocusID) --device \(device.rawValue)",
                    candidates: focused.map { [MatchSummary($0, viewport: viewport).failureCandidate] } ?? []
                )
            }
            if let secureRefusal, focused?.isSecure == true { throw secureRefusal }
            if !replace, let keyboard = TextFocus.keyboardHoldingFocus(in: tree) {
                throw Self.keyboardFocusRefusal(keyboard, target: namedField, device: device, adb: Self.adbPath(of: backend))
            }
            return FocusCheck(tree: tree, untappedTree: tree, field: focused)
        }
        guard let query = intoQuery else { return FocusCheck() }
        var cover = TapCover(override: "tap the field with `offsider tap --allow-covered` and type without --into-id", stopFlag: nil, disabledOverride: nil)
        cover.query = query
        let polled = try await AccessibilityPoller.resolveWithPolling(
            query: query, on: backend, device: device, waitTimeout: 0, pollInterval: 0.25,
            settle: .guarded(record: await TreeCache.load(for: device, backend: backend)),
            pick: nth != nil || topmost ? Tap.matchPicker(nth: nth, topmost: topmost, elementType: nil, allowOffscreen: false, query: query, backend: backend, device: device) : nil,
            coverCheck: { resolution, tree in
                try await Tap.withKeyboardAdvice({
                    try await cover.check(resolution, selector: query.selectorDescription, tree: tree, backend: backend, device: device)
                }, selector: query.selectorDescription, at: resolution.point, device: device, tree: tree)
            },
            logger: logger
        )
        let field = polled.value.matched ?? polled.value.target
        if let secureRefusal, field?.isSecure == true || polled.value.target?.isSecure == true { throw secureRefusal }
        let point = try await backend.deviceCoordinates(for: [polled.value.point], tree: polled.tree, on: device)[0]
        let keyboardAlreadyUp = keyboardRule && TextFocus.hasKeyboard(polled.tree)
        try await beforeTap(polled.tree)
        try await tap(.tapAt(x: point.x, y: point.y))
        let deadline = clock.now() + Self.focusTimeout
        var last: UITree?
        repeat {
            try await clock.sleep(Self.focusPoll)
            if let plain = try? await backend.accessibilityTree(for: device) {
                // A field only a gap fill found can only show its focus there.
                let tree = polled.tree.filledFromGaps == nil ? plain : await backend.withGapsFilled(plain, on: device)
                last = tree
                if let proof = Self.focusProof(field, query: query, in: tree, keyboardOnly: keyboardRule && !keyboardAlreadyUp) {
                    if !replace, let keyboard = TextFocus.keyboardHoldingFocus(in: tree) {
                        throw Self.keyboardFocusRefusal(keyboard, target: namedField, device: device, adb: Self.adbPath(of: backend))
                    }
                    logger.info().log("\(query.selectorDescription) has focus")
                    // The field a device's keyboard rose for is not listed, so it may be a password field.
                    return FocusCheck(secure: proof == .keyboard && !simulator ? .unknown : nil, tree: tree, field: field)
                }
            }
        } while clock.now() < deadline
        // A tree that names no focused element at all cannot tell which field the tap focused, which is not enough for a secret.
        if simulator, keyboardAlreadyUp, !InputSecrecy.isSecret, let last, !last.roots.flatMap({ $0.flattened() }).contains(where: { $0.state.focused == true }) {
            warn("the keyboard was already up, so the iOS simulator cannot confirm which field has focus; check with assert --has-value.")
            logger.info().log("Tapped \(query.selectorDescription); focusCheck: unproven")
            return FocusCheck(tree: last, field: field)
        }
        let noKeyboard = !keyboardRule || keyboardAlreadyUp ? "" : simulator
            ? " (no keyboard appeared, and the field does not report focus; with the simulator's hardware keyboard connected, no keyboard shows)"
            : " (no keyboard appeared, and the field does not report focus)"
        throw CLIError(
            errorDescription: "Tapped \(query.selectorDescription), but it did not take focus within \(Int(Self.focusTimeout)) s\(noKeyboard). No text was typed.",
            reason: .focusNotConfirmed,
            hint: CommandScope.current.describeHint(device: device.rawValue)
        )
    }

    /// Why a read said no rather than failed: the app in front, a system prompt, a lock, a pulled cable or the allowance. Keys sent after one would go where the read was kept from.
    static let readRefusals: Set<FailureReason> = [.appNotAllowed, .systemPromptInFront, .deviceLocked, .deviceNotWired, .deviceNotAllowed, .usage]

    static func isRefusal(_ error: any Error) -> Bool {
        error.isOtherAppInFront || ((error as? any OffsiderFailure)?.reason).map(readRefusals.contains) == true
    }

    /// Nothing goes out unless a field has focus; with no tree to read, Android (whose input still checks for a password field) and a physical iPhone warn and send, but a read that was refused stops the text with its refusal.
    @MainActor
    static func checkTextFocus(
        readTree: @MainActor () async throws -> UITree,
        device: DeviceID,
        clock: PollClock,
        warn: @MainActor (String) -> Void,
        refusingSecureTarget secureRefusal: CLIError?,
        keys: Bool = false,
        hitTester: (any PointHitTesting)? = nil,
        unlistedField: Bool = false,
        replacing: Bool = false,
        adb: String? = nil
    ) async throws -> FocusCheck {
        var tree: UITree
        do {
            tree = try await readTree()
        } catch where (device.platform == .android || device.isPhysicalIOSDevice) && !isRefusal(error) {
            warn("Offsider could not read the screen to check that a field has focus, so the \(keys ? "keys" : "text") went out unchecked.")
            return FocusCheck(secure: secureRefusal == nil ? nil : .unknown)
        }
        // Points on the screen can show a focused field the tree leaves out; a field a tap has just focused can take a moment to say so, so a read still follows a slow sweep.
        let deadline = clock.now() + focusTimeout / 2
        let swept = TextFocus.read(tree).takesText ? nil : await sweptField(in: tree, hitTester: hitTester, device: device)
        var readAgain = false
        while swept == nil, !TextFocus.read(tree).takesText, !readAgain || clock.now() < deadline {
            readAgain = true
            try await clock.sleep(focusPoll)
            guard let next = try? await readTree() else { break }
            tree = next
        }
        let secure = swept?.isSecure ?? (tree.secureFocus == .secureFocused)
        if let secureRefusal, secure { throw secureRefusal }
        // An accessibility set-text reaches the app's field whatever the keyboard holds.
        if !replacing, let keyboard = TextFocus.keyboardHoldingFocus(in: tree) {
            throw keyboardFocusRefusal(keyboard, target: nil, device: device, keys: keys, adb: adb)
        }
        let focus = TextFocus.read(tree)
        guard focus.takesText || swept != nil else {
            // The field is hidden, so it may be a password field: the input session treats it as one it could not read.
            if unlistedField, case .unlisted = focus { return FocusCheck(secure: .unknown, tree: tree, untappedTree: tree) }
            throw noFocusRefusal(focus, in: tree, device: device, keys: keys)
        }
        var field = swept
        if case .field(let focused) = focus { field = focused }
        return FocusCheck(secure: secure ? .secure : .notSecure, tree: tree, untappedTree: tree, field: field)
    }

    /// The longest a sweep holds a command; a slower one finds nothing, as an unread point does.
    static let sweepLimit: TimeInterval = 6

    /// The focused text field at a point on an iOS simulator's screen, whose hit-test sees what the tree may leave out and answers only with what is in front.
    @MainActor
    static func sweptField(in tree: UITree, hitTester: (any PointHitTesting)?, device: DeviceID) async -> UINode? {
        guard let hitTester, device.platform == .ios, !device.isPhysicalIOSDevice else { return nil }
        var screen = tree.viewport
        if screen == nil, let size = try? await hitTester.screenSize(for: device) {
            screen = UIFrame(x: 0, y: 0, width: size.width, height: size.height)
        }
        guard let screen else { return nil }
        return await Timings.measure("focus-sweep") {
            // One turn for the whole sweep, so a wait for another command's read is no part of its limit.
            try? await hitTester.inOneTurn(on: device) {
                try await DoctorProbes.withTimeout(sweepLimit, operation: "Reading the screen for a focused field") { @MainActor () -> UINode? in
                    for round in FocusSweep.rounds(in: screen) {
                        if let field = await firstFocusedField(at: round, hitTester: hitTester, device: device) { return field }
                    }
                    return nil
                }
            }
        }
    }

    /// Reads all at once, as one at a time is slower; the round finishes even after a find. A failed read leaves its point out.
    @MainActor
    private static func firstFocusedField(at points: [UIPoint], hitTester: any PointHitTesting, device: DeviceID) async -> UINode? {
        await withTaskGroup(of: UINode?.self) { group in
            for point in points {
                group.addTask { @MainActor in
                    ((try? await hitTester.quickHitTest(at: point, on: device)) ?? nil).flatMap(FocusSweep.focusedField(in:))
                }
            }
            for await field in group {
                if let field {
                    group.cancelAll()
                    return field
                }
            }
            return nil
        }
    }

    /// Keys with no field to take them can reach the app as shortcuts: a React Native dev build reloads on r.
    @MainActor
    static func noFocusRefusal(_ focus: TextFocus, in tree: UITree, device: DeviceID, keys: Bool = false) -> CLIError {
        let sent = keys ? "pressed no keys" : "typed nothing"
        let what: String
        var fix = "Tap the field first, or use `offsider type --into-id <id>`."
        switch focus {
        case .notEditable(let node):
            what = "Input focus is on \(MatchSummary(node, viewport: tree.viewport).text), which takes no text (an app's own keypad takes taps, not keys)"
        case .unlisted:
            what = "The keyboard is up, but no text field the screen lists has focus"
            fix = "An app's own keypad takes taps: tap its keys. For a real field the screen hides, use `offsider type --unlisted-field`."
        case .beneath(let node):
            what = "Input focus is on \(MatchSummary(node, viewport: tree.viewport).text), which a page covers"
            fix = "Go back to that page, or tap a field on this one first."
        default:
            what = "No text field has focus"
        }
        return CLIError(
            errorDescription: "\(what), so Offsider \(sent): keys that reach no field can act as app shortcuts, and a React Native dev build reloads on r. \(fix)",
            reason: .noFocusedField,
            hint: CommandScope.current.describeHint(device: device.rawValue)
        )
    }

    /// A field inside the keyboard holds input focus, as Gboard's stylus handwriting tutorial does, so keys would never reach the app; nothing has been sent.
    @MainActor
    static func keyboardFocusRefusal(_ keyboard: UINode, target: String?, device: DeviceID, keys: Bool = false, adb: String? = nil) -> CLIError {
        let name = keyboard.normalizedLabel ?? "the keyboard"
        let fix: String
        switch (keys, device.isPhysicalAndroidDevice) {
        case (false, false): fix = "Run it again with --replace, which sets the text without keys, or turn stylus handwriting off."
        case (false, true): fix = "Close it on the phone, or run it again with --replace, which sets the text without keys."
        case (true, false): fix = "Turn stylus handwriting off, then retry."
        case (true, true): fix = "Close it on the phone, then retry."
        }
        return CLIError(
            errorDescription: "A text field inside \(name), such as its stylus handwriting tutorial, has input focus, so keys would go there, not to \(target ?? "the app"). Offsider \(keys ? "pressed no keys" : "typed nothing"). \(fix)",
            reason: .focusMismatch,
            hint: stylusHint(device, adb: adb)
        )
    }

    /// Keys into a field left its text as it was: a field inside the keyboard took them, or the app ignored them.
    @MainActor
    static func textNotLandedRefusal(keyboard: UINode?, target: String, device: DeviceID, adb: String? = nil, keys: Bool = false) -> CLIError {
        let sent = keys ? "Pressed the keys into" : "Typed into"
        guard let keyboard else {
            return CLIError(
                errorDescription: "\(sent) \(target), but its text did not change, so the keys went somewhere else or the app ignored them. Check the field, then \(keys ? "press" : "type") what it accepts.",
                reason: .textNotAccepted,
                hint: CommandScope.current.describeHint(device: device.rawValue)
            )
        }
        let name = keyboard.normalizedLabel ?? "the keyboard"
        let fix: String
        switch (keys, device.isPhysicalAndroidDevice) {
        case (false, false): fix = "Run it again with --replace, which sets the text without keys, or turn stylus handwriting off."
        case (false, true): fix = "Close it on the phone, or run it again with --replace, which sets the text without keys."
        case (true, false): fix = "Turn stylus handwriting off, or set the text with `offsider type --replace`."
        case (true, true): fix = "Close it on the phone, or set the text with `offsider type --replace`."
        }
        return CLIError(
            errorDescription: "\(sent) \(target), but its text did not change: a text field inside \(name), such as its stylus handwriting tutorial, took the keys. \(fix)",
            reason: .textNotAccepted,
            hint: stylusHint(device, adb: adb)
        )
    }

    /// On an emulator, the one command that keeps Gboard's stylus tutorial away; a phone's settings stay its owner's.
    @MainActor
    private static func stylusHint(_ device: DeviceID, adb: String?) -> String {
        guard !device.isPhysicalAndroidDevice else { return CommandScope.current.describeHint(device: device.rawValue) }
        let command = adb.map { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-/".contains($0)) } ? $0 : DeviceLeaseRules.shellQuoted($0) } ?? "adb"
        return "\(command) -s \(device.rawValue) shell settings put secure stylus_handwriting_enabled 0"
    }

    /// The SDK's adb by its full path, as it may not be on `PATH`.
    @MainActor
    static func adbPath(of backend: any DeviceBackend) -> String? {
        (backend as? AndroidBackend)?.adbPath
    }

    /// How long keys into a named field on Android may take to show in it, as a React Native field's value lags its keys.
    static let landingTimeout: TimeInterval = 2
    static let landingPoll: Duration = .milliseconds(100)

    /// Gboard's stylus tutorial opens about a second after the tap, too late for the focus check; any change passes unless a keyboard field holds focus, as fields cut and format text.
    @MainActor
    static func confirmLanded(
        _ typed: TypedExpectation, before: String?, target: String, device: DeviceID, clock: PollClock, adb: String? = nil, keys: Bool = false,
        screenMoved: ((UITree) -> Bool)? = nil, readTree: @MainActor () async throws -> UITree
    ) async throws {
        // Tab alone moves focus, and a field may trim spaces.
        guard typed.judged, typed.text.contains(where: { !$0.isWhitespace }) else { return }
        let deadline = clock.now() + landingTimeout
        // A field that selects its text on focus ends unchanged when typed the same text.
        let retyped = (before ?? "") == typed.text
        while true {
            guard let tree = try? await readTree() else {
                guard clock.now() < deadline else { return }
                try await clock.sleep(landingPoll)
                continue
            }
            guard let field = typed.locate(in: tree), !field.isSecure else { return }
            let keyboard = TextFocus.keyboardHoldingFocus(in: tree)
            let unchanged = !retyped && (field.value ?? "") == (before ?? "")
            let partial = keyboard != nil && TypedExpectation.lacksText(typed.text, before: before, after: field.value)
            if unchanged, keyboard == nil, screenMoved?(tree) == true { return }
            guard unchanged || partial else { return }
            guard clock.now() < deadline else { throw textNotLandedRefusal(keyboard: keyboard, target: target, device: device, adb: adb, keys: keys) }
            try await clock.sleep(landingPoll)
        }
    }

    /// The field `--into-*` or `--require-focus-id` names, as receipts write it: `id=email`.
    var namedField: String? {
        intoID.map { "id=\($0)" } ?? intoLabel.map { "label=\($0)" } ?? intoLabelContains.map { "label-contains=\($0)" }
            ?? requireFocusID.map { "id=\($0)" }
    }

    /// The focused field keys went to, as messages name it; nil for none, or a web view, whose page holds the text, not its value.
    static func focusedTarget(_ field: UINode?) -> String? {
        guard let field, field.role.isTextInput else { return nil }
        return field.normalizedID.map { "id=\($0)" } ?? "the focused field"
    }

    /// The focused editable field, else any focused element.
    static func focusedField(in tree: UITree) -> UINode? {
        let focused = tree.roots.flatMap { $0.flattened() }.filter { $0.state.focused == true }
        return focused.first { $0.role.isTextInput } ?? focused.first
    }

    /// What showed that a tapped field took focus: the field itself, or only a keyboard that rose over it.
    enum FocusProof: Equatable {
        case field
        case keyboard
    }

    static func hasFocus(_ field: UINode?, query: AccessibilityQuery, in tree: UITree, keyboardOnly: Bool) -> Bool {
        focusProof(field, query: query, in: tree, keyboardOnly: keyboardOnly) != nil
    }

    /// The field, or a focused field filling most of its frame, has focus; with `keyboardOnly` and no text field focused, a keyboard over the field still there counts.
    static func focusProof(_ field: UINode?, query: AccessibilityQuery, in tree: UITree, keyboardOnly: Bool) -> FocusProof? {
        let nodes = tree.roots.flatMap { $0.flattened() }
        let focused = nodes.filter { $0.state.focused == true }
        let fieldFocused = focused.contains { node in
            if let id = field?.normalizedID { return node.normalizedID == id }
            guard let frame = field?.frame, let focusedFrame = node.frame else { return query.matches(node) }
            return covers(frame, focusedFrame, by: node, query: query)
        }
        if fieldFocused { return .field }
        guard keyboardOnly, !focused.contains(where: { $0.role.isTextInput }) else { return nil }
        let keyboard = TextFocus.hasKeyboard(tree)
        let stillThere = !AccessibilityTargetResolver.candidates(roots: tree.roots, query: query, elementType: nil).onScreen.isEmpty
        return keyboard && stillThere ? .keyboard : nil
    }

    /// A field stacked against another shares a sliver of its frame, so a focused node must fill most of the smaller frame; another text field must sit wholly in or around it, and a secret takes only a text field.
    private static func covers(_ frame: UIFrame, _ focusedFrame: UIFrame, by node: UINode, query: AccessibilityQuery) -> Bool {
        guard let shared = frame.intersection(focusedFrame) else { return false }
        let smaller = min(frame.width * frame.height, focusedFrame.width * focusedFrame.height)
        guard smaller > 0 else { return false }
        let share = shared.width * shared.height / smaller
        guard node.role.isTextInput else { return share > 0.5 && !InputSecrecy.isSecret }
        return share >= 0.95 || (share > 0.5 && query.matches(node))
    }

    func run() async throws {
        try await AllowPathConsent.confirm(path: inputFile, allowPath: allowPath, command: "type")
        guard verification.verify else {
            try await InputOutput.reporting(command: "type", target: "text", json: verification.json) { _ in
                try await execute(progress: nil)
                Console.current.show(InputPersonView.receipt(receiptHeadline))
            }
            return
        }
        try await VerifyOutput.reportingFailures(command: "type", target: "text", options: verification) { progress in
            try await execute(progress: progress)
        }
    }

    private func execute(progress: VerifyProgress?) async throws {
        let logger = OffsiderLogger()
        let route = try await DeviceRouter.routeForInput(deviceOption, logger: logger)
        let typing = { try await execute(on: route, progress: progress, logger: logger, refusingSecureArgument: text?.isEmpty == false) }
        // Standard input may be a person typing at the terminal, so no spinner draws over it.
        try await useStdin ? typing() : Console.current.progress("Typing", typing)
    }

    /// Where the text went, never the text or its length: `Typed into id=email`, `Cleared id=email`.
    var receiptHeadline: String {
        let field = namedField
        guard replace else { return field.map { "Typed into \($0)" } ?? "Typed into the focused field" }
        if text?.isEmpty == true { return "Cleared " + (field ?? "the focused field") }
        return "Replaced the text in " + (field ?? "the focused field")
    }

    /// While a recording runs, text from stdin or a file is not typed with a password field on screen (or an unreadable screen), where it can show on camera.
    @MainActor
    static func refuseSecretDuringRecording(
        backend: any DeviceBackend, device: DeviceID, recordingLive: (DeviceLockKey) -> Bool = { RecordingMarker.isLive($0) }
    ) async throws {
        guard recordingLive(DeviceLockKey(platform: device.platform, id: device.rawValue)) else { return }
        if let tree = try? await backend.accessibilityTree(for: device), !VideoMaskPolicy.showsSecureField(tree, revealed: await TreeCache.revealedSecrets(for: device, backend: backend)) { return }
        try RecordingMarker.refuseTyping("with a password field on screen", command: "type", on: device, recordingLive: recordingLive)
    }

    /// Text typed as an argument stays in shell history and process lists, so it never goes into a password field.
    static func secureFieldRefusal(device: DeviceID, batch: Bool = false, keys: Bool = false) -> CLIError {
        let login = "offsider login --device \(device.rawValue)"
        let why: String
        switch (batch, keys) {
        case (true, true): why = "A batch key-sequence step spells text into a password field, and the step's keycodes stay in the batch file or command line"
        case (true, false): why = "A batch type step is aimed at a password field, and the step's text stays in the batch file or command line"
        case (false, true): why = "A password field has focus, and keycodes given as an argument stay in shell history and process lists"
        case (false, false): why = "The field is a password field, and text given as an argument stays in shell history and process lists"
        }
        let fill = "offsider login --fill password --device \(device.rawValue)"
        return CLIError(
            errorDescription: "\(why), so Offsider \(keys ? "pressed no keys" : "typed nothing"). Sign in with `\(login)`; on a sign-up screen, fill the password and confirm fields with `\(fill)`.",
            reason: .secureFieldArgument,
            hint: login
        )
    }

    /// Logs the character count only, never the text: the unified log keeps what it is given.
    /// `login` calls this directly with its secret already in place, so only `run` refuses an argument aimed at a password field.
    func execute(on route: DeviceRouter.Route, progress: VerifyProgress?, logger: OffsiderLogger, refusingSecureArgument: Bool = false) async throws {
        await appOption.apply(to: route)
        let backend = route.backend
        let device = route.device
        try await backend.prepare()

        let inputText = try resolvedText()
        if useStdin || inputFile != nil {
            try await Self.refuseSecretDuringRecording(backend: backend, device: device)
        }
        let throughSession = device.platform == .android || device.isPhysicalIOSDevice
        if !throughSession { try Self.checkIOSText(inputText, logger: logger) }
        let secureRefusal = refusingSecureArgument ? Self.secureFieldRefusal(device: device) : nil
        let focus = try await ensureFocus(backend: backend, device: device, logger: logger, beforeTap: { tree in
            if progress != nil, case .appearing(let id) = verification.mode {
                try Verifier.refuseIfOnScreen(id, in: await Verifier.judged(tree, id: id, backend: backend, device: device))
            }
        }, refusingSecureTarget: secureRefusal) { event in
            try await backend.performTracked(event, on: device)
        }
        if !InputSecrecy.isSecret { logger.info().log("Typing \(inputText.count) character\(inputText.count == 1 ? "" : "s")") }

        if throughSession {
            try await InputSecrecy.$fromArgument.withValue(refusingSecureArgument) {
                try await InputSecrecy.$knownFocus.withValue(Self.knownFocus(focus, on: device)) {
                    try await typeThroughSession(inputText, backend: backend, device: device, progress: progress, focus: focus)
                }
            }
            // `--verify` reads the field back itself.
            if progress == nil {
                try await confirmKeysLanded(inputText, focus: focus, backend: backend, device: device)
                try await confirmHeldOnDevice(inputText, focus: focus, backend: backend, device: device, send: nil)
            }
            return
        }

        let paced = ReactNativeBundle.isFront(in: focus.tree)
        let hidEvents = try Self.iosEvents(for: inputText, replacing: replace, paced: paced)
        logger.info().log("Performing HID event sequence for text typing\(paced ? ", paced for React Native" : "")")

        if let progress {
            let request = verifyRequest(inputText, focus: focus, backend: backend, device: device)
            // The same read-back as without --verify, compared in process, so keys a busy field dropped are typed again one at a time; a field that never changed is the check's to report.
            let reader = verification.ignoreText ? nil : await fieldReader(for: inputText, focus: focus, backend: backend, device: device)
            do {
                try await VerifyOutput.perform(request, progress: progress) { _, session in
                    let send: @MainActor (InputEvent) async throws -> Void = { try await session.perform($0) }
                    let cleared = try await sendKeys(inputText, paced: paced, reader: reader, clock: .live, send: send)
                    try await confirmHeld(
                        inputText, focus: focus, reader: reader, cleared: cleared, backend: backend, device: device, clock: .live, refusesUnchanged: false, send: send
                    )
                }
            } catch {
                await reader?.close()
                throw error
            }
            await reader?.close()
            return
        }

        if !hidEvents.isEmpty {
            // Keep typing in one ordered session. Indigo awaits each send, while DTUHID adds its
            // own keyboard pacing; unconditional delays here would double-pace the DTUHID path.
            let reader = await fieldReader(for: inputText, focus: focus, backend: backend, device: device)
            do {
                let cleared = try await Self.sending(nil, backend: backend, device: device) { send in
                    try await sendKeys(inputText, paced: paced, reader: reader, clock: .live, send: send)
                }
                try await confirmHeld(inputText, focus: focus, reader: reader, cleared: cleared, backend: backend, device: device, clock: .live, send: nil)
            } catch {
                await reader?.close()
                throw error
            }
            await reader?.close()
        }

        logger.info().log("Text typing completed successfully")
    }
    
    /// What the focus check learnt for the input session; on a USB iPhone a named password field counts as known too, since its session cannot ask the runner once keys go through the broker.
    static func knownFocus(_ focus: FocusCheck, on device: DeviceID) -> KnownSecureFocus? {
        guard device.isPhysicalIOSDevice, focus.secure == nil, focus.field?.isSecure == true else { return focus.secure }
        return .secure
    }

    /// Android and physical iOS devices pick key events, a paste or the runner themselves, so the US-keyboard check and HID conversion do not apply here.
    private func typeThroughSession(_ inputText: String, backend: any DeviceBackend, device: DeviceID, progress: VerifyProgress?, focus: FocusCheck) async throws {
        let typeText: @MainActor (any InputSession) async throws -> Void = { session in
            guard let textSession = session as? any TextInputSession else {
                throw CLIError(errorDescription: "This device's input session cannot type text.", reason: .internalError)
            }
            if replace {
                try await textSession.replaceText(inputText)
            } else {
                try await textSession.typeText(inputText)
            }
        }
        guard let progress else {
            let session = try await backend.openTrackedSession(for: device)
            do {
                try await typeText(session)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
            return
        }
        try await VerifyOutput.perform(verifyRequest(inputText, focus: focus, backend: backend, device: device), progress: progress) { _, session in
            try await typeText(session)
            if !verification.ignoreText {
                try await confirmHeldOnDevice(inputText, focus: focus, backend: backend, device: device, refusesUnchanged: false, send: { try await session.perform($0) })
            }
        }
    }

    /// Keys on Android, read back from the field `--into-*` or `--require-focus-id` names, else the one that had focus; `--replace` sets the text without keys and checks it itself. An iOS simulator's keys are read back by `confirmHeld`, a USB iPhone's by `confirmHeldOnDevice`.
    func confirmKeysLanded(_ inputText: String, focus: FocusCheck, backend: any DeviceBackend, device: DeviceID, clock: PollClock = .live) async throws {
        guard device.platform == .android, !replace, let target = namedField ?? Self.focusedTarget(focus.field) else { return }
        let gaps = focus.tree?.filledFromGaps != nil
        try await Self.confirmLanded(
            landingExpectation(inputText, focus: focus), before: focus.field?.value, target: target, device: device, clock: clock, adb: Self.adbPath(of: backend)
        ) {
            let plain = try await backend.accessibilityTree(for: device)
            return gaps ? await backend.withGapsFilled(plain, on: device) : plain
        }
    }

    /// The named field and the text the keys should leave in it.
    func landingExpectation(_ inputText: String, focus: FocusCheck, replacing: Bool = false) -> TypedExpectation {
        TypedExpectation(
            text: inputText, replacing: replacing, field: focus.field,
            query: intoQuery ?? SelectorQuery.make(id: requireFocusID, label: nil, labelContains: nil, value: nil),
            secure: focus.secure == .secure || focus.field?.isSecure == true, ignoringText: false
        )
    }

    /// What `--verify` checks: a change near the field, then the field read back; a password field's report counts no characters.
    func verifyRequest(_ inputText: String, focus: FocusCheck, backend: any DeviceBackend, device: DeviceID) -> VerifyRequest {
        let secure = InputSecrecy.isSecret || focus.secure == .secure || focus.field?.isSecure == true
        let target = secure ? "text" : "text (\(inputText.count) character\(inputText.count == 1 ? "" : "s"))"
        var typed = TypedExpectation(
            text: inputText, replacing: replace, field: focus.field, query: intoQuery, secure: secure, ignoringText: verification.ignoreText
        )
        typed.masked = Self.masksText(inputText, field: focus.field)
        return VerifyRequest(
            command: "type",
            subject: "Typing \(target)",
            target: target,
            backend: backend,
            device: device,
            options: verification,
            styles: Array(repeating: nil, count: RetryPolicy.attemptCount(retries: verification.resolvedRetries(replacing: replace))),
            initialTree: focus.untappedTree,
            personSubject: Self.personSubject,
            targetArea: { focus.field?.frame },
            typed: typed
        )
    }

    /// Whether output would hide the field's text, as an evidence run's email or id mask does, so no read of it shows what it kept.
    static func masksText(_ text: String, field: UINode?, mask: TreeValueMask = OutputMasks.current.mask) -> Bool {
        mask.hitsText(text) || field.map(mask.withholdsValue) == true
    }

    /// A person's verify lines name the input, never how long the text was.
    static let personSubject = "Typed text"

    /// Checked before any focus tap, so text the HID keyboard cannot type sends nothing.
    static func checkIOSText(_ text: String, logger: OffsiderLogger) throws {
        do {
            try TextToHIDEvents.checkSupported(text)
        } catch {
            logger.error().log("Text conversion failed: \(error.localizedDescription)")
            throw error
        }
    }

    /// A React Native field that sets its text from each change can drop or reorder keys that arrive faster than its JavaScript runs.
    static let reactNativeKeyGap: TimeInterval = 0.03

    /// iOS key events: with `replacing`, Command-A and Backspace first, in the same composite as the typing; `paced` waits between characters.
    static func iosEvents(for text: String, replacing: Bool, paced: Bool = false) throws -> [InputEvent] {
        let typed: [InputEvent]
        if paced {
            try TextToHIDEvents.checkSupported(text)
            typed = try text.enumerated().flatMap { index, character in
                (index > 0 ? [InputEvent.delay(reactNativeKeyGap)] : []) + (try TextToHIDEvents.convertTextToHIDEvents(String(character)))
            }
        } else {
            typed = try TextToHIDEvents.convertTextToHIDEvents(text)
        }
        return replacing ? [InputEvent.selectAllAndDelete(modifier: InputEvent.commandKey, settle: InputEvent.iosClearSettle)] + typed : typed
    }

    // MARK: - Input Methods

    /// The argument, stdin or file text, in Unicode NFC, so a decomposed `e` plus U+0301 types as one `é`.
    func resolvedText(readStandardInput: (() -> String)? = nil) throws -> String {
        let source: String
        switch (text, useStdin, inputFile) {
        case (let positionalText?, false, nil):
            source = positionalText
        case (nil, true, nil):
            source = (readStandardInput ?? readFromStdin)()
        case (nil, false, let file?):
            source = try readFromFile(file)
        case (nil, false, nil):
            throw ValidationError("No input provided. Provide text as argument, or use --stdin, or --file.")
        default:
            throw ValidationError("Please specify only one input source: text argument, --stdin, or --file.")
        }
        return source.precomposedStringWithCanonicalMapping
    }

    func readFromStdin() -> String {
        var input = ""
        while let line = readLine() {
            if !input.isEmpty {
                input += "\n"
            }
            input += line
        }
        return input
    }
    
    /// Through `TextFileInput`, which names the file it read on stderr; a person's note leaves out its size.
    func readFromFile(_ filePath: String) throws -> String {
        let read = try TextFileInput.read(filePath, allowing: allowPath ? AllowPathConsent.confirmed : nil)
        let shown = TerminalText.homePath(read.resolvedPath, home: FileManager.default.homeDirectoryForCurrentUser.path)
        Console.current.line(read.announcement, person: .note("Reading text from \(TerminalText.field(shown, profile: .person))", mark: .type))
        return read.text
    }
}

/// `--allow-path` reads a file where secrets live, so a person at a terminal confirms the resolved path with Touch ID or the password.
enum AllowPathConsent {
    /// The resolved path a person confirmed; only `confirm` can name one.
    final class Record: Sendable {
        private let given = Mutex<String?>(nil)
        var path: String? { given.withLock { $0 } }
        fileprivate func give(_ path: String) { given.withLock { $0 = path } }
    }

    /// One per process; a test binds its own, so a confirmation in one never reaches another.
    @TaskLocal static var record = Record()
    static var confirmed: String? { record.path }

    /// Asks only when `path` is one `--file` refuses; refuses with `person_required` without a terminal or a GUI session.
    static func confirm(path: String?, allowPath: Bool, command: String) async throws {
        guard allowPath, let path, let found = TextFileInput.sensitive(path) else { return }
        try CLIError.requireManaged(.allowFileInput, outcome: "Nothing was read.")
        guard PersonPresence.terminal() else {
            throw CLIError.personRequired(
                "--allow-path needs a person at a terminal to confirm \(TerminalText.line(found.resolvedPath)). Nothing was read. Run it from your own terminal.",
                ask: PersonPresence.terminalAsk()
            )
        }
        try await PersonPresence.confirm(reason: "let \(command) read \(found.resolvedPath)")
        record.give(found.resolvedPath)
    }
}
