import ArgumentParser
import Foundation
import OffsiderCore

struct DescribeUI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Describes the UI hierarchy of a booted simulator or a running emulator using accessibility information.",
        discussion: """
        The envelope's screen gives width and height in points (dp on Android), orientation (the shape, portrait \
        or landscape), rotation (degrees anticlockwise from the display's natural orientation), display ({id, \
        platformId}: main, or cover or inner on a foldable) and posture (null unless the device folds). Only the \
        active display is described; --display checks that it is the one you expect. On an iOS simulator it also reads the \
        element at the screen's centre once, so context names a view another process presents over the app (presented) and \
        a screen-sized view listed off screen that the centre lands in (staleFrame); on Android, context.hidden counts \
        branches the helper left out as not visible to the user, and context.hiddenBranches names up to five of them \
        ({id, label, className, frame}, on-screen and larger first). Both add what the app draws but hides from \
        accessibility, counted in context.filled; --diff leaves those out. On an allowed phone it still reads while the allowed app \
        holds focus beneath a system window owned by android, naming it in context.window (readOnly); input stays refused there. \
        On Android, context.toasts lists the app's toasts of the last 30 s ({text, package, ageMs}; a # toast: line each in \
        text), masked like element text; on a phone only toasts raised during the command are seen.
        """
    )

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var displayOption: DisplayOption

    @OptionGroup
    var appOption: AppOption

    @Option(
        name: .customLong("point"),
        help: ArgumentHelp(
            "Describe only the accessibility element at screen coordinates x,y.",
            valueName: "x,y"
        )
    )
    var point: String?

    @OptionGroup(title: "Output")
    var output: DescribeUIOutputOptions

    @Flag(
        name: .customLong("diff"),
        help: "Print what changed since the previous command's tree for this device (added, changed, removed), or 'unchanged since', or the full text when most of the screen changed. Text only: --summary unless --format text is given."
    )
    var diff = false

    @Flag(name: .customLong("raw-source"), help: ArgumentHelp(visibility: .private))
    var rawSource = false

    @Flag(
        name: .customLong("find"),
        help: "Print only the elements the selector matches: role, id, label, value, frame, enabled, and off screen or covered by what. One line each; no match exits 2."
    )
    var find = false

    @OptionGroup(title: "Find")
    var selector: ElementSelectorOptions

    @Flag(name: .customLong("json"), help: "With --find, print the matches as one compact JSON object.")
    var json = false

    func validate() throws {
        try validateFind()
        _ = try parsedPoint()
        if diff {
            if point != nil {
                throw ValidationError("--diff compares the whole screen; it cannot be used with --point.")
            }
            if output.compact || (output.format.map { $0 != .text } ?? false) {
                throw ValidationError("--diff prints text only; drop --format json, --format ndjson and --compact.")
            }
        }
    }

    /// `--summary` unless the caller chose a text view.
    func diffOptions() throws -> UITreeRenderOptions {
        output.format == .text ? try output.renderOptions() : .summary
    }

    func run() async throws {
        if rawSource { try await Self.confirmRawSource(device: deviceOption.id) }
        if output.format == .ndjson { JSONEnvelope.shared.stream() }
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog, locking: false)
        await appOption.apply(to: route)

        let console = Console.current
        let described = try await console.progress("Reading the screen") {
            try await watchdog.guardingSetup(device: deviceOption.id) { try await route.backend.prepare() }
            if !rawSource { try await watchdog.guardingTreeStart(on: route) }
            return try await read(on: route, watchdog: watchdog)
        }
        console.data(described)
    }

    /// One read under `watchdog`'s read bound, which also covers a `--wait-lock` wait, since an Android tree read takes the device's lock.
    @MainActor
    func read(on route: DeviceRouter.Route, watchdog: DeviceWatchdog) async throws -> String {
        try await watchdog.guardingRead(of: route.device, extra: DeviceClaims.current.longestWait) {
            try await Self.requireActive(displayOption, on: route, deviceName: deviceOption.id)
            if rawSource { return try Self.rawSourceText(try await Self.rawCapture(on: route), device: route.device.rawValue) + "\n" }
            return try await PhoneRead.$overSystemWindow.withValue(true) {
                try await route.backend.inOneTurn(on: route.device) {
                    // A test device held to one app reads that app's permission prompt, and nothing else over it.
                    _ = try await (route.backend as? any AppPromptCapturing)?.promptOverSelectedApp(on: route.device)
                    return try await AccessibilityFetcher.$warnsWhenEmpty.withValue(true) {
                        find ? try await findOutput(on: route) : try await describe(on: route)
                    }
                }
            }
        }
    }

    /// The output for one read; with `--diff`, compared against the device's cached tree.
    @MainActor
    func describe(on route: DeviceRouter.Route) async throws -> String {
        _ = try MaskConfigs.current()
        let base = diff ? await TreeCache.load(for: route.device, backend: route.backend) : nil
        (route.backend as? any ScreenStatusPrefetching)?.prefetchScreenStatus(for: route.device)
        let probe = point == nil && !diff ? await PresentationCheck.start(backend: route.backend, device: route.device) : nil
        let samples = point == nil && !diff ? await route.backend.startGapSamples(on: route.device) : nil
        var tree = await Self.withScreen(try await route.backend.accessibilityTree(for: route.device, point: try parsedPoint()), on: route)
        if let truncated = tree.truncated { Console.current.notice(truncated.notice) }
        if point == nil, !diff { tree = await route.backend.withGapsFilled(tree, on: route.device, samples: samples) }
        if tree.overlapped { Console.current.notice(Self.overlapNotice) }
        let centre = await probe?.centre()
        if point == nil {
            DeviceActivityLedger.current.recordScreen(tree.screen, on: route.device)
            tree.systemPrompt = await SystemPromptProbe.find(in: tree, backend: route.backend, device: route.device, centre: centre)
        }
        let mask = try await Self.valueMask(on: route)
        guard diff else {
            if let centre {
                tree.apply(PresentationCheck.finding(for: tree, hit: centre.hit))
            }
            let options = try output.renderOptions()
            if point == nil, options.filter.onScreen {
                await FrontJudge.read(Self.listed(tree, filter: options.filter), in: &tree, backend: route.backend, device: route.device)
            }
            let shown = Timings.measure("redact") { tree.redacted(mask) }
            let rendered = String(decoding: try output.render(shown), as: UTF8.self)
            return options.format == .json ? JSONEnvelope.shared.leadingOK(rendered) : rendered
        }
        let shown = Timings.measure("redact") { tree.redacted(mask) }
        var usable = base.flatMap { $0.matches(appFrame: tree.applicationFrame, screen: tree.screen) ? $0 : nil }
        // The cache keeps values the output redacts, so both sides are redacted alike before they are compared.
        let redactedBase = usable?.tree?.redacted(mask).roots
        usable?.roots = redactedBase
        let options = try diffOptions()
        let now = TreeCacheEnvironment.current.now()
        let rendered = Timings.measure("tree-diff") {
            TreeDiffRenderer.render(shown, base: usable, options: options, now: now)
        }
        guard let counts = shown.redaction, !counts.isEmpty, !rendered.hasSuffix(counts.footer + "\n") else { return rendered }
        return rendered + counts.footer + "\n"
    }

    /// JSON does not carry the mark, so stderr says it whatever the format.
    static let overlapNotice = Notice.warning(
        "Something else read the screen too; elements can be missing",
        agent: "something else read this screen at the same time, which can leave elements out of the tree; read it again before trusting that one is gone."
    )

    /// Pre-order indexes of the elements `--on-screen` output would list and a selector could name: labelled, identified or actionable.
    /// Scroll indicators take no taps, so they are never judged.
    static func listed(_ tree: UITree, filter: UITreeFilter) -> [Int] {
        let rect = tree.visibleRect
        var telling = filter
        telling.labelled = true
        let indicators = ScrollIndicator.all(in: tree.roots)
        return tree.roots.flatMap { $0.flattened() }.enumerated().compactMap { index, node in
            guard telling.matches(node, visibleRect: rect) || (node.isActionable && filter.matches(node, visibleRect: rect)),
                  !indicators.contains(where: { $0.isSameElement(as: node) }) else { return nil }
            return index
        }
    }

    /// What hides values in this device's tree output: `offsider.mask.json`, the run's masks and revealed password fields.
    @MainActor
    static func valueMask(on route: DeviceRouter.Route) async throws -> TreeValueMask {
        try AmbientMasks.treeMask(revealed: await TreeCache.revealedSecrets(for: route.device, backend: route.backend))
    }

    /// The tree as describe-ui shows it, for a batch step: masked values hidden and secrets redacted.
    @MainActor
    static func shown(_ tree: UITree, on route: DeviceRouter.Route) async throws -> UITree {
        tree.redacted(try await valueMask(on: route))
    }

    /// The accessibility tree covers the active display only, so `--display` must name it.
    @MainActor
    static func requireActive(_ option: DisplayOption, on route: DeviceRouter.Route, deviceName: String) async throws {
        guard let selected = try await option.resolve(on: route.backend, device: route.device, deviceName: deviceName),
              !selected.display.active else {
            return
        }
        throw CLIError(errorDescription: DisplayReport.inactiveDisplay(
            selected.display, posture: selected.list.posture, platform: route.device.platform,
            physical: route.device.isPhysicalAndroidDevice, device: deviceName
        ), reason: .displayOff)
    }

    /// What the raw tree's refusals point to instead, on `device` when it is known.
    static func trimmedTree(device: String = "") -> String {
        "offsider describe-ui --device \(device.isEmpty ? "<DEVICE_ID>" : device)"
    }

    /// The raw tree is unredacted and uncapped device text, so only a person at a terminal reads it.
    static func confirmRawSource(profile: OutputProfile = .gated, device: String = "") async throws {
        try await UnmaskedConsent.confirm(reason: "print the device's unredacted tree", refusal: rawSourceRefusal(device: device), profile: profile)
    }

    static func rawSourceRefusal(device: String) -> String {
        "--raw-source prints the device's unredacted tree, so it runs only for a person at a terminal. Nothing was read. Use `\(trimmedTree(device: device))` instead, which prints it as JSON."
    }

    /// The raw capture as text: refused past the tree caps, and every hazard escaped.
    static func rawSourceText(_ capture: Data, device: String = "") throws -> String {
        if let refusal = JSONShape.refusal(capture) {
            throw CLIError(errorDescription: "The raw tree was not printed: \(refusal). Use `\(trimmedTree(device: device))`, which trims it.", reason: .commandFailed)
        }
        return TerminalText.escapingJSONHazards(String(decoding: capture, as: UTF8.self))
    }

    /// The platform's unmapped tree with the screen, for the committed tree goldens.
    @MainActor
    static func rawCapture(on route: DeviceRouter.Route) async throws -> Data {
        guard let source = route.backend as? any RawAccessibilitySource else {
            throw CLIError(errorDescription: "--raw-source is not supported for device \(route.device.rawValue).", reason: .notSupported)
        }
        let raw = try await source.rawAccessibilitySource(for: route.device)
        let screen = try? await route.backend.screenInfo(for: route.device)
        return RawTreeCapture.render(platform: route.device.platform, screen: screen, source: raw)
    }

    /// The tree with the screen the envelope reports, when the device can say.
    @MainActor
    static func withScreen(_ tree: UITree, on route: DeviceRouter.Route) async -> UITree {
        var tree = tree
        tree.screen = try? await route.backend.screenInfo(for: route.device)
        return tree
    }

    func parsedPoint() throws -> UIPoint? {
        guard let point else {
            return nil
        }

        let coordinates = point
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard coordinates.count == 2,
              let x = Double(coordinates[0]),
              let y = Double(coordinates[1]),
              x.isFinite,
              y.isFinite,
              x >= 0,
              y >= 0
        else {
            throw ValidationError("--point must be in the form x,y using non-negative numbers.")
        }

        return UIPoint(x: x, y: y)
    }
}
