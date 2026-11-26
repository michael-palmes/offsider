import ArgumentParser
import Foundation
import OffsiderCore

@MainActor
protocol BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive]
}

@MainActor
private func resolveBatchTapPoint(
    query: AccessibilityQuery,
    context: BatchContext,
    waitTimeout: TimeInterval,
    pollInterval: TimeInterval,
    elementType: String?,
    allowOffscreen: Bool,
    settle: SettlePolicy,
    baseline: BatchContext.HoldBaseline?,
    reads: BatchReadLog,
    pick: MatchPicker?,
    coverCheck: AccessibilityPoller.CoverCheck?,
    coverSettle: TimeInterval,
    logger: OffsiderLogger
) async throws -> Polled<TapResolution> {
    let source = context.timedTreeSource()
    let fetchTree = {
        let read = try await source()
        reads.add(read)
        return read.tree
    }
    let hold: TargetHold? = baseline.map { baseline in
        { node, now in TransitionGuard.held(node, baseline: baseline.roots, shownAt: reads.shownSince(node), now: now) }
    }
    return try await AccessibilityPoller.pollForResolution(
        query: query,
        waitTimeout: waitTimeout,
        pollInterval: pollInterval,
        elementType: elementType,
        allowOffscreen: allowOffscreen,
        settle: settle,
        pick: pick,
        coverCheck: coverCheck,
        coverSettle: coverSettle,
        pixels: (context.backend as? any TargetPixelReading).map { reader in { await reader.targetPixels(for: context.device) } },
        hold: hold,
        logger: logger
    ) {
        await AccessibilityPoller.judgingMatches(try await fetchTree(), query: query, elementType: elementType, pick: pick, backend: context.backend, device: context.device)
    }
}

func parseCommaSeparatedIntsStrict(_ rawValue: String, fieldName: String) throws -> [Int] {
    let rawTokens = rawValue
        .split(separator: ",", omittingEmptySubsequences: false)
        .map { String($0).trimmingCharacters(in: .whitespaces) }

    let invalidTokens = rawTokens.filter { token in
        token.isEmpty || Int(token) == nil
    }
    guard invalidTokens.isEmpty else {
        throw ValidationError("All \(fieldName) must be valid integers. Invalid token(s): \(invalidTokens.joined(separator: ", "))")
    }

    return rawTokens.compactMap(Int.init)
}

extension Tap: BatchConvertible {
    private func resolvedTapStyle(for resolution: TapResolution, context: BatchContext) -> TapStyle {
        let requestedStyle = tapStyle ?? context.tapStyle
        switch requestedStyle {
        case .automatic:
            return resolution.isSwitchLikeControl ? .physical : .simulator
        case .simulator:
            return .simulator
        case .physical:
            return .physical
        }
    }

    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let resolution: TapResolution
        let resolvedTree: UITree?
        var check: TapCheck?

        guard !dryRun else {
            throw ValidationError(BatchStepParser.dryRunStepMessage)
        }
        if let pointX, let pointY {
            resolution = TapResolution(point: (x: pointX, y: pointY), isSwitchLikeControl: false)
            resolvedTree = nil
            await Self.warnIfOffScreen(x: pointX, y: pointY, backend: context.backend, device: context.device)
        } else {
            guard let query else {
                throw CLIError(errorDescription: "Unexpected state: no coordinates and no element query.", reason: .internalError)
            }

            // A step's own --wait-timeout and --poll-interval override the batch-level values.
            let waitTimeout = self.waitTimeout ?? context.waitTimeout
            let pollInterval = self.pollInterval ?? context.pollInterval
            if waitTimeout > 0, pollInterval <= 0 {
                throw ValidationError("--poll-interval must be greater than 0 when --wait-timeout is active.")
            }
            let reads = BatchReadLog()
            let resolved = try await resolveBatchTapPoint(
                query: query,
                context: context,
                waitTimeout: waitTimeout,
                pollInterval: pollInterval,
                elementType: elementType,
                allowOffscreen: allowOffscreen,
                settle: context.settlePolicy(stepOptedOut: noSettle),
                baseline: context.holdBaseline(stepOptedOut: noSettle),
                reads: reads,
                pick: matchPicker(query: query, backend: context.backend, device: context.device),
                coverCheck: coverCheck(query: query, backend: context.backend, device: context.device),
                coverSettle: context.coverSettle(stepOptedOut: noSettle),
                logger: logger
            )
            resolution = resolved.value
            resolvedTree = resolved.tree
            Self.warnIfOffScreen(subject: query.selectorDescription, at: resolution.point, in: resolved.tree)
            if !context.noSettle, !noSettle, let target = resolution.target ?? resolution.matched {
                check = TapCheck(target: target, before: resolved.tree, earlier: reads.reads.count > 1 ? reads.first : nil)
            }
        }

