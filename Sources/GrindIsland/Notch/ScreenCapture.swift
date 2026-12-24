import AVFoundation
import ScreenCaptureKit

/// The parts of a recording that need a real screen or real sound; tests stand in for them.
protocol CaptureStream {
    func startCapture() async throws
    func stopCapture() async throws
}
extension SCStream: CaptureStream {}
protocol SoundTap: AnyObject {
    func start(queue: DispatchQueue, onSample: @escaping (CMSampleBuffer) -> Void) -> Bool
    func stop()
}
extension SystemAudioTap: SoundTap {}

/// Records one display with ScreenCaptureKit into a .mov: the picture, and optionally the Mac's own sound and the
/// microphone (macOS 15+), each its own audio track. GrindIsland itself (the island) is left out of the picture and
/// the sound. All writer work happens on `queue`, where ScreenCaptureKit delivers the samples.
class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    /// How a recording ended: `partial` = writing broke off (disk full, disk unplugged), what came before can be played.
    enum Outcome { case saved, partial, lost }
    struct Options: Equatable { var systemAudio: Bool; var microphone: Bool }

    let queue = DispatchQueue(label: "com.grindisland.capture")
    private var stream: CaptureStream?   // queue
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    private var sound: AVAssetWriterInput?
    private var mic: AVAssetWriterInput?
    private var tap: SoundTap?           // queue: the Mac's sound via a Core Audio tap; nil: ScreenCaptureKit takes it
    private var sessionStarted = false   // queue
    private var audioSince: CMTime?      // queue: first system-audio sample; the movie starts once sound has settled
    private var videoSince: CMTime?      // queue: first frame (no sound within 1 s: start anyway)
    private var finishing = false        // queue
    private var pausedAt: CMTime?        // queue: host time the pause began; samples from then on are dropped
    private var resumedAt: CMTime?       // queue: samples captured before this (delivered late) are dropped
    private var offset = CMTime.zero     // queue: total paused time, taken off every timestamp so the movie has no gap
    private var ended: ((Outcome) -> Void)? // queue
    private var closed: (() -> Void)?    // queue: called once the file is closed (quitting)
    private var fileClosed = false       // queue: nothing left to wait for when quitting
    private var stoppedAt: CMTime?       // queue: host time stop was asked for (stopping the stream takes a moment)
    private var lastFrame = CMTime.zero  // queue: time in the movie of the last frame written
    private var broken = false           // queue: writing failed, stopping
    private var stopRequested = false    // queue: stop came; a start still under way ends at its next checkpoint

    /// Whether this macOS can record the microphone along with the screen.
    static var canRecordMicrophone: Bool { if #available(macOS 15.0, *) { return true } else { return false } }

    /// Even pixel sizes (H.264 needs them) for a display of `points` at `scale`.
    static func pixelSize(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (Int((points.width * scale).rounded()) & ~1, Int((points.height * scale).rounded()) & ~1)
    }

    /// Starts recording; `ready(true)` once frames flow, `ready(false)` if it could not start (most often: no Screen
    /// Recording permission yet). After a start, or if stopped while starting, `ended(outcome)` reports once the file is
    /// closed. Both on main.
    func start(displayID: CGDirectDisplayID, scale: CGFloat, to url: URL, options: Options,
               ready: @escaping (Bool) -> Void, ended: @escaping (Outcome) -> Void) {
        onEnd(ended)
        Task {
            await record(to: url, options: options, tap: options.systemAudio ? SystemAudioTap() : nil, ready: ready) {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                    throw CocoaError(.featureUnsupported)
                }
                let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
                let size = Self.pixelSize(points: CGSize(width: display.width, height: display.height), scale: scale)
                return Source(width: size.width, height: size.height) { [self] tapped in
                    let config = SCStreamConfiguration()
                    config.width = size.width
                    config.height = size.height
                    config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                    config.queueDepth = 6
                    config.showsCursor = true
                    config.capturesAudio = options.systemAudio && !tapped
                    config.excludesCurrentProcessAudio = false   // GrindIsland plays no sound
                    config.sampleRate = 48_000
                    config.channelCount = 2
                    if #available(macOS 15.0, *) {
                        config.captureMicrophone = options.microphone
                        config.showMouseClicks = true
                    }
                    let stream = SCStream(filter: filter, configuration: config, delegate: self)
                    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                    if config.capturesAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
                    if #available(macOS 15.0, *), options.microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
                    return stream
                }
            }
        }
    }

    /// What is recorded: its size in pixels and how to make its stream (`tapped`: the sound comes from the tap).
    struct Source { let width, height: Int; let stream: (_ tapped: Bool) throws -> CaptureStream }

    /// The start itself, apart from `start` so tests need no screen, sound or permission. `stop()` can come at any
    /// moment: it takes the tap if there is one by then, and the next `checkpoint` ends the start.
    func record(to url: URL, options: Options, tap: SoundTap?, ready: @escaping (Bool) -> Void,
                from source: () async throws -> Source) async {
        var created = false   // only delete the file this attempt made, never one that was already there
        do {
            let source = try await source()
            try checkpoint()
            // The Mac's sound: a Core Audio tap first (ScreenCaptureKit's own audio capture briefly interrupts
            // playback when it starts); ScreenCaptureKit only if the tap cannot be made.
            let tapped = tap?.start(queue: queue) { [weak self] s in self?.appendSound(s) } ?? false
            try checkpoint { if tapped { self.tap = tap } }

            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)   // makes no file yet
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: source.width, AVVideoHeightKey: source.height])
            video.expectsMediaDataInRealTime = true
            writer.add(video)
            func audioInput() -> AVAssetWriterInput {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 160_000])
                input.expectsMediaDataInRealTime = true
                writer.add(input)
                return input
            }
            let sound = options.systemAudio ? audioInput() : nil
            let mic = options.microphone && Self.canRecordMicrophone ? audioInput() : nil

            let stream = try source.stream(tapped)
            try begin(writer, video: video, sound: sound, mic: mic)
            created = true
            try checkpoint()
            try await stream.startCapture()
            let runs: Bool = queue.sync {
                guard !stopRequested, !finishing else { return false }
                self.stream = stream
                return true
            }
            guard runs else {
                try? await stream.stopCapture()
                throw CancellationError()
            }
            DispatchQueue.main.async { ready(true) }
        } catch {
            takeStreamAndTap().tap?.stop()
            enum End { case cancelled(((Outcome) -> Void)?), failed, closing }
            let (end, closed): (End, (() -> Void)?) = queue.sync {
                if finishing || broken { return (.closing, nil) }
                let end: End = stopRequested ? .cancelled(ended) : .failed
                writer?.cancelWriting(); writer = nil; ended = nil
                fileClosed = true
                defer { self.closed = nil }
                return (end, self.closed)
            }
            // The file is already being closed (writing failed on the way): `finish` keeps what can be played and reports.
            if case .closing = end { finish(); return }
            if created { try? FileManager.default.removeItem(at: url) }
            closed?()
            DispatchQueue.main.async { if case .cancelled(let ended) = end { ended?(.lost) } else { ready(false) } }
        }
    }

    /// Runs `keep`, and throws if the start is not to go on.
    private func checkpoint(_ keep: () -> Void = {}) throws {
        try queue.sync {
            keep()
            if stopRequested || finishing { throw CancellationError() }
        }
    }

    func onEnd(_ ended: @escaping (Outcome) -> Void) { queue.sync { self.ended = ended } }

    /// Opens the movie: from here on samples are written (apart from `start` so tests need no screen). If it throws, it
    /// leaves no file of its own behind and any other file alone.
    func begin(_ writer: AVAssetWriter, video: AVAssetWriterInput, sound: AVAssetWriterInput? = nil, mic: AVAssetWriterInput? = nil) throws {
        let taken = FileManager.default.fileExists(atPath: writer.outputURL.path)
        try queue.sync {
            self.writer = writer; self.video = video; self.sound = sound; self.mic = mic
            self.sessionStarted = false; self.finishing = false; self.fileClosed = false; self.broken = false; self.stoppedAt = nil; self.audioSince = nil; self.videoSince = nil
            self.pausedAt = nil; self.resumedAt = nil; self.offset = .zero
            // The file is made playable every 10 s, so a full disk, a crash or a power cut costs seconds, not the movie.
            writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)
            guard writer.startWriting() else {
                let error = writer.error ?? CocoaError(.fileWriteUnknown)
                // Somebody else's file may also have appeared since the look above: the writer says so.
                if !taken, (error as? AVError)?.code != .fileAlreadyExists { try? FileManager.default.removeItem(at: writer.outputURL) }
                self.writer = nil
                throw error
            }
        }
    }

    /// `closed` runs off the main thread once the file is closed (or could not be).
    func stop(closed: (() -> Void)? = nil) {
        let done: Bool = queue.sync {
            if fileClosed { return true }
            if let closed { self.closed = closed }   // still being written (stopped a moment ago): called when it is closed
            stopRequested = true
            if stoppedAt == nil { stoppedAt = CMClockGetTime(CMClockGetHostTimeClock()) }
            return false
        }
        if done { closed?() }
        let (s, t) = takeStreamAndTap()
        t?.stop()
        guard let s else { return }   // still starting: `record` sees `stopRequested`, ends it and reports
        Task { try? await s.stopCapture(); finish() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        takeStreamAndTap().tap?.stop()
        finish()
    }

    /// Stop (main) and an error stop (ScreenCaptureKit's thread) can race: only one of them gets the stream and tap.
    private func takeStreamAndTap() -> (stream: CaptureStream?, tap: SoundTap?) {
        queue.sync {
            defer { stream = nil; tap = nil }
            return (stream, tap)
        }
    }

    /// Pauses or resumes: nothing is written while paused, and the movie continues without a gap afterwards.
    func setPaused(_ paused: Bool) {
        queue.async {
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if paused {
                if self.pausedAt == nil { self.pausedAt = now }
            } else if let at = self.pausedAt {
                self.offset = self.offset + (now - at)
                self.pausedAt = nil
                self.resumedAt = now
            }
        }
    }

    /// `sample` moved back by the paused time; nil if it was captured during a pause (on `queue`).
    private func unpaused(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        Self.keep(sample.presentationTimeStamp, pausedAt: pausedAt, resumedAt: resumedAt) ? Self.shifted(sample, by: offset) : nil
    }

    static func keep(_ t: CMTime, pausedAt: CMTime?, resumedAt: CMTime?) -> Bool {
        if let p = pausedAt, t >= p { return false }
        if let r = resumedAt, t < r, pausedAt == nil { return false }
        return true
    }

    static func shifted(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard offset > .zero else { return sample }
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else { return nil }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count) == noErr
        else { return nil }
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - offset
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - offset }
        }
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: count,
                                                     sampleTimingArray: &timing, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer raw: CMSampleBuffer, of type: SCStreamOutputType) { write(raw, type) }

    /// One captured sample (on `queue`).
    func write(_ raw: CMSampleBuffer, _ type: SCStreamOutputType) {
        if writer?.status == .failed { stopBroken(); return }
        guard raw.isValid, !finishing, let writer = writer, writer.status == .writing else { return }
        if type == .audio { appendSound(raw); return }
        guard let sample = unpaused(raw) else { return }
        switch type {
        case .screen:
            // Only frames with new content (idle / blank frames carry no image).
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            if !sessionStarted {
                // With the Mac's sound: start once it has flowed for 0.3 s, so the moment macOS hooks into the audio
                // (a short dropout) is not in the movie.
                let t = sample.presentationTimeStamp
                if videoSince == nil { videoSince = t }
                if sound != nil, !Self.readyToStart(frame: t, audioSince: audioSince, videoSince: videoSince ?? t) { return }
                writer.startSession(atSourceTime: t)
                sessionStarted = true
                lastFrame = t   // even if this frame cannot be written: the session must not end before it started
            }
            if let v = video, v.isReadyForMoreMediaData, v.append(sample) { lastFrame = sample.presentationTimeStamp }
        default:
            if #available(macOS 15.0, *), type == .microphone, sessionStarted, let m = mic, m.isReadyForMoreMediaData { m.append(sample) }
        }
    }

    /// Whether the movie may begin at `frame`: sound has flowed for 0.3 s, or none came within 1 s of the first frame.
    static func readyToStart(frame: CMTime, audioSince: CMTime?, videoSince: CMTime) -> Bool {
        if let a = audioSince { return CMTimeGetSeconds(frame - a) >= 0.3 }
        return CMTimeGetSeconds(frame - videoSince) >= 1
    }

    /// The Mac's sound, from the tap or from ScreenCaptureKit (on `queue`).
    private func appendSound(_ raw: CMSampleBuffer) {
        guard !finishing, let writer = writer, writer.status == .writing, let sample = unpaused(raw) else { return }
        if audioSince == nil { audioSince = sample.presentationTimeStamp }
        if sessionStarted, let a = sound, a.isReadyForMoreMediaData { a.append(sample) }
    }

    /// The writer failed on the way (on `queue`): end the recording now, not when the user presses stop much later.
    private func stopBroken() {
        guard !finishing, !broken else { return }
        broken = true
        stopRequested = true   // still starting: stop the stream once it runs
        DispatchQueue.global().async {   // taking the stream waits for `queue`
            let (s, t) = self.takeStreamAndTap()
            t?.stop()
            Task { try? await s?.stopCapture() }
            self.finish()
        }
    }

    /// Writing failed: keeps what was written if it can be played (only then is the user told so).
    private static func salvage(_ url: URL, _ report: @escaping (Outcome) -> Void) {
        Task {
            let playable = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
            if !playable { try? FileManager.default.removeItem(at: url) }
            report(playable ? .partial : .lost)
        }
    }

    /// Closes the file once (stop and an error can both lead here).
    func finish() {
        queue.async {
            guard !self.finishing, let writer = self.writer else { return }
            self.finishing = true
            let done = self.ended
            self.ended = nil
            let report: (Outcome) -> Void = { outcome in
                self.queue.async {
                    self.fileClosed = true
                    self.closed?(); self.closed = nil
                    DispatchQueue.main.async { done?(outcome) }
                }
            }
            guard self.sessionStarted else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: writer.outputURL)
                report(.lost)
                return
            }
            guard writer.status == .writing else { Self.salvage(writer.outputURL, report); return }
            // A still screen sends no frames: without an explicit end the movie stops at the last change on screen.
            let end = (self.pausedAt ?? self.stoppedAt ?? CMClockGetTime(CMClockGetHostTimeClock())) - self.offset
            writer.endSession(atSourceTime: CMTimeMaximum(end, self.lastFrame))
            self.video?.markAsFinished(); self.sound?.markAsFinished(); self.mic?.markAsFinished()
            writer.finishWriting { if writer.status == .completed { report(.saved) } else { Self.salvage(writer.outputURL, report) } }
        }
    }
}
