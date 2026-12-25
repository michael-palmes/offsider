import Foundation

public enum ScreenCompare {
    public enum Outcome: String, CaseIterable, Equatable, Sendable {
        case changed
        case unchanged
    }

    /// Pixel counts beside the tile verdict, by block when captures carry noise; they never change it.
    public struct PixelCounts: Equatable, Sendable {
        public let changedPixels: Int
        public let comparedPixels: Int
        public let bounds: PixelRect?

        public init(changedPixels: Int, comparedPixels: Int, bounds: PixelRect?) {
            self.changedPixels = changedPixels
            self.comparedPixels = comparedPixels
            self.bounds = bounds
        }
    }

    public struct Result: Equatable, Sendable {
        public let changedTiles: Int
        public let comparedTiles: Int
        public let changedFraction: Double
        public let outcome: Outcome
        public var pixels: PixelCounts?
        /// What `--expect` asked for; the compare passes only when the outcome matches it.
        public var expected: Outcome

        public init(changedTiles: Int, comparedTiles: Int, changedFraction: Double, outcome: Outcome, pixels: PixelCounts? = nil, expected: Outcome = .changed) {
            self.changedTiles = changedTiles
            self.comparedTiles = comparedTiles
            self.changedFraction = changedFraction
            self.outcome = outcome
            self.pixels = pixels
            self.expected = expected
        }

        public var met: Bool { outcome == expected }

        /// "Changed: 37 of 512 tiles (7.2%), 1830 pixels" or "Unchanged: 0 of 512 tiles, 0 pixels", naming an `--expect unchanged` it missed.
        public var summary: String {
            let counts = "\(changedTiles) of \(comparedTiles) tiles"
            let pixelCount = pixels.map { ", \($0.changedPixels) \($0.changedPixels == 1 ? "pixel" : "pixels")" } ?? ""
            let missed = !met && expected == .unchanged ? ", expected unchanged" : ""
            switch outcome {
            case .changed:
                return "Changed: \(counts) (\(percentage))\(pixelCount)\(missed)"
            case .unchanged:
                return changedTiles == 0 ? "Unchanged: \(counts)\(pixelCount)" : "Unchanged: \(counts) (\(percentage))\(pixelCount), within the threshold"
            }
        }

        private var percentage: String {
            unsafe String(format: "%.1f%%", changedFraction * 100)
        }
    }

    /// Changed only when strictly more than `threshold` of the compared tiles differ.
    public static func outcome(changedFraction: Double, threshold: Double) -> Outcome {
        changedFraction > threshold ? .changed : .unchanged
    }

    /// Nil when the fingerprints cover different sizes or grids.
    public static func compare(_ baseline: ImageFingerprint, _ current: ImageFingerprint, threshold: Double) -> Result? {
        guard let changed = baseline.changedTiles(comparedTo: current),
              let fraction = baseline.changedFraction(comparedTo: current) else {
            return nil
        }
        return Result(
            changedTiles: changed.count,
            comparedTiles: min(baseline.comparedTileCount, current.comparedTileCount),
            changedFraction: fraction,
            outcome: outcome(changedFraction: fraction, threshold: threshold)
        )
    }
}

