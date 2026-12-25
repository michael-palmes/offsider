import ArgumentParser
import CoreGraphics
import Foundation
import OffsiderCore

struct StreamVideo: AsyncParsableCommand {
    enum OutputFormat: String, ExpressibleByArgument {
        case mjpeg
        case raw
        case ffmpeg
        case bgra
    }

    static let configuration = CommandConfiguration(
        commandName: "stream-video",
        abstract: "Stream device frames to stdout using screenshot capture",
        discussion: """
        mjpeg, raw and ffmpeg send one JPEG per frame, upright as `screenshot` takes it, up to 60 a second on an iOS \
        simulator with one display, whose framebuffer is read in place; --mask-region paints \
        a rectangle in points black on every one of them, and a frame that may have been taken in another orientation \
        or size than the first is replaced by the last masked frame. bgra passes the device's own video stream through \
        and takes no --mask-region. Video cannot be masked by the accessibility tree: --mask-secure, --mask-id, \
        --mask-label, --mask-label-contains, --mask-text and --mask-emails exit 1 with video_unmasked and send nothing, as does a stream \
        while the evidence run masks emails or ids. One tree read before the first frame refuses the same way when a password \
        field, keyboard text beside the keys, an iOS keyboard's bar or Android's copy preview is on screen or the tree cannot be read \
        (OFFSIDER_MASK_SECURE=0 skips it outside a run). \
        An Android autofill chip with a saved email can still show, as the tree may not list its text: use `screenshot`, or run `offsider keyboard hide` first. \
        --unmasked streams anyway, \
        with a warning; when an agent runs it, a person confirms first (person_required without a terminal). A stop before the first frame ends it at once with nothing streamed (exit 1, video_failed); \
        bgra has no first-frame signal, so there it exits 0 with no frames. A simulator or emulator that stops answering for 30 s ends it \
        (exit 1, device_unresponsive), and a stop that a stalled reader or capture holds up ends it within 5 s (exit 1, video_failed).
        """
    )

    @OptionGroup
    var deviceOption: DeviceOption

    @OptionGroup
    var appOption: AppOption

    @Option(help: "Output format: mjpeg, raw, ffmpeg, bgra (default: mjpeg)")
    var format: OutputFormat = .mjpeg

    @Option(help: VideoFrameRate.help)
    var fps: Int = 10

    @Option(help: "JPEG quality (1-100, default: 80)")
    var quality: Int = 80

    @Option(help: "Scale factor (0.1-1.0, default: 1.0)")
    var scale: Double = 1.0

    @OptionGroup
    var masks: VideoMaskOptions

    func validate() throws {
        try VideoFrameRate.validate(fps, device: deviceOption.id)

        guard quality >= 1 && quality <= 100 else {
            throw ValidationError("Quality must be between 1 and 100")
        }

        guard scale >= 0.1 && scale <= 1.0 else {
            throw ValidationError("Scale must be between 0.1 and 1.0")
        }

        if format == .bgra, !masks.maskRegions.isEmpty {
            throw ValidationError("--mask-region paints screenshot frames, and --format bgra passes the device's own video through unpainted. Use --format mjpeg, raw or ffmpeg.")
        }
    }

