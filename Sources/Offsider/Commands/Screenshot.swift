import ArgumentParser
import Foundation
import OffsiderCore
import Synchronization

extension ScreenCompare.Outcome: ExpressibleByArgument {}

struct Screenshot: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: "Capture the device display as a PNG or JPEG, optionally cropped, scaled to points or compared with a baseline",
        discussion: """
        --scale points makes one image pixel one point, so image coordinates are tap coordinates. \
        --region takes points as describe-ui prints them; the crop happens before scaling. \
        --compare captures, applies the same --region and --scale, and exits 0 when more than \
        --threshold of the screen's tiles changed, or 5 when not; --expect unchanged turns that round, exiting 0 \
        only when nothing beyond the threshold changed. It also counts the changed pixels, and \
        --diff-output writes an image of where they are; an evidence run keeps a diff only when pixels changed. \
        --display captures one display of a foldable (see `offsider displays`); a display that is not active \
        is captured as it is, often dark. \
        Password fields are masked by default: the accessibility tree is read first and every password field is painted \
        opaque black before the image is written or compared; when a password field cannot be located, the image is \
        withheld and no file is written. The same mask paints keyboard text, counted in maskedBy as keyboard: on Android \
        the strip above the keys, whole (suggestions, a clipboard or autofill chip), clipboard history and Android's copy \
        preview (copyPreview); on iOS the bar above the keys, whole, where suggestions can name a contact. An iOS keyboard \
        whose bar the tree does not list, or a floating Android one that lists nothing above its keys, gets a band painted \
        where one would be, with maskUnproven keyboard and a warning. \
        --no-mask-secure (or OFFSIDER_MASK_SECURE=0) skips the tree read and the mask, \
        except during an evidence run that masks them. --mask-id, --mask-label, --mask-label-contains, --mask-text and --mask-emails paint the elements \
        they match the same way, even on a screen beneath a page (counted in maskedBeneath); --mask-region paints a rectangle \
        in points before any --region crop and reads no tree. A selector that matches nothing is named in maskUnmatched \
        and on stderr, and the image is still written; an id in offsider.mask.json is named only in maskFileUnmatched (--json). \
        --mask-skip-beneath leaves those matches, and an evidence run's email and id masks, unpainted when their element is on \
        a screen beneath a page (counted in skippedBeneath); password fields and --mask-region are always painted, and with no \
        page found nothing is skipped. Use it only when the page on top is opaque: a translucent or animating page shows what is \
        beneath, so check the image. \
        Masks cover what the tree describes: web views, canvases, images and text drawn after the tree read can \
        still show. Video is never masked: record-video and stream-video refuse to start while the tree lists a password field or \
        keyboard text, but an Android autofill chip with a saved email can still show, as the tree may not list its text. \
        --widget captures only the app's own home screen widget on Android, cropped to the bounds the device reports and masked \
        like any capture; the launcher itself is never captured, and nothing is written unless the widget holds still and \
        nothing covers it. On an allowed phone a capture still works while the allowed app holds focus beneath a system window \
        owned by android, and names it in systemWindow; input stays refused there.
        """
    )

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    @OptionGroup
    var displayOption: DisplayOption

    @Option(help: "Output file path, or a directory for a generated name. Defaults to 'Simulator Screenshot - <device name> - <timestamp>.png' (iOS simulator), 'Emulator Screenshot - <AVD> - <timestamp>.png' (Android emulator) or 'Screenshot - <device name> - <timestamp>.png' (iPhone, iPad or Android phone) in the current directory. With --compare, an image is written only when this is given.")
    var output: String?

    @Option(help: ArgumentHelp("'points' for one pixel per point (image coordinates equal tap coordinates), or a factor from 0.1 to 1.", valueName: "points|factor"))
    var scale: String?

    @Option(help: ArgumentHelp("Capture only this rectangle, in points as describe-ui prints them.", valueName: "x,y,w,h"))
    var region: String?

    @Option(help: ArgumentHelp("Image format. Inferred from a .jpg or .jpeg --output; defaults to png.", valueName: "png|jpeg"))
    var format: String?

    @Option(help: ArgumentHelp("JPEG quality from 1 to 100 (default 85). JPEG only.", valueName: "1-100"))
    var quality: Int?

    @Option(help: ArgumentHelp("Compare the capture with this baseline image, captured with the same --scale and --region.", valueName: "baseline"))
    var compare: String?

    @Option(name: .customLong("diff-output"), help: ArgumentHelp("With --compare, write a PNG of the capture faded to white with changed pixels in magenta to this file, or a directory for a generated name.", valueName: "png"))
    var diffOutput: String?

    @Option(help: ArgumentHelp("With --compare, the fraction of tiles that may change and still count as unchanged (0 to 1, default 0).", valueName: "0-1"))
    var threshold: Double?

    @Option(help: ArgumentHelp("With --compare, the outcome that passes: changed (the default) or unchanged. Exit 5 when the capture does not match it.", valueName: "changed|unchanged"))
    var expect: ScreenCompare.Outcome?

    @OptionGroup
    var maskOptions: ScreenshotMaskOptions

    @Flag(name: .customLong("widget"), help: "On Android, capture only --app's widget on the home screen, cropped to its bounds on the device. The launcher itself is never captured.")
    var widget = false

    @Option(name: .customLong("widget-nth"), help: ArgumentHelp("With --widget, which of the app's widgets on the screen, from 1, top to bottom and then left to right.", valueName: "n"))
    var widgetNth: Int?

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout; human text goes to stderr.")
    var json = false

    /// The capture's flag, else the batch's, else `OFFSIDER_MASK_SECURE`, else on.
    static func masksSecure(flag: Bool?, batchDefault: Bool? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        flag ?? batchDefault ?? EnvironmentFlag.bool("OFFSIDER_MASK_SECURE", in: environment) ?? true
    }

    func validate() throws {
        do {
            _ = try request()
        } catch let error as UserFacingError {
            throw ValidationError(error.userFacingDescription)
        }
        if widget {
            guard region == nil else { throw ValidationError("--widget crops to the widget, so it cannot be used with --region.") }
            guard displayOption.id == nil else { throw ValidationError("--widget captures the active display, so it cannot be used with --display.") }
        }
        if let widgetNth {
            guard widget else { throw ValidationError("--widget-nth applies to --widget only.") }
            guard widgetNth >= 1 else { throw ValidationError("--widget-nth counts from 1; got \(widgetNth).") }
        }
        if let diffOutput {
            guard compare != nil else { throw ValidationError("--diff-output applies to --compare only.") }
            let pathExtension = (diffOutput as NSString).pathExtension.lowercased()
            guard pathExtension != "jpg", pathExtension != "jpeg" else {
                throw ValidationError("--diff-output writes a PNG; use a .png path or a directory.")
            }
        }
        if expect != nil, compare == nil {
            throw ValidationError("--expect applies to --compare only.")
        }
        if let threshold {
            guard compare != nil else { throw ValidationError("--threshold applies to --compare only.") }
            guard (0...1).contains(threshold) else { throw ValidationError("--threshold must be from 0 to 1; got \(threshold).") }
        }
    }

    func request() throws -> ScreenshotRequest {
        ScreenshotRequest(
            scale: try scale.map(ScreenshotScale.parse) ?? .native,
            region: try region.map { try PointRegion.parse($0) },
            format: try ScreenCapture.resolveFormat(named: format, quality: quality, outputPath: output)
        )
    }

    /// The masks the flags ask for; `batchDefault` is `batch --mask-secure` or `--no-mask-secure`, which a step's own flag beats.
    /// When `gated`, password masking turned off is refused for an agent until a person confirmed it in this process.
    func maskPlan(batchDefault: Bool? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, gated: Bool = true) throws -> MaskPlan {
        try maskOptions.plan(batchDefault: batchDefault, environment: environment, gated: gated)
    }

    func run() async throws {
        let request = try request()
        if try !maskPlan(gated: false).secure { try await UnmaskedConsent.confirm(command: "screenshot") }
        let logger = OffsiderLogger()
        let watchdog = DeviceWatchdog()
        let route = try await DeviceRouter.routeForInput(deviceOption.id, logger: logger, watchdog: watchdog, locking: false)
        await appOption.apply(to: route)
        let console = Console.current
        let masks = try await masksWithRunDefaults(maskPlan(), device: route.device)
        let shot = try await pickingWidget(on: route, watchdog: watchdog)
        let report = try await console.progress("Capturing the screen") {
            try await watchdog.guardingSetup(device: deviceOption.id) { try await route.backend.prepare() }
            let standing = try MaskConfigs.current()?.config.plan
            if (standing.map(masks.union) ?? masks).needsTree { try await watchdog.guardingTreeStart(on: route) }
            // The bound also covers a --wait-lock wait, since an Android mask's tree read takes the device's lock.
            return try await watchdog.guardingRead(of: route.device, extra: DeviceClaims.current.longestWait) {
                try await PhoneRead.$overSystemWindow.withValue(true) {
                    try await shot.take(request, on: route, masks: masks, plain: !json, recover: true)
                }
            }
        }

        guard let comparison = report.comparison else {
            if json {
                console.data(report.jsonLine() + "\n")
            } else if let path = report.path {
                console.show(ReadPersonView.screenshot(report, path: path))
            }
            return
        }
        if json {
            console.data(comparison.summary + "\n", to: .err)
            console.data(report.jsonLine() + "\n")
        } else {
            console.show(ReadPersonView.comparison(report, comparison))
        }
        if !comparison.met {
            throw ExitCode(OffsiderExitCode.unverified.rawValue)
        }
    }

    /// Standalone: a tree mask reads one fresh tree; without one, no tree is read. `plain` allows writing the device's PNG as it came.
    @MainActor
    func take(_ request: ScreenshotRequest, on route: DeviceRouter.Route, masks: MaskPlan, plain: Bool = false, recover: Bool = false) async throws -> ScreenshotReport {
        try await take(request, on: route, masks: masks, plain: plain, recover: recover) {
            guard let reader = route.backend as? any MaskTreeReading else {
                return try await route.backend.readingWithGaps(on: route.device) { try await route.backend.accessibilityTree(for: route.device) }
            }
            return try await reader.maskTree(for: route.device)
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = (ContinuousClock.now - start).components
        return Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    }

    /// An Android PNG at native scale with nothing to crop, paint or compare is written as the device sent it, sized from its header, with no screen read.
    func isPlain(_ request: ScreenshotRequest, masks: MaskPlan, platform: DevicePlatform) -> Bool {
        platform == .android && request.format == .png && request.scale == .native && request.region == nil
            && masks.isEmpty && compare == nil && displayOption.id == nil
    }

    /// Captures, paints `masks` (reading the tree from `tree` only when a mask needs it), writes the image when asked and compares; prints only the stderr notes.
    @MainActor
    func take(
        _ request: ScreenshotRequest,
        on route: DeviceRouter.Route,
        masks: MaskPlan,
        plain: Bool = false,
        recover: Bool = false,
        tree treeSource: @MainActor () async throws -> UITree
    ) async throws -> ScreenshotReport {
        var report = try await capture(request, on: route, masks: masks, plain: plain, recover: recover, tree: treeSource)
        report.captureSource = (route.backend as? any CaptureSourceReporting)?.captureSource(for: route.device)
        report.unnamed = output == nil && report.path != nil
        return report
    }

    @MainActor
    private func capture(
        _ asked: ScreenshotRequest,
        on route: DeviceRouter.Route,
        masks requested: MaskPlan,
        plain: Bool,
        recover: Bool,
        tree treeSource: @MainActor () async throws -> UITree
    ) async throws -> ScreenshotReport {
        let backend = route.backend
        var request = asked
        let own = requested
        let config = try MaskConfigs.current()?.config
        var masks = config.map { requested.union($0.plan) } ?? requested
        try await backend.prepare()
        let booted = try await backend.requireBootedDevice(route.device)
        let recorder = EvidenceRecorder.current
        let token = try recorder.begin(device: booted.id, kind: "screenshot")
        // The app beneath a permission prompt cannot be read, so its masks cannot be proved: the capture shows the prompt alone.
        let prompt = widget ? nil : try await (backend as? any AppPromptCapturing)?.promptOverSelectedApp(on: booted.id)
        if let prompt {
            guard let screen = try? await backend.screenInfo(for: booted.id) else {
                throw MaskUnproven(detail: "A permission prompt is in front and the screen's size could not be read, so the app beneath it cannot be painted")
            }
            masks.regions += prompt.outside(on: UIFrame(x: 0, y: 0, width: screen.width, height: screen.height))
        }
        let shownWidget = widget ? try await chosenWidget(on: route) : nil
        if let shownWidget { request.region = shownWidget.crop }

        var devicePNG: Data?
        if plain, isPlain(request, masks: masks, platform: route.device.platform) {
            let started = ContinuousClock.now
            let png = try await backend.screenshotPNG(for: booted.id)
            if let size = PNGHeader.size(of: png) {
                var report = try writePlain(png, size: size, booted: booted, token: token, recorder: recorder)
                report.captureMs = Self.milliseconds(since: started)
                report.systemWindow = Self.namedSystemWindow(on: backend, device: booted.id)
                return report
            }
            devicePNG = png
        }

        let baseline = try compare.map(ScreenCapture.readBaseline)
        let selected = try await displayOption.resolve(on: backend, device: booted.id, deviceName: deviceOption.id)
        var tree: UITree?
        var treeReadMs: Int?
        if masks.needsTree {
            if let selected, !selected.display.active {
                throw MaskUnproven(detail: "The \(selected.display.descriptor.screenDisplay.id) display is not active and the accessibility tree describes the active display only")
            }
            // Read before the capture, so the frames describe the screen the pixels show.
            let started = ContinuousClock.now
            tree = try await Timings.measure("accessibility") {
                if let shownWidget { return try await shownWidget.capturer.widgetMaskTree(on: booted.id) }
                return try await treeSource()
            }
            treeReadMs = Self.milliseconds(since: started)
        }
        let revealed = tree != nil && masks.secure ? await TreeCache.revealedSecrets(for: booted.id, backend: backend) : nil
        let captureStarted = ContinuousClock.now
        if let shownWidget {
            devicePNG = try await shownWidget.capturer.widgetFullScreenPNG(on: booted.id)
            try await Self.requireStill(shownWidget, on: booted.id)
        }
        var capture: CapturedScreen
        if let devicePNG {
            capture = try ScreenCapture.make(png: devicePNG, platform: route.device.platform, screen: try? await backend.screenInfo(for: booted.id))
        } else if let selected {
            guard let capturer = backend as? any DisplayCapturing else {
                throw CLIError(errorDescription: "--display is not available for \(deviceOption.id) yet. Omit it to capture the active display.", reason: .notSupported)
            }
            capture = try await ScreenCapture.capture(capturer, device: booted.id, display: selected.display, posture: selected.list.posture)
        } else {
            capture = try await ScreenCapture.capture(backend, device: booted.id)
        }
        let captureMs = Self.milliseconds(since: captureStarted)
        var recovered: String?
        var mayBeFrozen = false
        if let read = tree, selected == nil, shownWidget == nil {
            let shown = try await FrozenDisplay.screen(capture, tree: read, device: booted.id, restart: recover ? FrozenDisplay.restart(on: backend, device: booted.id) : nil) {
                let tree = try await treeSource()
                return FrozenDisplay.Shot(capture: try await ScreenCapture.capture(backend, device: booted.id), tree: tree)
            }
            (capture, tree, mayBeFrozen) = (shown.shot.capture, shown.shot.tree, shown.unproven)
            if shown.recovered {
                recovered = "display"
                recorder.update(token) { $0.recovered = "display" }
            }
        }
        let systemWindow = shownWidget == nil ? Self.namedSystemWindow(on: backend, device: booted.id, quiet: prompt != nil) : nil
        var masked: ScreenCapture.MaskResult?
        if !masks.isEmpty {
            let behind = shownWidget == nil
                ? await ScreenCapture.behindModal(tree, plan: masks, screen: capture.screen, device: booted.id, backend: backend) : nil
            let hidden = await ScreenCapture.hiddenText(in: capture, behind: behind, tree: tree, plan: masks)
            let remembered = ScreenCapture.remembered(behind, hidden: hidden)
            if behind?.modal.byMemory == true, let hidden, !hidden.unread { DeviceActivityLedger.current.recordBeneath(shown: hidden.modalShown, on: booted.id) }
            var result = try Timings.measure("mask") {
                try ScreenCapture.masking(capture, plan: masks, tree: tree, revealed: revealed, hidden: hidden, remembered: remembered)
            }
            if let config {
                // The file's selectors are standing masks, so one that matches nothing on this screen is not worth a warning; `--json` still names its ids.
                let quiet = config.selectorNames.subtracting(Self.selectorNames(own))
                let idle = quiet.intersection(result.unmatched).subtracting(result.remembered)
                result.fileUnmatched = config.plan.ids.filter { idle.contains("--mask-id \($0)") }
                result.unmatched.removeAll(where: quiet.contains)
            }
            if mayBeFrozen, result.unproven == nil { result.unproven = FrozenDisplay.unprovenReason }
            if let prompt {
                result.unproven = "prompt"
                Console.current.notice(.warning(
                    "Only the prompt shows; the app beneath is painted",
                    agent: "a permission prompt for \(prompt.app) is in front, so this capture shows the prompt alone: the app beneath cannot be read, so everything outside the prompt is painted (maskUnproven). `offsider alert` answers it."
                ))
            }
            capture = result.capture
            masked = result
            let console = Console.current
            // Under a permission prompt everything outside it is painted, and the prompt's own note says so.
            if prompt == nil {
                if !result.remembered.isEmpty {
                    console.notice(ScreenCapture.rememberedNotice(result.remembered, subject: "the image"))
                }
                if result.unlistedEmails > 0 {
                    console.notice(ScreenCapture.unlistedEmailNotice(result.unlistedEmails, subject: "the image"))
                } else if let unproven = result.unproven, unproven != "remembered", unproven != FrozenDisplay.unprovenReason {
                    console.notice(ScreenCapture.unprovenNotice(unproven, subject: "the image"))
                }
            }
            // A selector painted where the cache last saw it is named in that warning instead.
            let missed = result.unmatched.filter { !result.remembered.contains($0) }
            if !missed.isEmpty {
                let names = missed.joined(separator: ", ")
                console.notice(.warning("Nothing matched \(names), so nothing was painted for it", agent: "nothing matched \(names), so nothing was painted for it."))
            }
            let skipped = result.skipped?.values.reduce(0, +) ?? 0
            if skipped > 0 {
                let matches = skipped == 1 ? "1 match" : "\(skipped) matches"
                console.notice(.note(
                    "Left \(matches) beneath a page unpainted",
                    agent: "--mask-skip-beneath left \(matches) on a screen beneath a page unpainted (skippedBeneath)."
                ))
            }
            let beneath = result.beneath.values.reduce(0, +)
            if beneath > 0 {
                let skippable = !masks.skipsBeneath && result.beneath.keys.contains(where: \.skippableBeneath)
                let advice = skippable ? "; --mask-skip-beneath leaves them unpainted" : ""
                let painted = beneath == 1 ? "1 mask was" : "\(beneath) masks were"
                console.notice(.note(
                    "\(painted) painted beneath a page, so black boxes can cover the page on top\(advice)",
                    agent: "\(painted) painted for elements on a screen beneath a page, so black boxes can sit over the page on top (maskedBeneath)\(advice)."
                ))
            }
        }
        let rendered = try ScreenCapture.render(capture, request: request)

        var path: String?
        var keptOneDay = false
        if output != nil || (compare == nil && token == nil) {
            let moved = output == nil ? try Self.unnamedFolder() : nil
            let target = try ScreenCapture.outputURL(path: output ?? moved, prefix: ScreenCapture.defaultPrefix(for: booted.id), deviceName: booted.name, format: request.format)
            let url = try ScreenCapture.write(try rendered.encoded(as: request.format), to: target)
            path = url.path
            keptOneDay = moved != nil
            Self.saved(url.path, width: rendered.image.width, height: rendered.image.height)
            if moved != nil, Self.announcesSaved { Console.current.notice(Self.outsideCheckoutNotice(url.path)) }
        }
        var runFile: String?
        if let token {
            runFile = try Self.writeRunCopy(try rendered.encoded(as: request.format), format: request.format, token: token, recorder: recorder, otherCopy: path)
            recorder.update(token) { entry in
                entry.output = path
                entry.masked = masked.map { $0.painted.values.reduce(0, +) }
                entry.skippedBeneath = masked?.skipped.map { $0.values.reduce(0, +) }
                entry.maskUnproven = masked?.unproven
            }
            if path == nil, let runFile {
                path = runFile
                Self.saved(runFile, width: rendered.image.width, height: rendered.image.height)
            }
        }

        guard let compare, let baseline else {
            var report = rendered.report(path: path, format: request.format, capture: capture, masks: masked)
            report.runFile = runFile
            report.keptOneDay = keptOneDay
            report.treeReadMs = treeReadMs
            report.captureMs = captureMs
            report.systemWindow = systemWindow
            report.widget = shownWidget?.report
            report.recovered = recovered
            return report
        }

        if ScreenImage.isJPEG(baseline) {
            Console.current.notice(.warning(
                "A JPEG baseline can read as changed; prefer PNG", agent: "JPEG baselines can read as changed because of compression artefacts; prefer PNG."
            ))
        }
        let bands = await backend.volatileScreenBands(for: booted.id)
        var (result, diffImage) = try ScreenCapture.comparison(
            rendered, capture: capture, baseline: baseline, baselinePath: compare, bands: bands, threshold: threshold ?? 0
        )
        result.expected = expect ?? .changed
        var report = rendered.report(path: path, format: path == nil ? nil : request.format, capture: capture, comparison: result, masks: masked)
        report.runFile = runFile
        report.treeReadMs = treeReadMs
        report.captureMs = captureMs
        report.systemWindow = systemWindow
        report.widget = shownWidget?.report
        report.recovered = recovered
        recorder.update(token) { entry in
            entry.changed = result.outcome == .changed
            entry.expect = result.expected.rawValue
        }
        if diffOutput != nil {
            let target = try ScreenCapture.outputURL(path: diffOutput, prefix: "Screenshot Diff", deviceName: booted.name, format: .png)
            let url = try ScreenCapture.write(try ScreenImage.encode(diffImage, as: .png), to: target)
            report.diffPath = url.path
            ReadPersonView.saved("Diff saved to \(url.path)", person: "Diff saved to \(TerminalText.homePath(url.path))")
        }
        if let token, runFile != nil, (result.pixels?.changedPixels ?? 0) > 0, let diffPath = try recorder.diffPath(token) {
            do {
                try RunFolder.writeNew(ScreenImage.encode(diffImage, as: .png), toPath: diffPath, free: DiskSpace.free)
            } catch {
                recorder.update(token) { $0.diff = nil }
                let reason = TerminalText.line(error.localizedDescription)
                Console.current.notice(.warning(
                    "Could not write the run's diff to \(TerminalText.homePath(diffPath)): \(reason)", agent: "could not write the run's diff to \(diffPath): \(reason)"
                ))
            }
        }
        return report
    }

    /// Where a capture with no run and no `--output` goes when the current folder is a git work tree, where an untracked picture is one `git add` from a commit: the private `captures/`, cleared of captures over a day old. Nil elsewhere, which keeps the current folder.
    nonisolated static func folderOutsideCheckout(
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        captures: () throws -> String = {
            let folder = try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.capturesDirectoryName)
            CapturesFolder.pruneIfDue(folder)
            return folder
        }
    ) throws -> String? {
        guard GitWorkTree.root(containing: currentDirectory) != nil else { return nil }
        return try captures()
    }

    /// Tests bind their own, so none writes into this Mac's private directory.
    @TaskLocal static var unnamedFolder: @Sendable () throws -> String? = { try folderOutsideCheckout() }

    nonisolated static func outsideCheckoutNotice(_ path: String) -> Notice {
        .note(
            "Saved outside this git checkout: \(TerminalText.homePath(path))",
            agent: "No run is recording and this folder is a git checkout, so the capture went to \(path). Pass --output to choose the file, or record every capture in one folder with `offsider run start <folder>`."
        )
    }

    /// Writes the device's PNG unchanged to `--output` or the default name, and into any run; the report carries only its path and size.
    @MainActor
    private func writePlain(
        _ png: Data, size: (width: Int, height: Int), booted: BootedDevice,
        token: EvidenceRecorder.Token?, recorder: EvidenceRecorder
    ) throws -> ScreenshotReport {
        var path: String?
        var keptOneDay = false
        if output != nil || token == nil {
            let moved = output == nil ? try Self.unnamedFolder() : nil
            let target = try ScreenCapture.outputURL(path: output ?? moved, prefix: ScreenCapture.defaultPrefix(for: booted.id), deviceName: booted.name, format: .png)
            let url = try ScreenCapture.write(png, to: target)
            path = url.path
            keptOneDay = moved != nil
            Self.saved(url.path, width: size.width, height: size.height)
            if moved != nil, Self.announcesSaved { Console.current.notice(Self.outsideCheckoutNotice(url.path)) }
        }
        var runFile: String?
        if let token {
            runFile = try Self.writeRunCopy(png, format: .png, token: token, recorder: recorder, otherCopy: path)
            recorder.update(token) { $0.output = path }
            if path == nil, let runFile {
                path = runFile
                Self.saved(runFile, width: size.width, height: size.height)
            }
        }
        var report = ScreenshotReport(path: path, width: size.width, height: size.height, pixelsPerPoint: nil, region: nil, orientation: nil, upright: true, format: .png)
        report.runFile = runFile
        report.keptOneDay = keptOneDay
        return report
    }

    /// The run's copy; when it is the only copy and cannot be written, the command fails with `run_unavailable`.
    @MainActor
    private static func writeRunCopy(_ encoded: Data, format: ImageFormat, token: EvidenceRecorder.Token, recorder: EvidenceRecorder, otherCopy: String?) throws -> String? {
        do {
            let runPath = try recorder.reserveFile(token, extension: format.fileExtension)
            try RunFolder.writeNew(encoded, toPath: runPath, free: DiskSpace.free)
            return runPath
        } catch {
            recorder.update(token) { $0.file = nil }
            if error is DiskFull || (error as? PrivateDirectoryError)?.isDiskFull == true { throw error }
            let message = "Could not write the screenshot into the run: \(OffsiderCommand.message(for: error))"
            guard otherCopy != nil else {
                throw CLIError(errorDescription: message + ". Fix the run folder, or stop the run with `offsider run stop`.", reason: .runUnavailable, hint: "offsider run status")
            }
            let shown = TerminalText.line(message, cap: TerminalText.maxErrorCharacters)
            Console.current.notice(.warning("\(shown); the --output copy was written", agent: "\(shown); the --output copy was written."))
            return nil
        }
    }

    /// The capture's own masks with the run's added, so a capture never drops a run mask; only --mask-skip-beneath leaves one unpainted beneath a page.
    @MainActor
    func masksWithRunDefaults(_ own: MaskPlan, device: DeviceID? = nil) throws -> MaskPlan {
        guard let defaults = try EvidenceRecorder.current.defaultMasks(device: device) else { return own }
        return own.union(defaults)
    }

    /// `--mask-id x` and the like, as `MaskResult.unmatched` names them.
    static func selectorNames(_ plan: MaskPlan) -> Set<String> {
        MaskConfig(ids: plan.ids, labels: plan.labels, labelContains: plan.labelsContaining, valuePatterns: plan.texts).selectorNames
    }

    /// The system window this capture went ahead under, named on stderr; nil when there is none.
    @MainActor
    private static func namedSystemWindow(on backend: any DeviceBackend, device: DeviceID, quiet: Bool = false) -> UITreeContext.Window? {
        guard let window = (backend as? any SystemWindowReporting)?.systemWindow(for: device) else { return nil }
        guard !quiet else { return window }
        let name = TerminalText.quoted(TerminalText.line(window.title ?? window.package ?? "untitled", cap: 60))
        Console.current.notice(.note(
            "System window in front: \(name). Input stays refused",
            agent: "a system window (\(name)) is over the allowed app, which still holds focus; only describe-ui and screenshot read it, and input stays refused (systemWindow)."
        ))
        return window
    }

    /// Off in `batch --compact`, whose one line names the capture: no `Screenshot saved to` and no note on where it went.
    @TaskLocal static var announcesSaved = true

    /// `Screenshot saved to <path> (W x H px)` on stderr for an agent; a person reads the receipt.
    private static func saved(_ path: String, width: Int, height: Int) {
        guard announcesSaved else { return }
        let size = "\(width) x \(height) px"
        ReadPersonView.saved("Screenshot saved to \(path) (\(size))", person: "Screenshot saved to \(TerminalText.homePath(path)) · \(size)")
    }
}