/// What `screenshot --json` prints: one object, `pixelsPerPoint` after scaling.
public struct ScreenshotReport: Equatable, Sendable {
    public var path: String?
    /// The copy in the evidence run's folder, when a run is active.
    public var runFile: String?
    /// True when no `--output` named the file at `path`, so only a report can say where it is.
    public var unnamed = false
    /// True when `path` is in the private `captures/` folder, which deletes files over a day old.
    public var keptOneDay = false
    public var width: Int
    public var height: Int
    public var pixelsPerPoint: Double?
    public var region: PointRegion?
    /// The screen's shape, `portrait` or `landscape`.
    public var orientation: String?
    public var rotation: Int?
    public var display: ScreenDisplay?
    public var posture: Posture?
    public var upright: Bool
    public var format: ImageFormat?
    /// How the device captured it, such as `stream` or `devicectl` on an iPhone or iPad; nil where there is one way.
    public var captureSource: String?
    /// Milliseconds the mask's tree read took; nil when no mask read a tree.
    public var treeReadMs: Int?
    /// Milliseconds the device took to hand over the image.
    public var captureMs: Int?
    public var comparison: ScreenCompare.Result?
    /// Rectangles painted per kind asked for; nil unless a mask was asked for.
    public var maskedBy: [MaskKind: Int]?
    /// Of those, the rectangles painted for elements on a screen beneath a page; empty when none were.
    public var maskedBeneath: [MaskKind: Int]
    /// Matches `--mask-skip-beneath` left unpainted beneath a page, per skippable kind asked for; nil without the flag.
    public var skippedBeneath: [MaskKind: Int]?
    /// Where `--diff-output` wrote the diff image.
    public var diffPath: String?
    /// The mask selectors that matched nothing, such as `--mask-id profile-email`.
    public var maskUnmatched: [String]
    /// The ids in `offsider.mask.json` that matched nothing on this screen, as most do on a screen they are not for; ids alone, as the file's labels and patterns can hold what it hides.
    public var maskFileUnmatched: [String] = []
    /// `modal` when the tree could not show what is drawn behind a modal window, so masks may have missed it.
    public var maskUnproven: String?
    /// The system window over the allowed app that this capture shows; input stays refused beneath it.
    public var systemWindow: UITreeContext.Window?
    /// The widget a `--widget` capture holds to.
    public var widget: Widget?
    /// `display` when this capture came after Offsider pressed Lock, then Home, on a simulator whose display looked frozen; nil otherwise.
    public var recovered: String?

    /// One widget of the named app, cropped out of the home screen.
    public struct Widget: Equatable, Sendable {
        public let app: String
        public let label: String?
        /// Its place in reading order, from 1, among the app's widgets on the screen.
        public let nth: Int
        public let count: Int

        public init(app: String, label: String?, nth: Int, count: Int) {
            self.app = app
            self.label = label
            self.nth = nth
            self.count = count
        }
    }

    public init(
        path: String?,
        width: Int,
        height: Int,
        pixelsPerPoint: Double?,
        region: PointRegion?,
        orientation: String?,
        rotation: Int? = nil,
        display: ScreenDisplay? = nil,
        posture: Posture? = nil,
        upright: Bool,
        format: ImageFormat?,
        comparison: ScreenCompare.Result? = nil,
        maskedBy: [MaskKind: Int]? = nil,
        maskedBeneath: [MaskKind: Int] = [:],
        skippedBeneath: [MaskKind: Int]? = nil,
        maskUnmatched: [String] = [],
        maskUnproven: String? = nil,
        diffPath: String? = nil
    ) {
        self.path = path
        self.width = width
        self.height = height
        self.pixelsPerPoint = pixelsPerPoint
        self.region = region
        self.orientation = orientation
        self.rotation = rotation
        self.display = display
        self.posture = posture
        self.upright = upright
        self.format = format
        self.comparison = comparison
        self.maskedBy = maskedBy
        self.maskedBeneath = maskedBeneath
        self.skippedBeneath = skippedBeneath
        self.maskUnmatched = maskUnmatched
        self.maskUnproven = maskUnproven
        self.diffPath = diffPath
    }

    /// Every rectangle painted, by any mask; nil unless a mask was asked for.
    public var masked: Int? {
        maskedBy.map { $0.values.reduce(0, +) }
    }

    public func jsonLine() -> String {
        UntrustedPaths.marked(.object(jsonMembers), Self.untrustedPaths).rendered(compact: true)
    }

    /// The device's own words in a system window's title and a widget's label.
    static let untrustedPaths = ["systemWindow.title", "widget.label"]