    @MainActor
    func run() async throws {
        let cancellationFlag = CancellationFlag()
        let stop = RecordingStop(command: "stream-video")
        let signalObserver = SignalObserver(signals: [SIGINT, SIGTERM], queue: RecordVideo.signalQueue) {
            stop.request()
            Task {
                await cancellationFlag.cancel()
            }
        }
        defer { signalObserver.invalidate() }

        try await masks.confirmUnmasked(command: "stream-video")
        let checksSecureField = try masks.requireMaskable(command: "stream-video")
        try await masks.confirmCheckOff(command: "stream-video")
        let regions = try masks.regions()
        let logger = OffsiderLogger()
        let route = try await DeviceRouter.route(deviceOption.id, logger: logger)
        try EvidenceRecorder.current.refuseEndedRun(route.device)
        await appOption.apply(to: route)
        let backend = route.backend
        let (booted, marker) = try await RecordVideo.start(command: "stream-video", backend: backend, device: route.device, checksSecureField: checksSecureField)
        let device = booted.id
        defer {
            stop.finished()
            marker.remove()
        }
        defer { (backend as? any FullRateFrameCapturing)?.endFrames(for: device) }
        if format != .bgra { try await VideoFrameRate.require(fps, backend: backend, device: device) }

        switch format {
        case .bgra:
            guard stop.beginCapturing() else {
                throw CLIError(errorDescription: RecordingStop.earlyMessage("stream-video"), reason: .videoFailed)
            }
            try await streamBGRA(from: backend, device: device, noun: booted.videoSourceNoun, cancellationFlag: cancellationFlag)
        default:
            Console.current.aside(
                "Starting screenshot-based video stream from \(booted.videoSourceNoun) \(device.rawValue)...",
                person: StartPersonView.streamHeader(device: device.rawValue, format: format.rawValue, fps: fps)
            )
            Console.current.aside("Format: \(format.rawValue), FPS: \(fps), Quality: \(quality), Scale: \(scale)", person: nil)
            Console.current.aside("Press Ctrl+C to stop streaming", person: nil)
            let source = VideoFrameSource(backend: backend, device: device, scale: scale, regions: regions)
            try await Self.streamFrames(from: source, format: format, fps: fps, quality: quality, scale: scale, stop: stop, to: .standardOutput)
        }
    }

    // MARK: - Screenshot-based streaming

    /// The stream counts as begun at its first frame, so until then a stop ends it at once and nothing reaches `destination`.
    @MainActor
    static func streamFrames(
        from source: VideoFrameSource,
        format: OutputFormat,
        fps: Int,
        quality: Int,
        scale: Double,
        stop: RecordingStop,
        readLimit: Duration? = nil,
        to destination: FileHandle
    ) async throws {
        let device = source.device
        let readLimit = readLimit ?? RecordVideo.readLimit(for: device)
        let watchdog = RecordVideo.watchdog(stop)
        let early = CLIError(errorDescription: RecordingStop.earlyMessage("stream-video"), reason: .videoFailed)
        var pending = try await watchdog.guardingRead(of: device, extra: RecordVideo.watchdogExtra) {
            try await source.firstFrame { error in
                RecordVideo.frameFailed(error)
            }
        }
        var pacer = FramePacer(fps: fps)
        let encode = { (image: CGImage) throws -> Data in
            try VideoFrameUtilities.jpegData(from: image, scale: source.scalesItself ? 1 : scale, quality: quality)
        }
        let mjpegBoundary = "--mjpegstream"
        var begun = false

        func begin() throws {
            guard !begun else { return }
            guard stop.beginCapturing() else { throw early }
            begun = true
            if format == .mjpeg {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=\(mjpegBoundary)\r\n\r\n"
                destination.write(Data(header.utf8))
            }
        }

        if pending != nil { try begin() }

        var frameCount: UInt64 = 0
        var heldCount = 0
        let startTime = Date()
        let clock = ContinuousClock()
        var lastFrameAt = clock.now
        var hung = false
        var lastSent: Data?

        streaming: while true {
            if Task.isCancelled {
                break
            }
            if stop.isRequested {
                break
            }


            let frame: VideoFrame
            if let first = pending {
                frame = VideoFrame(image: first, held: false)
                pending = nil
            } else {
                switch await watchdog.guardingRead(of: device, extra: RecordVideo.watchdogExtra, { await source.next(stop: stop, readLimit: readLimit) }) {
                case .frame(let next):
                    frame = next
                case .failed(let error):
                    RecordVideo.frameFailed(error)
                    if let readLimit, clock.now - lastFrameAt >= readLimit {
                        hung = true
                        break streaming
                    }
                    try? await pacer.wait()
                    continue streaming
                case .ended:
                    break streaming
                case .hung:
                    hung = true
                    break streaming
                }
            }
            lastFrameAt = clock.now
            try begin()

            do {
                let processedData = try frame.unchanged ? lastSent ?? encode(frame.image) : encode(frame.image)
                lastSent = processedData

                switch format {
                case .mjpeg:
                    let frameHeader = "\(mjpegBoundary)\r\nContent-Type: image/jpeg\r\nContent-Length: \(processedData.count)\r\n\r\n"
                    destination.write(Data(frameHeader.utf8))
                    destination.write(processedData)
                    destination.write(Data("\r\n".utf8))
                case .raw:
                    var length = UInt32(processedData.count).bigEndian
                    destination.write(Data(bytes: &length, count: 4))
                    destination.write(processedData)
                case .ffmpeg:
                    destination.write(processedData)
                case .bgra:
                    break
                }

                frameCount += 1
                if frame.held { heldCount += 1 }

                if frameCount % UInt64(max(1, fps)) == 0 {
                    let elapsed = Date().timeIntervalSince(startTime)
                    if elapsed > 0 {
                        let actualFPS = Double(frameCount) / elapsed
                        Console.current.aside(String(format: "Captured %llu frames (%.1f FPS actual)", frameCount, actualFPS), person: nil)
                    }
                }
            } catch {
                RecordVideo.frameFailed(error)
            }

            try? await pacer.wait()
        }

        guard begun else {
            if hung { throw unanswered(device) }
            throw early
        }
        if format == .mjpeg {
            destination.write(Data("\(mjpegBoundary)--\r\n".utf8))
        }

        let elapsed = Date().timeIntervalSince(startTime)
        if frameCount > 0 && elapsed > 0 {
            let avgFPS = Double(frameCount) / elapsed
            let held = heldCount > 0 ? ", \(heldCount) held" : ""
            let summary = String(format: "Streamed %llu frames in %.1f seconds (%.1f FPS average)", frameCount, elapsed, avgFPS)
            Console.current.clearLine()
            Console.current.aside(summary + held, person: String(format: "Streamed %llu frames in %.1f s", frameCount, elapsed) + held)
        }
        if hung { throw unanswered(device) }
    }

