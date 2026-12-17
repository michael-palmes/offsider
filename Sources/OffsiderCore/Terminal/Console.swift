import Darwin
import Foundation

/// The one writer: the body on stdout, notices on stderr in each reader's words, and a person's spinner over pauses.
public final class Console: @unchecked Sendable {
    public enum Stream: Sendable {
        case out, err
    }

    /// Who reads one stream and how wide it is.
    public struct Channel: Sendable {
        public var profile: OutputProfile
        public var canvas: Canvas
        public var isTerminal: Bool
        /// A spinner may draw: a person's terminal that is not `TERM=dumb`.
        public var animates: Bool

        public init(profile: OutputProfile, canvas: Canvas, isTerminal: Bool, animates: Bool) {
            self.profile = profile
            self.canvas = canvas
            self.isTerminal = isTerminal
            self.animates = animates
        }

        public static let agent = Channel(profile: .agent, canvas: Canvas(columns: 80, style: .plain), isTerminal: false, animates: false)

        public static func person(columns: Int = 80, style: TerminalStyle = .plain, isTerminal: Bool = true) -> Channel {
            Channel(profile: .person, canvas: Canvas(columns: columns, style: style), isTerminal: isTerminal, animates: isTerminal)
        }
    }

    @TaskLocal public static var current: Console = .live
    public static let live = Console(fixed: nil, write: standardWrite)

    /// How long a pause runs before the spinner draws, and how often it turns.
    static let spinnerDelay = DispatchTimeInterval.milliseconds(200)
    static let spinnerFrame = DispatchTimeInterval.milliseconds(80)

