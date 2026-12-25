import CryptoKit
import Foundation

/// One iOS simulator's last picture and the tree first read with it, as digests and element positions: a swipe-up unlock can freeze its display while its tree moves on, so a picture alone looks fine.
public struct FrozenDisplayRecord: Equatable, Sendable {
    public static let version = 4
    public static let maximumBytes = 32 * 1024
    /// A screen with more labelled elements than this keeps none, so its changes are never proof.
    public static let maximumFrames = 500

    /// Every labelled element in view, on any layer, so a read that left elements out can be told from a screen that changed.
    public struct Elements: Equatable, Sendable {
        /// A digest of every label with its frame.
        public var labels: String
        /// Whole-point frames, sorted, one per element.
        public var frames: [String]
    }

    /// How far a tree differs from the last one's.
    public enum Change: Equatable, Sendable {
        case none
        /// Only elements missing from one of the two, which a read that overlapped another can explain.
        case unsure
        /// Elements moved, renamed or replaced, which no incomplete read can explain.
        case certain
    }

    public var image: String
    public var tree: String
    public var elements: Elements?
    /// When `screenshot` last pressed Lock and Home to recover this display, to the second; nil when it never has.
    public var recoveredAt: Date?
    /// True from before that Lock until a still screen was seen after it, so a recovery cut short leaves a sign.
    public var recovering = false
    /// True once a recovery ran and this picture stayed, so Lock is not pressed for it again.
    public var stuck = false

    public init(image: String, tree: String, elements: Elements? = nil, recoveredAt: Date? = nil) {
        self.image = image
        self.tree = tree
        self.elements = elements
        self.recoveredAt = recoveredAt
    }

    public init(image: String, tree: UITree, leavingOut bands: (top: Double, bottom: Double) = (0, 0)) {
        self.init(image: image, tree: Self.digest(tree: tree, leavingOut: bands), elements: Self.elements(of: tree, leavingOut: bands))
    }

    /// True unless a recovery started within `interval` before `now`; a time ahead of `now` counts as recent, so a clock set back never loops.
    public func mayRecover(now: Date, interval: TimeInterval) -> Bool {
        guard let recoveredAt else { return true }
        return now.timeIntervalSince(recoveredAt) >= interval
    }

    /// `<first 16 hex of SHA-256 of device>.frame.json`, beside the tree cache's own file.
    public static func fileName(device: String) -> String {
        hex(SHA256.hash(data: Data(device.utf8)).prefix(8)) + ".frame.json"
    }

    public static func digest(pixels: Data) -> String {
        hex(SHA256.hash(data: pixels))
    }

    /// Labels and whole-point frames only: a relaunch rebuilds ids and roles, values can hold typed text, and the picture's digest leaves the bands out too.
    public static func digest(tree: UITree, leavingOut bands: (top: Double, bottom: Double) = (0, 0)) -> String {
        digest(labelled(LiveText.withoutBeneath(tree), leavingOut: bands))
    }

    static func elements(of tree: UITree, leavingOut bands: (top: Double, bottom: Double) = (0, 0)) -> Elements? {
        let nodes = labelled(tree, leavingOut: bands)
        guard nodes.count <= maximumFrames else { return nil }
        let frames = nodes.compactMap { points($0.frame) }
        guard frames.count == nodes.count else { return nil }
        return Elements(labels: digest(nodes), frames: frames.sorted())
    }

    /// A frame in whole points, "" without one; nil when it is too large to keep.
    private static func points(_ frame: UIFrame?) -> String? {
        guard let frame else { return "" }
        let sides = [frame.x, frame.y, frame.width, frame.height].compactMap { Int(exactly: $0.rounded()) }.filter { abs($0) < 100_000 }
        return sides.count == 4 ? sides.map(String.init).joined(separator: ",") : nil
    }