        let physicalPoint = try await DeviceWatchdog.make().inputPoints(
            [resolution.point], tree: resolvedTree, backend: context.backend, device: context.device
        )[0]

        if let heldFor {
            return [.hidBarrier(Self.heldTap(at: physicalPoint, seconds: heldFor, pre: preDelay, post: postDelay))]
        }
        let style = resolvedTapStyle(for: resolution, context: context)
        let tap: BatchPrimitive
        switch style {
        case .physical:
            tap = .physicalTap(point: physicalPoint, preDelay: preDelay, postDelay: postDelay)
        case .simulator:
            let tapEvent = InputEvent.tapAt(x: physicalPoint.x, y: physicalPoint.y)
            tap = .hidMergeable(InputEvent.delayed(tapEvent, pre: preDelay, post: postDelay))
        case .automatic:
            throw CLIError(errorDescription: "Unexpected tap style resolution.", reason: .internalError)
        }
        guard let check else { return [tap] }
        let optedOut = noSettle
        return [tap, .run { _ in try await context.checkTap(check, stepOptedOut: optedOut) }]
    }
}

extension Swipe: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        guard !holdShots.isRequested else { throw ValidationError(HoldScreenshotOptions.batchMessage) }
        let physicalPoints = try await DeviceWatchdog.make().inputPoints(
            [(x: startX, y: startY), (x: endX, y: endY)], backend: context.backend, device: context.device
        )
        let event = try swipeEvent(from: physicalPoints[0], to: physicalPoints[1])
        return [.hidMergeable(InputEvent.delayed(event, pre: preDelay, post: postDelay))]
    }
}

extension Drag: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        guard !holdShots.isRequested else { throw ValidationError(HoldScreenshotOptions.batchMessage) }
        let physicalPoints = try await DeviceWatchdog.make().inputPoints(
            [(x: startX, y: startY), (x: endX, y: endY)], backend: context.backend, device: context.device
        )
        let event = try dragEvent(from: physicalPoints[0], to: physicalPoints[1])
        return [.hidMergeable(InputEvent.delayed(event, pre: preDelay, post: postDelay))]
    }
}

extension Gesture: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let gestureEvent = try await presetEvent(
            tree: { try await context.accessibilityTree() },
            backend: context.backend,
            device: context.device,
            logger: logger
        )
        return [.hidMergeable(InputEvent.delayed(gestureEvent, pre: preDelay, post: postDelay))]
    }
}

extension Touch: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        if fingers == 2 {
            return [.hidBarrier(try await twoFingerEvent(backend: context.backend, device: context.device))]
        }
        let physicalPoint = try await DeviceWatchdog.make().inputPoints([(x: pointX, y: pointY)], backend: context.backend, device: context.device)[0]

        let touchDownEvent = InputEvent.touch(direction: .down, x: physicalPoint.x, y: physicalPoint.y)
        let touchUpEvent = InputEvent.touch(direction: .up, x: physicalPoint.x, y: physicalPoint.y)

        if touchDown && touchUp {
            let holdDelay = delay ?? TapTiming.defaultHoldDuration
            if context.device.isPhysicalIOSDevice || context.backend.platform == .android {
                // The session times the hold itself, as the standalone command does on these devices (older Android has no other way).
                return [.hidBarrier(.composite([touchDownEvent, .delay(holdDelay), touchUpEvent]))]
            }
            return [
                .hidBarrier(touchDownEvent),
                .hostSleep(holdDelay),
                .hidBarrier(touchUpEvent)
            ]
        }

        if touchDown {
            return [.hidMergeable(touchDownEvent)]
        }

        return [.hidMergeable(touchUpEvent)]
    }
}

