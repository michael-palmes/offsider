import Foundation

/// One running app's memory in kilobytes; nil wherever the platform does not say.
public struct AppMemory: Equatable, Sendable {
    /// Android's total proportional set size.
    public var totalPss: Int?
    public var javaHeap: Int?
    public var nativeHeap: Int?
    /// Resident size: Android's `TOTAL RSS`, or a simulator process's resident pages.
    public var resident: Int?

    public init(totalPss: Int? = nil, javaHeap: Int? = nil, nativeHeap: Int? = nil, resident: Int? = nil) {
        self.totalPss = totalPss
        self.javaHeap = javaHeap
        self.nativeHeap = nativeHeap
        self.resident = resident
    }

    var json: OrderedJSON {
        .object([
            ("totalPssKb", .optional(totalPss) { .integer($0) }),
            ("javaHeapKb", .optional(javaHeap) { .integer($0) }),
            ("nativeHeapKb", .optional(nativeHeap) { .integer($0) }),
            ("residentKb", .optional(resident) { .integer($0) }),
        ])
    }
}

/// Optional capability: a read-only look at a running app's memory; nil when it is not running.
@MainActor
public protocol AppMemoryReading: DeviceBackend {
    func appMemory(_ app: String, on id: DeviceID) async throws -> AppMemory?
}
