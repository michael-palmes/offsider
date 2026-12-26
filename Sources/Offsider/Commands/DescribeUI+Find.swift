import ArgumentParser
import Foundation
import OffsiderCore

/// `describe-ui --find`: only the elements a selector matches, masked as describe-ui shows them, so a check costs a line instead of a screen.
extension DescribeUI {
    static let findOnlyRule = "goes with --find, which lists what --id, --label, --label-contains or --value match."

    func validateFind() throws {
        guard find else {
            if json { throw ValidationError("--json \(Self.findOnlyRule) For the whole tree use --format json.") }
            if !selector.queries.isEmpty {
                throw ValidationError("--id, --label, --label-contains and --value go with --find here: describe-ui --find --id <id>.")
            }
            return
        }
        guard !selector.queries.isEmpty else {
            throw ValidationError("--find needs --id, --label, --label-contains or --value.")
        }
        let clashes: [(String, Bool)] = [
            ("--diff", diff), ("--point", point != nil), ("--raw-source", rawSource),
            ("--has-value", selector.hasValue != nil), ("--allow-offscreen", selector.allowOffscreen),
            ("--summary", output.summary), ("--format", output.format != nil), ("--compact", output.compact),
        ]
        if let clash = clashes.first(where: \.1) {
            throw ValidationError("--find cannot be used with \(clash.0): it lists every match, on screen or not, with its value; use --json for JSON.")
        }
    }

    /// The selectors `--find` matches: one `--id` narrowed by a label or value, else each selector on its own.
    var findQueries: [AccessibilityQuery] {
        if selector.isConjunction, let query = selector.query { return [query] }
        return selector.queries
    }

    @MainActor
    func findOutput(on route: DeviceRouter.Route) async throws -> String {
        _ = try MaskConfigs.current()
        let samples = await route.backend.startGapSamples(on: route.device)
        var tree = await Self.withScreen(try await route.backend.accessibilityTree(for: route.device, point: nil), on: route)
        if let truncated = tree.truncated { Console.current.notice(truncated.notice) }
        tree = await route.backend.withGapsFilled(tree, on: route.device, samples: samples)
        if tree.overlapped { Console.current.notice(Self.overlapNotice) }
        DeviceActivityLedger.current.recordScreen(tree.screen, on: route.device)
        let queries = findQueries
        await FrontJudge.read(matching: queries, elementType: selector.elementType, in: &tree, backend: route.backend, device: route.device)
        let mask = try await Self.valueMask(on: route)
        let found = try Self.found(in: tree, queries: queries, elementType: selector.elementType, enabled: selector.requiredEnabled, mask: mask)
        let report = FindReport(selector: queries.map(\.selectorDescription).joined(separator: " or "), elements: found)
        return json ? report.jsonLine() + "\n" : report.text()
    }

    /// Every element `queries` match, in tree order, shown redacted; none throws the selector's not-found error with its nearest elements.
    static func found(in tree: UITree, queries: [AccessibilityQuery], elementType: String?, enabled: Bool?, mask: TreeValueMask) throws -> [FoundElement] {
        let index = TreeIndex(roots: tree.roots)
        let shown = UITree.redactedRoots(tree.roots, mask: mask, scope: .output).flatMap { $0.flattened() }
        var onScreen = Set<Int>()
        var picked = Set<Int>()
        for query in queries {
            let candidates = AccessibilityTargetResolver.candidates(roots: tree.roots, query: query, elementType: elementType, masks: mask)
            for match in candidates.matches {
                guard let first = index.firstIndex(of: match) else { continue }
                picked.insert(first)
            }
            for match in candidates.onScreen {
                if let first = index.firstIndex(of: match) { onScreen.insert(first) }
            }
        }
        let ordered = picked.sorted().filter { enabled == nil || ElementSelectorOptions.withEnabledState(index.nodes[$0], in: tree.roots).enabled == enabled }
        guard !ordered.isEmpty else {
            for query in queries {
                _ = try AccessibilityTargetResolver.resolveElement(roots: tree.roots, query: query, elementType: elementType, allowOffscreen: true, front: tree.front)
            }
            let wanted = enabled == true ? "enabled" : "disabled"
            throw CLIError(
                errorDescription: "No \(wanted) element matches \(queries.map(\.selectorDescription).joined(separator: " or ")).",
                reason: .selectorNotFound,
                hint: "offsider describe-ui --device <DEVICE_ID> --find \(queries.first.map(Self.selectorWords) ?? "")"
            )
        }
        return ordered.map { at in
            let node = shown.count == index.nodes.count ? shown[at] : Self.withoutText(index.nodes[at])
            return FoundElement(node: node, onScreen: onScreen.contains(at), coveredBy: tree.front?.reason(at: at))
        }
    }

    /// `--id save`, as a person would type it again.
    static func selectorWords(_ query: AccessibilityQuery) -> String {
        "\(query.kind) \(VerifyOutput.shellWord(query.rawValue))"
    }

    /// When the shown tree cannot be lined up with the read one, nothing it held is printed.
    private static func withoutText(_ node: UINode) -> UINode {
        var node = node
        node.label = nil
        node.value = nil
        return node
    }
}
