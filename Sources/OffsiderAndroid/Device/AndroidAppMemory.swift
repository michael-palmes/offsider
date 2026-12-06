import Foundation
import OffsiderCore

/// `dumpsys meminfo <package>`, read only from the one section whose header names the package, and only from its App Summary.
enum AndroidAppMemory {
    static func script(package: String) -> String {
        "dumpsys meminfo \(ExpoDevClient.shellQuote(package)) 2>&1"
    }

    enum Reading: Equatable {
        case notRunning
        case memory(AppMemory)
        /// The output was not the shape Offsider knows: no section of its own or its `:` helpers, two of its own, or no summary.
        case unreadable
    }

    /// Only the section of the process named exactly as the package, so a `:remote` process never counts.
    static func parse(_ output: String, package: String) -> Reading {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(where: { $0.hasPrefix("No process found for:") }) { return .notRunning }
        let headers = lines.indices.filter { lines[$0].hasPrefix("** MEMINFO in pid ") }
        let own = headers.filter { lines[$0].hasSuffix(" [\(package)] **") }
        if own.isEmpty, !headers.isEmpty, headers.allSatisfy({ lines[$0].contains(" [\(package):") }) { return .notRunning }
        guard own.count == 1, let start = own.first else { return .unreadable }
        let end = headers.first { $0 > start } ?? lines.endIndex
        let section = lines[(start + 1)..<end]
        guard let summary = section.firstIndex(of: "App Summary") else { return .unreadable }
        var memory = AppMemory()
        for line in section[summary...] {
            if let value = number(line, after: "Java Heap:") { memory.javaHeap = value }
            if let value = number(line, after: "Native Heap:") { memory.nativeHeap = value }
            if let value = number(line, after: "TOTAL PSS:") ?? number(line, after: "TOTAL:") { memory.totalPss = value }
            if let range = line.range(of: "TOTAL RSS:"), let value = number(String(line[range.lowerBound...]), after: "TOTAL RSS:") { memory.resident = value }
        }
        return memory.totalPss == nil ? .unreadable : .memory(memory)
    }

    /// The first whole number after `label` at the start of `line`; nil for anything else.
    static func number(_ line: String, after label: String) -> Int? {
        guard line.hasPrefix(label) else { return nil }
        guard let word = line.dropFirst(label.count).split(separator: " ", omittingEmptySubsequences: true).first,
              word.allSatisfy(\.isASCII), word.allSatisfy(\.isNumber), word.count <= 12 else { return nil }
        return Int(word)
    }
}

extension AndroidBackend: AppMemoryReading {
    public func appMemory(_ app: String, on id: DeviceID) async throws -> AppMemory? {
        let package = try ExpoDevClient.validate(appID: app)
        try await prepare()
        let result = try await requireClient().shell(AndroidAppMemory.script(package: package), on: id.rawValue, timeout: .seconds(20), label: "dumpsys meminfo")
        switch AndroidAppMemory.parse(result.stdoutText, package: package) {
        case .notRunning: return nil
        case .memory(let memory): return memory
        case .unreadable:
            throw AppLifecycleError(.failed, "`dumpsys meminfo` on \(id.rawValue) printed nothing Offsider could read for \(package). Run the same command without --memory for the rest.")
        }
    }
}
