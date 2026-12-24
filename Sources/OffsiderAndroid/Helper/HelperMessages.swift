import Foundation

/// What one dump reads; the defaults match `uiautomator dump --compressed` for the app and its keyboard.
struct HelperDumpOptions: Equatable, Sendable {
    /// "app": the active window and keyboard trees; "all": every window.
    var windows = "app"
    var notImportant = false
    var visibleOnly = true
    var testTags = true
    var idleQuietMs = 100
    var idleTimeoutMs = 500
    /// Whose recent toasts the reply lists: a package, or "front" for the app window the dump reads; nil asks for none.
    var toasts: String? = nil

    static let frontApp = "front"
}

/// One request; `fields` are the op's own keys beside `id` and `op`.
struct HelperRequest: Equatable, Sendable {
    let op: String
    let fields: [String: HelperValue]

    /// Only looks at the screen, so it may be sent once more after a helper that never answered; any other op may have taken effect.
    var isScreenRead: Bool { ["dump", "display", "screenshot"].contains(op) }
    /// Changes nothing on the device, so a fresh helper may take it after one that went before it replied; any other op may have landed.
    var isRepeatable: Bool { isScreenRead || ["ping", "events"].contains(op) }

    static func hello(token: String) -> HelperRequest {
        HelperRequest(op: "hello", fields: ["token": .string(token), "protocol": .int(HelperDex.protocolVersion)])
    }

    static let ping = HelperRequest(op: "ping", fields: [:])
    /// Cancels every finger and key held; a no-op when none is.
    static let release = HelperRequest(op: "release", fields: [:])
    static let display = HelperRequest(op: "display", fields: [:])
    static let quit = HelperRequest(op: "quit", fields: [:])

    static func dump(_ options: HelperDumpOptions) -> HelperRequest {
        var fields: [String: HelperValue] = [
            "windows": .string(options.windows),
            "notImportant": .bool(options.notImportant),
            "visibleOnly": .bool(options.visibleOnly),
            "testTags": .bool(options.testTags),
            "idleQuietMs": .int(options.idleQuietMs),
            "idleTimeoutMs": .int(options.idleTimeoutMs),
        ]
        fields["toasts"] = options.toasts.map(HelperValue.string)
        return HelperRequest(op: "dump", fields: fields)
    }

    /// `ACTION_SET_PROGRESS` in the node's own units; `expect` is the range as dumped, so a changed range is refused as stale.
    static func setProgress(_ node: HelperNodeRef, value: Double, expecting range: HelperRange) -> HelperRequest {
        var ref: [String: HelperValue] = ["generation": .int(node.generation), "index": .int(node.index)]
        ref["className"] = node.className.map(HelperValue.string)
        ref["resourceId"] = node.resourceId.map(HelperValue.string)
        return HelperRequest(op: "setProgress", fields: [
            "node": .object(ref),
            "value": .double(value),
            "expect": .object(["min": .double(range.min), "max": .double(range.max)]),
        ])
    }

    /// Relevant events after `since`, waiting up to `waitMs` for the first.
    static func events(since: Int64, waitMs: Int) -> HelperRequest {
        HelperRequest(op: "events", fields: ["since": .int(Int(since)), "waitMs": .int(waitMs)])
    }

    /// `ACTION_SET_TEXT` on the field with input focus.
    static func setText(_ text: String) -> HelperRequest {
        HelperRequest(op: "setText", fields: ["text": .string(text)])
    }

    /// Pastes over the focused field's whole text; with an expected class or id, the helper refuses any other field (an absent one means none).
    static func paste(expecting field: AndroidFieldInfo?) -> HelperRequest {
        var fields: [String: HelperValue] = [:]
        fields["expectClass"] = field?.className.map(HelperValue.string)
        fields["expectResourceId"] = field?.resourceId.map(HelperValue.string)
        return HelperRequest(op: "paste", fields: fields)
    }