    /// True when `tree` lists every element this record does, with the same label in the same place and none beneath a page, so masks placed from it cover all that this record's would.
    public func isListed(in tree: UITree, leavingOut bands: (top: Double, bottom: Double) = (0, 0)) -> Bool {
        guard let elements else { return false }
        var left = Dictionary(elements.frames.map { ($0, 1) }, uniquingKeysWith: +)
        let shared = Self.labelled(LiveText.withoutBeneath(tree), leavingOut: bands).filter { node in
            guard let frame = Self.points(node.frame), let count = left[frame], count > 0 else { return false }
            left[frame] = count - 1
            return true
        }
        return shared.count == elements.frames.count && Self.digest(shared) == elements.labels
    }

    private static func labelled(_ tree: UITree, leavingOut bands: (top: Double, bottom: Double)) -> [(label: String, frame: UIFrame?)] {
        let viewport = tree.viewport.map { UIFrame(x: $0.x, y: $0.y + bands.top, width: $0.width, height: max(0, $0.height - bands.top - bands.bottom)) }
        return tree.roots.flatMap { $0.flattened() }.compactMap { node in
            guard let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
            if let viewport, let frame = node.frame, !frame.isVisible(in: viewport) { return nil }
            return (label, node.frame)
        }
    }

    private static func digest(_ nodes: [(label: String, frame: UIFrame?)]) -> String {
        let lines = nodes.map { node in
            node.label + "\u{1F}" + (node.frame.map { [$0.x, $0.y, $0.width, $0.height].map { $0.rounded().description }.joined(separator: ",") } ?? "")
        }
        return hex(SHA256.hash(data: Data(lines.sorted().joined(separator: "\n").utf8)))
    }

    /// The same picture over a tree that changed.
    public func looksFrozen(after previous: FrozenDisplayRecord?) -> Bool {
        guard let previous else { return false }
        return previous.image == image && previous.tree != tree
    }

    public func change(since previous: FrozenDisplayRecord) -> Change {
        guard tree != previous.tree else { return .none }
        guard let mine = elements, let theirs = previous.elements else { return .unsure }
        let gained = Self.missing(from: theirs.frames, of: mine.frames)
        let lost = Self.missing(from: mine.frames, of: theirs.frames)
        if !gained, !lost { return mine.labels == theirs.labels ? .unsure : .certain }
        return gained && lost ? .certain : .unsure
    }

    /// True when this tree lists nothing `previous` did not and lacks some of it, as a closed view leaves it, and so does a read cut short.
    public func onlyLost(since previous: FrozenDisplayRecord) -> Bool {
        guard let mine = elements?.frames, let theirs = previous.elements?.frames else { return false }
        return !Self.missing(from: theirs, of: mine) && Self.missing(from: mine, of: theirs)
    }

    /// True when `frames` holds one more often than `others` does.
    private static func missing(from others: [String], of frames: [String]) -> Bool {
        var left = Dictionary(others.map { ($0, 1) }, uniquingKeysWith: +)
        return frames.contains { frame in
            guard let count = left[frame], count > 0 else { return true }
            left[frame] = count - 1
            return false
        }
    }

    public func encoded() -> Data {
        var members: [(String, OrderedJSON)] = [("v", .integer(Self.version)), ("image", .string(image)), ("tree", .string(tree))]
        if let elements {
            members.append(("labels", .string(elements.labels)))
            members.append(("frames", .array(elements.frames.map(OrderedJSON.string))))
        }
        if let recoveredAt { members.append(("recoveredAt", .integer(Int(recoveredAt.timeIntervalSince1970.rounded(.down))))) }
        if recovering { members.append(("recovering", .bool(true))) }
        if stuck { members.append(("stuck", .bool(true))) }
        return Data(OrderedJSON.object(members).rendered(compact: true).utf8)
    }

    public init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (object["v"] as? NSNumber)?.intValue == Self.version,
              let image = object["image"] as? String, let tree = object["tree"] as? String else { return nil }
        let elements = (object["labels"] as? String).flatMap { labels in (object["frames"] as? [String]).map { Elements(labels: labels, frames: $0) } }
        let recoveredAt = (object["recoveredAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        self.init(image: image, tree: tree, elements: elements, recoveredAt: recoveredAt)
        recovering = object["recovering"] as? Bool ?? false
        stuck = object["stuck"] as? Bool ?? false
    }

    private static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { unsafe String(format: "%02x", $0) }.joined()
    }
}