/// The one widget a `--widget` capture holds to, and what can read and capture it.
struct ChosenWidget {
    let capturer: any WidgetCapturing
    let app: String
    let widget: HomeWidget
    let nth: Int
    let count: Int

    var report: ScreenshotReport.Widget {
        ScreenshotReport.Widget(app: app, label: widget.label, nth: nth, count: count)
    }

    /// The widget's frame less a point each side, as a crop rounds outward to whole pixels and the launcher can set widgets edge to edge.
    var crop: PointRegion {
        let frame = widget.frame
        let inset = min(1, min(frame.width, frame.height) / 4)
        return PointRegion(x: frame.x + inset, y: frame.y + inset, width: frame.width - 2 * inset, height: frame.height - 2 * inset)
    }
}

extension Screenshot {
    /// The app's widget this command captures; several with no `--widget-nth` is a usage error that names each.
    @MainActor
    func chosenWidget(on route: DeviceRouter.Route) async throws -> ChosenWidget {
        guard let capturer = route.backend as? any WidgetCapturing else {
            throw CLIError(errorDescription: "--widget is for Android. On an iOS simulator, capture the home screen with --region.", reason: .notSupported)
        }
        let app = try Self.widgetApp(appOption.bundleID, route: route)
        let widgets = try await capturer.widgets(of: app, on: route.device)
        if widgets.count > 1, widgetNth == nil {
            let rows = widgets.enumerated().map { "\($0.offset + 1): \($0.element.frame.summary)" }.joined(separator: "; ")
            throw CLIError(
                errorDescription: "\(widgets.count) of \(app)'s widgets are on the screen (\(rows)), so Offsider captured nothing. Name one with --widget-nth.",
                reason: .selectorAmbiguous,
                hint: "--widget-nth 1"
            )
        }
        let nth = widgetNth ?? 1
        guard nth <= widgets.count else {
            throw CLIError(errorDescription: "--widget-nth \(nth) asks for more than the \(widgets.count) of \(app)'s widgets on the screen, so Offsider captured nothing.", reason: .usage)
        }
        return ChosenWidget(capturer: capturer, app: app, widget: widgets[nth - 1], nth: nth, count: widgets.count)
    }