    var jsonMembers: [(String, OrderedJSON)] {
        var members: [(String, OrderedJSON)] = [
            ("path", .optional(path, OrderedJSON.string)),
        ]
        if let runFile {
            members.append(("runFile", .string(runFile)))
        }
        members += [
            ("width", .integer(width)),
            ("height", .integer(height)),
            ("pixelsPerPoint", .optional(pixelsPerPoint.map(Self.rounded), OrderedJSON.number)),
            ("region", .optional(region) { region in
                .object([
                    ("x", .number(Self.rounded(region.x))),
                    ("y", .number(Self.rounded(region.y))),
                    ("width", .number(Self.rounded(region.width))),
                    ("height", .number(Self.rounded(region.height))),
                ])
            }),
        ]
        if let recovered {
            members.append(("recovered", .string(recovered)))
        }
        if let systemWindow {
            members.append(("systemWindow", .object([
                ("title", .optional(systemWindow.title, OrderedJSON.string)),
                ("package", .optional(systemWindow.package, OrderedJSON.string)),
                ("readOnly", .bool(systemWindow.readOnly)),
            ])))
        }
        if let widget {
            members.append(("widget", .object([
                ("app", .string(widget.app)),
                ("label", .optional(widget.label, OrderedJSON.string)),
                ("nth", .integer(widget.nth)),
                ("count", .integer(widget.count)),
            ])))
        }
        if let maskedBy, let masked {
            members.append(("masked", .integer(masked)))
            let kinds = MaskKind.allCases.compactMap { kind in maskedBy[kind].map { (kind.rawValue, OrderedJSON.integer($0)) } }
            members.append(("maskedBy", .object(kinds)))
            if !maskedBeneath.isEmpty {
                let beneath = MaskKind.allCases.compactMap { kind in maskedBeneath[kind].map { (kind.rawValue, OrderedJSON.integer($0)) } }
                members.append(("maskedBeneath", .object(beneath)))
            }
            if let skippedBeneath {
                let skipped = MaskKind.allCases.compactMap { kind in skippedBeneath[kind].map { (kind.rawValue, OrderedJSON.integer($0)) } }
                members.append(("skippedBeneath", .object(skipped)))
            }
            if !maskUnmatched.isEmpty {
                members.append(("maskUnmatched", .array(maskUnmatched.map(OrderedJSON.string))))
            }
            if !maskFileUnmatched.isEmpty {
                members.append(("maskFileUnmatched", .array(maskFileUnmatched.map(OrderedJSON.string))))
            }
            if let maskUnproven {
                members.append(("maskUnproven", .string(maskUnproven)))
            }
        }
        members += [
            ("orientation", .optional(orientation, OrderedJSON.string)),
            ("rotation", .optional(rotation, OrderedJSON.integer)),
            ("display", display.map(\.jsonValue) ?? .null),
            ("posture", .optional(posture?.rawValue, OrderedJSON.string)),
            ("upright", .bool(upright)),
            ("format", .optional(format?.name, OrderedJSON.string)),
        ]
        if let captureSource {
            members.append(("capture", .string(captureSource)))
        }
        if let treeReadMs {
            members.append(("treeReadMs", .integer(treeReadMs)))
        }
        if let captureMs {
            members.append(("captureMs", .integer(captureMs)))
        }
        if let comparison {
            members += [
                ("changed", .bool(comparison.outcome == .changed)),
                ("expected", .string(comparison.expected.rawValue)),
                ("met", .bool(comparison.met)),
                ("changedTiles", .integer(comparison.changedTiles)),
                ("comparedTiles", .integer(comparison.comparedTiles)),
                ("changedFraction", .number((comparison.changedFraction * 10_000).rounded() / 10_000)),
            ]
            if let pixels = comparison.pixels {
                members += [
                    ("changedPixels", .integer(pixels.changedPixels)),
                    ("comparedPixels", .integer(pixels.comparedPixels)),
                    ("changedBounds", .optional(pixels.bounds) { bounds in
                        .object([("x", .integer(bounds.x)), ("y", .integer(bounds.y)), ("width", .integer(bounds.width)), ("height", .integer(bounds.height))])
                    }),
                ]
            }
            if let diffPath {
                members.append(("diffPath", .string(diffPath)))
            }
        }
        return members
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
