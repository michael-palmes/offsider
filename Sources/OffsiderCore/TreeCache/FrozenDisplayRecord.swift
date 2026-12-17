import CryptoKit
import Foundation

/// One iOS simulator's last capture, as digests: a swipe-up unlock can freeze its display while its tree moves on, so a picture alone looks fine.
public struct FrozenDisplayRecord: Equatable, Sendable {
    public static let version = 3
    public static let maximumBytes = 1024

    public var image: String
    public var tree: String
    /// When `screenshot` last pressed Lock and Home to recover this display, to the second; nil when it never has.
    public var recoveredAt: Date?

    public init(image: String, tree: String, recoveredAt: Date? = nil) {
        self.image = image
        self.tree = tree
        self.recoveredAt = recoveredAt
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

    /// The text on screen and where it sits, to the point, in any order: ids, roles and unlabelled containers stay out, as a relaunch onto the same screen can build them afresh.
    /// Values stay out, as they can hold what a person typed, and so does a screen beneath a page, which draws nothing.
    /// Elements wholly inside the bands, in points from the top and bottom, stay out too, as the picture's digest leaves those rows out.
    public static func digest(tree: UITree, leavingOut bands: (top: Double, bottom: Double) = (0, 0)) -> String {
        let viewport = tree.viewport.map { UIFrame(x: $0.x, y: $0.y + bands.top, width: $0.width, height: max(0, $0.height - bands.top - bands.bottom)) }
        let lines = LiveText.withoutBeneath(tree).roots.flatMap { $0.flattened() }.compactMap { node -> String? in
            guard let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
            if let viewport, let frame = node.frame, !frame.isVisible(in: viewport) { return nil }
            let frame = node.frame.map { [$0.x, $0.y, $0.width, $0.height].map { $0.rounded().description }.joined(separator: ",") } ?? ""
            return label + "\u{1F}" + frame
        }
        return hex(SHA256.hash(data: Data(lines.sorted().joined(separator: "\n").utf8)))
    }

    /// The same picture over a tree that changed.
    public func looksFrozen(after previous: FrozenDisplayRecord?) -> Bool {
        guard let previous else { return false }
        return previous.image == image && previous.tree != tree
    }

    public func encoded() -> Data {
        var members: [(String, OrderedJSON)] = [("v", .integer(Self.version)), ("image", .string(image)), ("tree", .string(tree))]
        if let recoveredAt { members.append(("recoveredAt", .integer(Int(recoveredAt.timeIntervalSince1970.rounded(.down))))) }
        return Data(OrderedJSON.object(members).rendered(compact: true).utf8)
    }

    public init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (object["v"] as? NSNumber)?.intValue == Self.version,
              let image = object["image"] as? String, let tree = object["tree"] as? String else { return nil }
        let recoveredAt = (object["recoveredAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        self.init(image: image, tree: tree, recoveredAt: recoveredAt)
    }

    private static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        bytes.map { unsafe String(format: "%02x", $0) }.joined()
    }
}