    /// `--app`, else offsider.login.json's package, else the allowance's only pinned app; on a phone the allowance must permit it.
    @MainActor
    static func widgetApp(_ explicit: String?, route: DeviceRouter.Route, gate: DevicePolicyGate = .current, profile: () throws -> LoginProfile? = { try LoginProfiles.implicit() }) throws -> String {
        try route.app(named: explicit, gate: gate, profile: profile) {
            CLIError(
                errorDescription: "--widget needs the app: pass --app <package>, or name it in offsider.login.json.",
                reason: .usage,
                hint: "offsider screenshot --widget --app <package> --device \(route.device.rawValue)"
            )
        }
    }

    /// A page turned or a window opened during the capture would put something else in the crop, so the image is dropped before anything is written.
    @MainActor
    static func requireStill(_ shown: ChosenWidget, on device: DeviceID) async throws {
        let now = try await shown.capturer.widgets(of: shown.app, on: device)
        guard now.count == shown.count, now.contains(where: { $0.frame == shown.widget.frame }) else {
            throw CLIError(errorDescription: "The home screen changed during the capture, so Offsider wrote nothing. Retry.", reason: .widgetNotShown)
        }
    }

    /// On a person's terminal, a menu when several of the app's widgets show; else this command as it was given.
    @MainActor
    func pickingWidget(on route: DeviceRouter.Route, watchdog: DeviceWatchdog) async throws -> Screenshot {
        guard widget, widgetNth == nil, OutputProfile.gated == .person, PersonPresence.terminal() else { return self }
        let widgets: [HomeWidget] = try await Console.current.progress("Looking for the widget") {
            guard let capturer = route.backend as? any WidgetCapturing else { return [] }
            try await watchdog.guardingSetup(device: deviceOption.id) { try await route.backend.prepare() }
            return try await watchdog.guardingRead(of: route.device, extra: DeviceClaims.current.longestWait) {
                try await capturer.widgets(of: try Self.widgetApp(appOption.bundleID, route: route), on: route.device)
            }
        }
        guard widgets.count > 1 else { return self }
        let index = try TerminalPrompt.run(cancelled: "Cancelled; nothing was captured.") { prompt in
            try prompt.choose("Which widget?", rows: widgets.map { MenuRow(nil, [TerminalText.line($0.label ?? "Widget", cap: 40), $0.frame.summary]) })
        }
        var shot = self
        shot.widgetNth = index + 1
        return shot
    }
}