extension Button: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let platform = context.backend.platform
        try Self.checkAvailability(buttonType, on: platform, device: context.device.rawValue, physicalIOS: context.device.isPhysicalIOSDevice)
        try Self.checkDuration(buttonType, duration: duration, on: platform)
        return [.hidMergeable(Self.pressEvent(buttonType, duration: duration, on: platform))]
    }
}

extension Key: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        try systemKeys.check([keycode], on: context.device)
        if let duration {
            let composite = InputEvent.composite([
                .keyboard(direction: .down, keyCode: UInt32(keycode)),
                .delay(duration),
                .keyboard(direction: .up, keyCode: UInt32(keycode))
            ])
            return [.hidMergeable(composite)]
        }

        return [.hidMergeable(.shortKeyPress(UInt32(keycode)))]
    }
}

extension KeySequence: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let parsedKeycodes = try parseCommaSeparatedIntsStrict(keycodesString, fieldName: "keycodes")
        try systemKeys.check(parsedKeycodes, on: context.device)
        let keyDelay = delay ?? 0.1
        var events: [InputEvent] = []

        for (index, keycode) in parsedKeycodes.enumerated() {
            events.append(.shortKeyPress(UInt32(keycode)))
            if index < parsedKeycodes.count - 1 && keyDelay > 0 {
                events.append(.delay(keyDelay))
            }
        }

        guard KeySequence.typesText(parsedKeycodes) else { return [.hidMergeable(InputEvent.composite(events))] }
        let focusTree = Type.FocusTreeBox()
        let focus = BatchPrimitive.run { _ in
            try await context.awaitInputDrawn()
            focusTree.check = try await Type.checkTextFocus(
                readTree: { try await context.accessibilityTree(forceRefresh: true) }, device: context.device, clock: .live,
                warn: { Console.current.notice(.warning(InputPersonView.sentence($0), agent: $0)) },
                refusingSecureTarget: KeySequence.spellsText(parsedKeycodes) ? Type.secureFieldRefusal(device: context.device, batch: true, keys: true) : nil, keys: true,
                hitTester: context.backend as? any PointHitTesting, adb: Type.adbPath(of: context.backend)
            )
        }
        let keys = BatchPrimitive.hidMergeable(InputEvent.composite(events))
        guard !context.device.isPhysicalIOSDevice, KeySequence.spelledText(parsedKeycodes) != nil else { return [focus, keys] }
        let landed = BatchPrimitive.run { _ in
            guard let check = focusTree.check else { return }
            try await KeySequence.confirmLanded(parsedKeycodes, focus: check, backend: context.backend, device: context.device)
        }
        return [focus, keys, landed]
    }
}

extension KeyCombo: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let parsedModifiers = try parseCommaSeparatedIntsStrict(modifiersString, fieldName: "modifier keycodes")
        try systemKeys.check(parsedModifiers + [key], on: context.device)

        var events: [InputEvent] = []
        for modifier in parsedModifiers {
            events.append(.keyboard(direction: .down, keyCode: UInt32(modifier)))
        }
        events.append(.shortKeyPress(UInt32(key)))
        for modifier in parsedModifiers.reversed() {
            events.append(.keyboard(direction: .up, keyCode: UInt32(modifier)))
        }

        return [.hidMergeable(InputEvent.composite(events))]
    }
}

