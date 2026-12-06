import Foundation
import OffsiderCore

/// `offsider.mask.json`, found from the working directory up to the repository root and read at most once per process.
enum MaskConfigs {
    struct Loaded: Equatable, Sendable {
        let config: MaskConfig
        let path: String
    }

    /// A test binds its own file, or none.
    @TaskLocal static var source: @Sendable () throws -> Loaded? = { try Memo.shared.value() }

    /// The file's masks, or nil when there is none; a file that cannot be used stops the command naming it and its line.
    static func current() throws -> Loaded? {
        try source()
    }

    /// Reads `offsider.mask.json` from `directory` upwards; nil when none is found before the repository root.
    static func load(from directory: String) throws -> Loaded? {
        let found: ProjectGuide.Found
        do {
            found = try ProjectGuide.locate(fileName: MaskConfig.fileName, from: directory)
        } catch let failure as ProjectGuide.Failure {
            switch failure {
            case .notFound, .missingPath:
                return nil
            case .unreadable(let path, let detail):
                throw CLIError(errorDescription: "Could not read \(path): \(detail). Fix the file, or move it aside.", reason: .usage)
            }
        }
        return try parse(found)
    }

    /// Reads the mask file at `path` as a found `offsider.mask.json` is read and checked; a missing file is an error, never no masks.
    static func load(file path: String) throws -> Loaded {
        do {
            return try parse(try ProjectGuide.read(file: path))
        } catch let failure as ProjectGuide.Failure {
            switch failure {
            case .missingPath(let missing), .notFound(let missing, _):
                throw CLIError(errorDescription: "The mask file \(missing) does not exist.", reason: .usage)
            case .unreadable(let path, let detail):
                throw CLIError(errorDescription: "Could not read the mask file \(path): \(detail).", reason: .usage)
            }
        }
    }

    private static func parse(_ found: ProjectGuide.Found) throws -> Loaded {
        do {
            return Loaded(config: try MaskConfig.parse(Data(found.text.utf8), path: found.path), path: found.path)
        } catch let error as MaskConfigError {
            throw CLIError(errorDescription: "\(error.message) Fix the file, or move it aside.", reason: .usage)
        }
    }

    /// The working folder's file with every mask file the caller's runs named, so a capture into a run keeps the run's file wherever it runs.
    static func combined(found: Loaded?, runFiles: [String]) throws -> Loaded? {
        var loaded = found
        for file in runFiles where file != found?.path {
            let run: Loaded
            do {
                run = try load(file: file)
            } catch {
                throw RunRegistry.unavailable(
                    "A run of this session masks with \(file), which cannot be used now: \(OffsiderCommand.message(for: error)) Nothing was captured. Put the file back, or stop the run with `offsider run stop`."
                )
            }
            loaded = loaded.map { Loaded(config: $0.config.union(run.config), path: $0.path) } ?? run
        }
        return loaded
    }

    private final class Memo: @unchecked Sendable {
        static let shared = Memo()
        private let lock = NSLock()
        private var result: Result<Loaded?, any Error>?

        func value() throws -> Loaded? {
            lock.lock()
            defer { lock.unlock() }
            if let result { return try result.get() }
            let loaded = Result {
                let found = try MaskConfigs.load(from: FileManager.default.currentDirectoryPath)
                return try MaskConfigs.combined(found: found, runFiles: try EvidenceRecorder.ambientMasks()?.fileList ?? [])
            }
            result = loaded
            return try loaded.get()
        }
    }
}

/// The masks every capture and tree of this command honours beyond its own flags: `offsider.mask.json` and the evidence run's.
@MainActor
enum AmbientMasks {
    /// The run's masks: the recorder's when this command records, else the caller's run found from its process ancestry.
    static func runPlan(recorder: EvidenceRecorder? = nil) throws -> MaskPlan? {
        let recorder = recorder ?? .current
        if recorder.environment != nil { return try recorder.defaultMasks() }
        guard let masks = try EvidenceRecorder.ambientMasks(), !masks.isEmpty else { return nil }
        return masks.plan
    }

    /// The config's and the caller's run masks for the elements a message names; none when the file cannot be used.
    nonisolated static func outputMask() -> TreeValueMask {
        var plan = (try? MaskConfigs.current())?.config.plan ?? .none
        let run: RunMasks?
        do {
            run = try EvidenceRecorder.ambientMasks()
        } catch {
            run = .defaults
        }
        if let run, !run.isEmpty { plan = plan.union(run.plan) }
        return (try? TreeValueMask(plan: plan)) ?? .none
    }

    /// `treeMask` with `route`'s revealed password fields and what this command's reads showed, for screen text that names one element.
    static func shownMask(on route: DeviceRouter.Route) async throws -> TreeValueMask {
        var mask = try treeMask(revealed: await TreeCache.revealedSecrets(for: route.device, backend: route.backend))
        mask.nested = OutputMasks.current.mask.nested
        return mask
    }

    /// The config's and the run's masks for the values a tree shows, with the device's revealed password fields.
    static func treeMask(revealed: RevealedSecrets? = nil) throws -> TreeValueMask {
        var plan = try MaskConfigs.current()?.config.plan ?? .none
        if let run = try runPlan() { plan = plan.union(run) }
        do {
            return try TreeValueMask(plan: plan, revealed: revealed)
        } catch let error as MaskPatternError {
            throw CLIError(errorDescription: error.description, reason: .usage)
        }
    }
}