/// `--no-mask-secure` and `OFFSIDER_MASK_SECURE=0` show password fields, so for an agent a person confirms them first.
enum UnmaskedConsent {
    /// Whether a person confirmed; only `confirm` can say so.
    final class Record: Sendable {
        private let given = Mutex(false)
        var isGiven: Bool { given.withLock { $0 } }
        fileprivate func give() { given.withLock { $0 = true } }
    }

    /// One per process; a test binds its own, so a confirmation in one never opens the gate in another.
    @TaskLocal static var record = Record()
    static var confirmed: Bool { record.isGiven }

    static let managedOutcome = "Nothing was captured or read."

    static let refusal = "Password fields stay masked when an agent runs this. Nothing was captured. "
        + "Run it from your own terminal, or keep the mask and hide other fields with --mask-id."

    /// Refuses for an agent unless a person confirmed in this process; a person at a terminal is never asked.
    static func require(profile: OutputProfile = .gated) throws {
        try CLIError.requireManaged(.forceMasks, outcome: managedOutcome)
        guard profile == .agent, !confirmed else { return }
        throw CLIError.personRequired(refusal, ask: PersonPresence.terminalAsk())
    }

    /// For an agent: a terminal on standard input, then Touch ID or the password; refused without either.
    static func confirm(command: String, profile: OutputProfile = .gated) async throws {
        try await confirm(reason: "\(command) with password fields unmasked", refusal: refusal, profile: profile)
    }

    /// `reason` completes macOS's sentence "offsider is trying to ..."; `refusal` is the agent's answer with no terminal.
    static func confirm(reason: String, refusal: String, profile: OutputProfile = .gated) async throws {
        try CLIError.requireManaged(.forceMasks, outcome: managedOutcome)
        guard profile == .agent, !confirmed else { return }
        guard PersonPresence.terminal() else { throw CLIError.personRequired(refusal, ask: PersonPresence.terminalAsk()) }
        try await PersonPresence.confirm(reason: reason)
        record.give()
    }
}