    private let fixed: (out: Channel, err: Channel)?
    private let write: @Sendable (Stream, String) -> Void
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "offsider.console.spinner")
    private var seen: Set<Notice> = []
    /// The lines an agent has read, so one sentence from two places prints once.
    private var said: Set<String> = []
    private var counts: [Notice.Kind: Int] = [:]
    /// A person's notices `hold` keeps for after the page that ends the run.
    private var held: [Notice] = []
    private var labels: [String] = []
    private var timer: DispatchSourceTimer?
    private var started = Date()
    /// Columns the spinner line covers now; 0 when nothing is drawn.
    private var drawn = 0

    public init(out: Channel, err: Channel, write: @escaping @Sendable (Stream, String) -> Void) {
        fixed = (out, err)
        self.write = write
    }

    private init(fixed: (out: Channel, err: Channel)?, write: @escaping @Sendable (Stream, String) -> Void) {
        self.fixed = fixed
        self.write = write
    }

    /// The process's own stdout and stderr, not a test's fixed channels.
    public var isLive: Bool { fixed == nil }

    /// stdout's reader; the live console reads the profile on every call, so a test's profile override applies.
    public var out: Channel { fixed?.out ?? Self.channel(.out) }
    /// stderr's reader: a person only when `ErrorAudience` says so, and never under `--json`.
    public var err: Channel { fixed?.err ?? Self.channel(.err) }

    /// The body on stdout, then each notice not shown before on stderr.
    public func show(_ page: Page) {
        let out = self.out
        let body = out.profile == .person ? PersonRenderer.body(page.blocks, canvas: out.canvas) : AgentRenderer.body(page.blocks)
        if !body.isEmpty { emit(.out, body) }
        let err = self.err
        let notices = lock.withLock { () -> [Notice] in
            defer { held = [] }
            return held
        } + page.notices
        if err.profile == .agent {
            let lines = lock.withLock { notices.map(AgentRenderer.notice).filter { !$0.isEmpty && said.insert($0).inserted } }
            if fixed == nil { lines.forEach(JSONEnvelope.shared.note) }
            emit(.err, lines.joined())
            return
        }
        let fresh = lock.withLock { notices.filter { !($0.personOnly && out.profile != .person) && seen.insert($0).inserted } }
        guard !fresh.isEmpty else { return }
        lock.withLock { for notice in fresh { counts[notice.kind, default: 0] += 1 } }
        emit(.err, PersonRenderer.notices(fresh, canvas: err.canvas, afterBody: !body.isEmpty && out.isTerminal && err.isTerminal))
    }

    /// Text as it is, such as JSON or a legacy line.
    public func data(_ text: String, to stream: Stream = .out) {
        guard !text.isEmpty else { return }
        emit(stream, text)
    }

    /// A stderr line an agent has always read as it is; a person reads `person` as a notice instead, or nothing when it is nil.
    public func line(_ agent: String, person: Notice?) {
        guard err.profile == .person else { return data(agent + "\n", to: .err) }
        if let person { notice(person) }
    }

    /// A stderr line an agent has always read as it is; a person reads `person`, a ✅ or ❌ with its `Try` and `Or` lines.
    public func line(_ agent: String, person: Outcome) {
        let err = self.err
        guard err.profile == .person else { return data(agent + "\n", to: .err) }
        data(PersonRenderer.outcome(person, canvas: err.canvas).joined(separator: "\n") + "\n", to: .err)
    }

    /// A line an agent reads now, as it always did; a person reads `person` after the page that ends the run, or at `release`.
    public func hold(_ agent: String, person: Notice?) {
        guard err.profile == .person else { return data(agent + "\n", to: .err) }
        if let person { lock.withLock { held.append(person) } }
    }

    /// A notice an agent reads now, as `Warning:` or `Note:`; a person after the page that ends the run, or at `release`.
    public func hold(_ notice: Notice) {
        guard err.profile == .person else { return self.notice(notice) }
        lock.withLock { held.append(notice) }
    }

    /// Shows a person what `hold` kept, for a run that ends without a page; errors and the end of every command call it.
    public func release() {
        let notices = lock.withLock { () -> [Notice] in
            defer { held = [] }
            return held
        }
        notices.forEach(notice)
    }

    /// One step of a pause: the spinner's label on a person's terminal, else `agent` as it always read.
    public func step(_ agent: String, label: String) {
        let err = self.err
        guard err.profile == .person, err.animates else { return data(agent + "\n", to: .err) }
        relabel(label)
    }

    /// A dim stderr line for a person; an agent reads `agent` as it always did, or nothing when it is nil.
    public func aside(_ agent: String?, person: String?) {
        let err = self.err
        guard err.profile == .person else {
            if let agent { data(agent + "\n", to: .err) }
            return
        }
        guard let person else { return }
        data(err.canvas.style.dim(TerminalText.line(person, cap: TerminalText.maxErrorCharacters, keepsTab: false)) + "\n", to: .err)
    }

    /// Wipes the line a person's Ctrl+C echoed `^C` on, so what follows starts clean; nothing for an agent or a still terminal.
    public func clearLine() {
        let err = self.err
        guard err.profile == .person, err.animates else { return }
        data("\r" + String(repeating: " ", count: err.canvas.usable) + "\r", to: .err)
    }

    /// One notice on stderr, once per process; a person sees at most five of a kind.
    public func notice(_ notice: Notice) {
        let err = self.err
        guard err.profile == .person else {
            let line = AgentRenderer.notice(notice)
            if !line.isEmpty, lock.withLock({ said.insert(line).inserted }) {
                if fixed == nil { JSONEnvelope.shared.note(line) }
                emit(.err, line)
            }
            return
        }
        guard !notice.personOnly || out.profile == .person, lock.withLock({ seen.insert(notice).inserted }) else { return }
        let shown = lock.withLock { () -> Int in
            defer { counts[notice.kind, default: 0] += 1 }
            return counts[notice.kind, default: 0]
        }
        if shown < PersonRenderer.noticesPerKind {
            emit(.err, PersonRenderer.notices([notice], canvas: err.canvas, afterBody: false))
        } else if shown == PersonRenderer.noticesPerKind, notice.kind != .next {
            emit(.err, "    " + err.canvas.style.dim("\(err.canvas.style.ellipsis)and more") + "\n")
        }
    }

    /// Runs `work` under a spinner on a person's terminal, drawn after 200 ms and erased when it ends; agents see nothing.
    public func progress<T>(_ label: String, _ work: () async throws -> T) async rethrows -> T {
        let err = self.err
        guard err.animates, err.profile == .person else { return try await work() }
        begin(label)
        defer { end() }
        return try await work()
    }

    /// Changes what the running spinner says.
    public func relabel(_ label: String) {
        lock.withLock {
            guard !labels.isEmpty else { return }
            labels[labels.count - 1] = label
        }
    }

    private func emit(_ stream: Stream, _ text: String) {
        guard !text.isEmpty else { return }
        let text = stream == .out && fixed == nil ? JSONEnvelope.shared.stamp(text) : text
        lock.withLock {
            clearSpinner()
            write(stream, text)
        }
    }

    /// Call with the lock held.
    private func clearSpinner() {
        guard drawn > 0 else { return }
        write(.err, "\r" + String(repeating: " ", count: drawn) + "\r")
        drawn = 0
    }

    private func begin(_ label: String) {
        lock.withLock {
            labels.append(label)
            guard timer == nil else { return }
            started = Date()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.spinnerDelay, repeating: Self.spinnerFrame)
            timer.setEventHandler { [weak self] in self?.frame() }
            self.timer = timer
            timer.resume()
        }
    }

    private func end() {
        lock.withLock {
            labels.removeLast()
            guard labels.isEmpty else { return }
            timer?.cancel()
            timer = nil
            clearSpinner()
        }
    }

    private func frame() {
        let canvas = err.canvas
        lock.withLock {
            guard timer != nil, let label = labels.last else { return }
            let style = canvas.style
            let frames = TerminalUI.spinnerFrames(style: style)
            let glyph = frames[Int(Date().timeIntervalSince(started) * 12.5) % frames.count]
            let shown = TerminalText.truncate(TerminalText.line(label, cap: nil, keepsTab: false), to: max(canvas.usable - 2, 1), ellipsis: style.ellipsis)
            let width = 2 + TerminalText.width(shown)
            let pad = String(repeating: " ", count: max(drawn - width, 0))
            write(.err, "\r" + style.cyan(glyph) + " " + style.dim(shown) + pad)
            drawn = max(width, drawn)
        }
    }

    private static func channel(_ stream: Stream) -> Channel {
        let descriptor = stream == .out ? STDOUT_FILENO : STDERR_FILENO
        let terminal = isatty(descriptor) != 0
        let profile: OutputProfile = stream == .out ? .current : (ErrorAudience.current == .person ? .person : .agent)
        return channel(
            stream, profile: profile, isTerminal: terminal, environment: ProcessInfo.processInfo.environment,
            measured: terminal ? TerminalSize.columns(of: descriptor) : nil
        )
    }

    /// Styling follows the stream: colour and a spinner only when a person reads a terminal; quoting follows `profile`.
    public static func channel(_ stream: Stream, profile: OutputProfile, isTerminal: Bool, environment: [String: String], measured: Int?) -> Channel {
        let person = profile == .person && isTerminal
        let columns = TerminalSize.resolve(environment: environment, measured: measured)
        return Channel(
            profile: profile, canvas: Canvas(columns: columns, style: .detect(isTerminal: person, environment: environment)), isTerminal: isTerminal,
            animates: stream == .err && person && environment["TERM"] != "dumb"
        )
    }

    /// stdout is flushed first, so these bytes stay in order with `print`. A closed pipe raises SIGPIPE, which ends the process unless the command ignores it, as `batch` and `login` do.
    private static let standardWrite: @Sendable (Stream, String) -> Void = { stream, text in
        let data = Data(text.utf8)
        switch stream {
        case .out:
            unsafe fflush(stdout)
            try? FileHandle.standardOutput.write(contentsOf: data)
        case .err:
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}