    /// Touch, key, text and pause steps, all checked by the helper before the first is injected.
    static func inject(_ steps: [HelperValue], sync: Bool) -> HelperRequest {
        HelperRequest(op: "inject", fields: ["steps": .array(steps), "sync": .bool(sync)])
    }

    /// Display 0 as "raw" RGBA, "png" or "jpeg"; the frame follows the reply as its own binary frame.
    static func screenshot(format: String, quality: Int? = nil) -> HelperRequest {
        var fields: [String: HelperValue] = ["format": .string(format)]
        fields["quality"] = quality.map(HelperValue.int)
        return HelperRequest(op: "screenshot", fields: fields)
    }

    func adding(_ key: String, _ value: HelperValue) -> HelperRequest {
        HelperRequest(op: op, fields: fields.merging([key: value]) { _, new in new })
    }

    /// The JSON payload with sorted keys, so the same request always encodes the same way.
    func payload(id: Int) throws -> Data {
        var object = fields
        object["id"] = .int(id)
        object["op"] = .string(op)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(object)
    }
}

/// The JSON values requests carry.
indirect enum HelperValue: Encodable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case object([String: HelperValue])
    case array([HelperValue])

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        }
    }
}

/// The fields every frame from the helper may carry: a reply's `id`, `ok` and `error`, or a `bye` event.
struct HelperEnvelope: Decodable, Equatable, Sendable {
    let id: Int?
    let ok: Bool?
    let event: String?
    let reason: String?
    let detail: String?
    let error: HelperErrorBody?
    let eventSeq: Int64?
}

struct HelperErrorBody: Decodable, Error, Equatable, Sendable {
    let code: String
    let message: String
    let detail: String?
    let className: String?
    let resourceId: String?
    /// The field's `InputType` bits, from helper 1.2.0.
    var inputType: Int? = nil
}

struct HelperHello: Decodable, Equatable, Sendable {
    let helper: String
    let `protocol`: Int
    /// The ops this helper answers; absent before protocol 2.
    let ops: [String]?
}

/// The `inject` reply: one entry per step, the event sequence number read before the first event, and the total time.
struct HelperInjectReply: Decodable, Equatable, Sendable {
    struct Step: Decodable, Equatable, Sendable {
        let dispatched: Bool
        let ms: Int
    }

    let steps: [Step]
    let eventSeqBefore: Int64
    let totalMs: Int
}

/// The `screenshot` reply; the frame's bytes arrive as the next frame on the socket.
struct HelperScreenshotReply: Decodable, Equatable, Sendable {
    struct Frame: Decodable, Equatable, Sendable {
        let width: Int
        let height: Int
        /// "rgba8888", "png" or "jpeg".
        let format: String
        let bytes: Int
    }

    let frame: Frame
    let captureMs: Int
    let copyMs: Int
    let encodeMs: Int
}

struct HelperRange: Codable, Equatable, Sendable {
    /// "int", "float", "percent" or "indeterminate".
    let type: String
    /// NaN when the helper sent null for a value Android reported as not a number.
    let min: Double
    let max: Double
    let current: Double

    init(type: String, min: Double, max: Double, current: Double) {
        self.type = type
        self.min = min
        self.max = max
        self.current = current
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "indeterminate"
        min = try container.decodeIfPresent(Double.self, forKey: .min) ?? .nan
        max = try container.decodeIfPresent(Double.self, forKey: .max) ?? .nan
        current = try container.decodeIfPresent(Double.self, forKey: .current) ?? .nan
    }

    static func == (lhs: HelperRange, rhs: HelperRange) -> Bool {
        func same(_ a: Double, _ b: Double) -> Bool { a == b || (a.isNaN && b.isNaN) }
        return lhs.type == rhs.type && same(lhs.min, rhs.min) && same(lhs.max, rhs.max) && same(lhs.current, rhs.current)
    }
}