    private static func unanswered(_ device: DeviceID) -> CLIError {
        CLIError(
            errorDescription: "\(device.rawValue) stopped answering, so the stream ended.",
            reason: .deviceUnresponsive,
            hint: "offsider doctor --device \(device.rawValue)"
        )
    }

    // MARK: - BGRA streaming

    private func streamBGRA(
        from backend: any DeviceBackend,
        device: DeviceID,
        noun: String,
        cancellationFlag: CancellationFlag
    ) async throws {
        guard let streamer = backend as? any RawVideoStreaming else {
            throw CLIError(errorDescription: "BGRA streaming is not supported for device \(device.rawValue).", reason: .notSupported)
        }

        Console.current.aside(
            "Starting BGRA video stream from \(noun) \(device.rawValue)...",
            person: StartPersonView.streamHeader(device: device.rawValue, format: "bgra", fps: nil)
        )
        Console.current.aside("Format: bgra, Quality: \(quality), Scale: \(scale)", person: nil)
        Console.current.line("Note: This is raw pixel data. Use ffmpeg to convert:", person: .note(
            "Raw BGRA pixels; pipe them to ffmpeg to convert",
            see: "offsider stream-video --format bgra --device \(device.rawValue) | ffmpeg -f rawvideo -pixel_format bgra -video_size WIDTHxHEIGHT -i - output.mp4"
        ))
        Console.current.aside("  offsider stream-video --format bgra --device <DEVICE_ID> | ffmpeg -f rawvideo -pixel_format bgra -video_size WIDTHxHEIGHT -i - output.mp4", person: nil)
        if device.platform == .android {
            Console.current.line(
                "Note: the Android Emulator sends a new frame only when the screen changes, so a still screen sends one frame.",
                person: .note("The emulator sends a frame only when the screen changes")
            )
        }
        Console.current.aside("Press Ctrl+C to stop streaming", person: nil)

        try await streamer.streamBGRA(
            from: device,
            fps: fps,
            quality: quality,
            scale: scale,
            to: STDOUT_FILENO,
            isCancelled: { await cancellationFlag.isCancelled() }
        )
    }
}