extension Type: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        let inputText = try resolvedText()
        let throughSession = context.device.platform == .android || context.device.isPhysicalIOSDevice
        if !throughSession { try TextToHIDEvents.checkSupported(inputText) }
        // A step's text sits in the batch's steps, so it never goes into a password field, whatever its source.
        let clearing = text?.isEmpty == true
        let sends = replace || !inputText.isEmpty
        let refusal = !sends || clearing ? nil : Type.secureFieldRefusal(device: context.device, batch: true)
        let focusTree = FocusTreeBox()
        let focus = BatchPrimitive.run { session in
            if intoQuery != nil || requireFocusID != nil {
                let check = try await ensureFocus(backend: context.backend, device: context.device, logger: logger, refusingSecureTarget: refusal) { event in
                    try await session.perform(event)
                }
                focusTree.tree = check.tree
                focusTree.check = check
                context.invalidateTree(sentInput: DispatchTracker.current.state != .no)
                return
            }
            guard sends else { return }
            try await context.awaitInputDrawn()
            let check = try await Type.checkTextFocus(
                readTree: { try await context.accessibilityTree(forceRefresh: true) }, device: context.device, clock: .live,
                warn: { Console.current.notice(.warning(InputPersonView.sentence($0), agent: $0)) }, refusingSecureTarget: refusal,
                hitTester: context.backend as? any PointHitTesting, unlistedField: unlistedField, replacing: replace, adb: Type.adbPath(of: context.backend)
            )
            focusTree.tree = check.tree
            focusTree.check = check
        }
        if throughSession {
            let landed = BatchPrimitive.run { session in
                guard let check = focusTree.check else { return }
                try await confirmKeysLanded(inputText, focus: check, backend: context.backend, device: context.device)
                try await confirmHeldOnDevice(inputText, focus: check, backend: context.backend, device: context.device) { try await session.perform($0) }
            }
            if replace {
                return [focus, .text(inputText, replace: true)] + (inputText.isEmpty || !context.device.isPhysicalIOSDevice ? [] : [landed])
            }
            if inputText.isEmpty { return intoQuery != nil || requireFocusID != nil ? [focus] : [] }
            return [focus, .text(inputText, replace: false), landed]
        }
        return [focus] + typingPrimitives(inputText, context: context, focusTree: focusTree)
    }

    /// The tree a step's focus check read, for the typing after it to pace a React Native app.
    final class FocusTreeBox {
        var tree: UITree?
        /// What the focus check read, for the step's text to be read back from its field.
        var check: FocusCheck?
        /// Opened before a simulator step's keys, to read its field back after them.
        var reader: FieldReader?
        /// What became of the step's own clear.
        var cleared = Cleared.none
    }

    private func typingPrimitives(_ inputText: String, context: BatchContext, focusTree: FocusTreeBox) -> [BatchPrimitive] {
        guard !inputText.isEmpty || replace else { return [] }
        let chunked = context.typeSubmissionMode == .chunked
        let chunkSize = max(1, context.typeChunkSize)
        let replacing = replace
        let typing = BatchPrimitive.run { session in
            if let check = focusTree.check {
                focusTree.reader = await fieldReader(for: inputText, focus: check, backend: context.backend, device: context.device)
            }
            let paced = ReactNativeBundle.isFront(in: focusTree.tree)
            do {
                guard chunked else {
                    focusTree.cleared = try await sendKeys(inputText, paced: paced, reader: focusTree.reader, clock: .live) { try await session.perform($0) }
                    return
                }
                let events = try Type.iosEvents(for: inputText, replacing: false, paced: paced)
                let clear = replacing ? InputEvent.selectAllAndDelete(modifier: InputEvent.commandKey, settle: InputEvent.iosClearSettle) : nil
                if let clear { try await session.perform(clear) }
                var start = 0
                while start < events.count {
                    let end = min(start + chunkSize, events.count)
                    try await session.perform(.composite(Array(events[start..<end])))
                    start = end
                }
            } catch {
                focusTree.reader?.close()
                throw error
            }
        }
        guard !inputText.isEmpty else { return [typing] }
        let landed = BatchPrimitive.run { session in
            guard let check = focusTree.check else { return }
            try await confirmHeld(inputText, focus: check, reader: focusTree.reader, cleared: focusTree.cleared, backend: context.backend, device: context.device, clock: .live) {
                try await session.perform($0)
            }
        }
        return [typing, landed]
    }
}

extension RNDevMenu: BatchConvertible {
    func toBatchPrimitives(context: BatchContext, logger: OffsiderLogger) async throws -> [BatchPrimitive] {
        guard item != nil || label != nil else { throw ValidationError(BatchStepParser.rnStepMessage) }
        return [.run { session in
            if context.device.platform == .android {
                _ = try await perform(on: context.route, clock: .live) { event in try await session.perform(event) }
            } else {
                _ = try await perform(on: context.route, clock: .live)
            }
        }]
    }
}