struct HelperDisplay: Decodable, Equatable, Sendable {
    let source: String
    let logicalWidthPx: Int
    let logicalHeightPx: Int
    /// nil when the hidden display API was unavailable and the helper fell back to the system resources.
    let rotation: Int?
    /// The display mode's size, which ignores a `wm size` override; in the panel's natural orientation.
    let physicalWidthPx: Int?
    let physicalHeightPx: Int?
    let densityDpi: Int

    init(source: String, logicalWidthPx: Int, logicalHeightPx: Int, rotation: Int?, physicalWidthPx: Int?, physicalHeightPx: Int?, densityDpi: Int) {
        self.source = source
        self.logicalWidthPx = logicalWidthPx
        self.logicalHeightPx = logicalHeightPx
        self.rotation = rotation
        self.physicalWidthPx = physicalWidthPx
        self.physicalHeightPx = physicalHeightPx
        self.densityDpi = densityDpi
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        logicalWidthPx = try container.decode(Int.self, forKey: .logicalWidthPx)
        logicalHeightPx = try container.decode(Int.self, forKey: .logicalHeightPx)
        rotation = try container.decodeIfPresent(Int.self, forKey: .rotation)
        physicalWidthPx = try container.decodeIfPresent(Int.self, forKey: .physicalWidthPx)
        physicalHeightPx = try container.decodeIfPresent(Int.self, forKey: .physicalHeightPx)
        densityDpi = try container.decode(Int.self, forKey: .densityDpi)
    }

    private enum CodingKeys: String, CodingKey {
        case source, logicalWidthPx, logicalHeightPx, rotation, physicalWidthPx, physicalHeightPx, densityDpi
    }
}

/// One node; booleans arrive only when they differ from the default (false, or true for `enabled` and `visibleToUser`).
struct HelperNode: Decodable, Equatable, Sendable {
    /// Pre-order index across the whole dump generation.
    let i: Int
    let `class`: String?
    let package: String?
    let resourceId: String?
    let text: String?
    let contentDescription: String?
    let hint: String?
    let stateDescription: String?
    let roleDescription: String?
    let testTag: String?
    /// `[left, top, right, bottom]` in pixels in the current rotation.
    let bounds: [Int]
    /// The view's z-order among its siblings, higher drawn later; only on a node with siblings (from helper 1.4.0).
    let drawingOrder: Int?
    let checkable: Bool
    let checked: Bool
    /// "checked", "unchecked" or "partial" (API 36 and later).
    let checkedState: String?
    let clickable: Bool
    let longClickable: Bool
    let enabled: Bool
    let focusable: Bool
    let focused: Bool
    let scrollable: Bool
    let selected: Bool
    let editable: Bool
    let password: Bool
    /// The field is empty and `text` repeats its hint (from helper 1.3.0).
    let showingHint: Bool
    let visibleToUser: Bool
    let rangeInfo: HelperRange?
    let children: [HelperNode]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys, _ fallback: Bool = false) throws -> Bool {
            try c.decodeIfPresent(Bool.self, forKey: key) ?? fallback
        }
        i = try c.decode(Int.self, forKey: .i)
        `class` = try c.decodeIfPresent(String.self, forKey: .class)
        package = try c.decodeIfPresent(String.self, forKey: .package)
        resourceId = try c.decodeIfPresent(String.self, forKey: .resourceId)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        contentDescription = try c.decodeIfPresent(String.self, forKey: .contentDescription)
        hint = try c.decodeIfPresent(String.self, forKey: .hint)
        stateDescription = try c.decodeIfPresent(String.self, forKey: .stateDescription)
        roleDescription = try c.decodeIfPresent(String.self, forKey: .roleDescription)
        testTag = try c.decodeIfPresent(String.self, forKey: .testTag)
        bounds = try c.decodeIfPresent([Int].self, forKey: .bounds) ?? []
        drawingOrder = try c.decodeIfPresent(Int.self, forKey: .drawingOrder)
        checkable = try flag(.checkable)
        checked = try flag(.checked)
        checkedState = try c.decodeIfPresent(String.self, forKey: .checkedState)
        clickable = try flag(.clickable)
        longClickable = try flag(.longClickable)
        enabled = try flag(.enabled, true)
        focusable = try flag(.focusable)
        focused = try flag(.focused)
        scrollable = try flag(.scrollable)
        selected = try flag(.selected)
        editable = try flag(.editable)
        password = try flag(.password)
        showingHint = try flag(.showingHint)
        visibleToUser = try flag(.visibleToUser, true)
        rangeInfo = try c.decodeIfPresent(HelperRange.self, forKey: .rangeInfo)
        children = try c.decodeIfPresent([HelperNode].self, forKey: .children) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case i, `class`, package, resourceId, text, contentDescription, hint, stateDescription, roleDescription, testTag
        case bounds, drawingOrder, checkable, checked, checkedState, clickable, longClickable, enabled, focusable, focused, scrollable
        case selected, editable, password, showingHint, visibleToUser, rangeInfo, children
    }
}

