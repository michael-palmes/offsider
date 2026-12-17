import Foundation
import OffsiderAndroid
import OffsiderCore

extension AndroidBackend {
    /// Debug and info go to the Offsider logger; warnings are console notices, shown once.
    static func make(logger: OffsiderLogger, host: AndroidHost = .cli()) -> AndroidBackend {
        AndroidBackend(host: host, log: logBridge(logger: logger))
    }

    static func logBridge(logger: OffsiderLogger) -> AndroidLog {
        let sink = AndroidLogSink(logger: logger)
        return { level, message in sink.write(level, message) }
    }

    /// What a person reads for a note an agent gets whole: the word it starts with, such as `helper_restarted`, as plain words.
    nonisolated static func personNote(_ note: String) -> String {
        guard let colon = note.range(of: ": ") else { return note }
        let word = note[..<colon.lowerBound]
        guard !word.isEmpty, word.allSatisfy({ $0.isLowercase || $0 == "_" }) else { return note }
        let words = word.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// `OffsiderLogger` is an idb logger class, not `Sendable`; this box is the one place Android log lines cross into it.
private final class AndroidLogSink: @unchecked Sendable {
    private let logger: OffsiderLogger

    init(logger: OffsiderLogger) {
        self.logger = logger
    }

    func write(_ level: AndroidLogLevel, _ message: String) {
        switch level {
        case .debug:
            logger.debug().log(message)
        case .info:
            logger.info().log(message)
        case .note:
            Console.current.notice(.note(AndroidBackend.personNote(message), agent: message))
        case .warning:
            Console.current.notice(.warning(message))
        }
    }
}

extension AndroidError: UserFacingError {
    var userFacingDescription: String { message }
}

extension PlatformUnavailable: UserFacingError {
    var userFacingDescription: String { message }
}