/// Windows arrive in z-order; `root` is absent for windows the dump did not walk and null when it found none.
struct HelperWindow: Decodable, Equatable, Sendable {
    let id: Int
    /// "application", "inputMethod", "system", "accessibilityOverlay" and so on.
    let type: String
    let layer: Int
    let title: String?
    let bounds: [Int]
    let active: Bool
    let focused: Bool
    let rootRequested: Bool
    let root: HelperNode?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "unknown"
        layer = try c.decodeIfPresent(Int.self, forKey: .layer) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title)
        bounds = try c.decodeIfPresent([Int].self, forKey: .bounds) ?? []
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        rootRequested = c.contains(.root)
        root = try c.decodeIfPresent(HelperNode.self, forKey: .root)
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, layer, title, bounds, active, focused, root
    }
}

struct HelperDump: Decodable, Equatable, Sendable {
    let generation: Int
    /// False when the screen did not settle within the request's idle timeout.
    let idle: Bool
    /// The event log's sequence number, read before the walk.
    let eventSeq: Int64
    let display: HelperDisplay
    let windows: [HelperWindow]
    /// The helper stopped at 20,000 nodes or depth 200.
    let truncated: Bool
    /// Subtrees the walk left out as not visible to the user; nil when the helper did not say.
    let skippedInvisible: Int?
    /// Up to five of those subtrees' roots, each with its first labelled descendant when it has no label; nil before helper 1.6.0.
    let hiddenBranches: [HelperNode]?
    /// How long the helper spent reading the windows and their trees.
    let walkMs: Int?
    /// The asked package's recent toasts, oldest first; nil when the request asked for none.
    let toasts: [HelperToast]?

    /// The helper gives one dump's walk this long, then stops and marks the dump truncated.
    static let walkBudgetMs = 6000
    /// Android waits 5 s for a window to answer one read; a walk this long that found no app tree waited on one that never did.
    static let silentWindowMs = 4000

    /// The walk ran out of time, so the tree is partial though no size limit was met. The helper cuts on whole milliseconds of another clock, so `walkMs` can read just under the budget.
    var cutForTime: Bool { truncated && (walkMs ?? 0) >= Self.walkBudgetMs - 100 }
    /// A listed application window took seconds to give no tree, as a stuck app's does; reading it again would only wait as long.
    var waitedOnSilentWindow: Bool {
        (walkMs ?? 0) >= Self.silentWindowMs && windows.contains { $0.type == "application" && $0.rootRequested && $0.root == nil }
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generation = try c.decode(Int.self, forKey: .generation)
        idle = try c.decodeIfPresent(Bool.self, forKey: .idle) ?? true
        eventSeq = try c.decodeIfPresent(Int64.self, forKey: .eventSeq) ?? 0
        display = try c.decode(HelperDisplay.self, forKey: .display)
        windows = try c.decodeIfPresent([HelperWindow].self, forKey: .windows) ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        let stats = try c.decodeIfPresent(HelperDumpStats.self, forKey: .stats)
        skippedInvisible = stats?.skippedInvisible
        hiddenBranches = stats?.hiddenBranches
        walkMs = try c.decodeIfPresent(Timings.self, forKey: .timings)?.walkMs
        toasts = try c.decodeIfPresent([Lossy<HelperToast>].self, forKey: .toasts)?.compactMap(\.value)
    }

    private struct Timings: Decodable {
        let walkMs: Int?
    }

    private enum CodingKeys: String, CodingKey {
        case generation, idle, eventSeq, display, windows, truncated, stats, timings, toasts
    }
}

/// One entry that is dropped, not fatal, when it does not decode, so a bad toast never costs the tree it came with.
struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// One toast the helper kept, already limited to the package the dump asked for.
struct HelperToast: Decodable, Equatable, Sendable {
    let seq: Int64
    let text: String
    let package: String
    let ageMs: Int
}

/// The counts a dump reports beside its windows; only what Offsider reads.
struct HelperDumpStats: Decodable, Equatable, Sendable {
    let skippedInvisible: Int?
    let hiddenBranches: [HelperNode]?
}

/// The `setProgress` reply: the range as the node reads after the action, nil when it no longer reports one.
struct HelperProgressResult: Decodable, Equatable, Sendable {
    let range: HelperRange?
}

/// One accessibility event the helper kept: window and content changes, focus, clicks and scrolls, but not the status bar.
struct HelperEvent: Decodable, Equatable, Sendable {
    let seq: Int64
    let type: Int
    let package: String?
    let windowId: Int?
}

/// The `events` reply: the events after the request's `since`, oldest first, at most 64.
struct HelperEvents: Decodable, Equatable, Sendable {
    let events: [HelperEvent]
    let eventSeq: Int64?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = try c.decodeIfPresent([HelperEvent].self, forKey: .events) ?? []
        eventSeq = try c.decodeIfPresent(Int64.self, forKey: .eventSeq)
    }

    private enum CodingKeys: String, CodingKey {
        case events, eventSeq
    }
}

/// The `setText` reply: the field that took the text and its new length in UTF-16 units (nil for passwords).
struct HelperTextResult: Decodable, Equatable, Sendable {
    let className: String?
    let resourceId: String?
    /// The field's `InputType` bits, from helper 1.2.0.
    var inputType: Int? = nil
    let length: Int?
}

/// The `display` op's reply: the display and the window list without trees.
struct HelperDisplayReply: Decodable, Equatable, Sendable {
    let display: HelperDisplay
    let windows: [HelperWindow]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        display = try c.decode(HelperDisplay.self, forKey: .display)
        windows = try c.decodeIfPresent([HelperWindow].self, forKey: .windows) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case display, windows
    }
}

/// Any JSON reply kept as Foundation objects, for passing a reply through unmapped.
struct HelperRawJSON: Decodable, @unchecked Sendable {
    let value: Any

    init(from decoder: any Decoder) throws {
        if var array = try? decoder.unkeyedContainer() {
            var items: [Any] = []
            while !array.isAtEnd {
                items.append(try array.decode(HelperRawJSON.self).value)
            }
            value = items
            return
        }
        if let object = try? decoder.container(keyedBy: AnyKey.self) {
            var items: [String: Any] = [:]
            for key in object.allKeys {
                items[key.stringValue] = try object.decode(HelperRawJSON.self, forKey: key).value
            }
            value = items
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            value = NSNull()
        } else if let flag = try? single.decode(Bool.self) {
            value = flag
        } else if let integer = try? single.decode(Int64.self) {
            value = integer
        } else if let number = try? single.decode(Double.self) {
            value = number
        } else {
            value = try single.decode(String.self)
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
}
