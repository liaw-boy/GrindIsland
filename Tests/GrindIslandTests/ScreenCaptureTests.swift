import AVFoundation
import ScreenCaptureKit
import XCTest
@testable import GrindIsland

/// The movie-writing half of `ScreenCapture`, fed made-up frames into a temporary folder (no screen, no permission).
final class ScreenCaptureTests: XCTestCase {
    private var dir: URL!
    private var movie: URL { dir.appendingPathComponent("movie.mov") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func open(sound: Bool = false, at url: URL? = nil) throws -> (ScreenCapture, AVAssetWriter) {
        let writer = try AVAssetWriter(outputURL: url ?? movie, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        var audio: AVAssetWriterInput?
        if sound {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000])
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            audio = a
        }
        let c = ScreenCapture()
        try c.begin(writer, video: video, sound: audio)
        return (c, writer)
    }

    /// A frame as ScreenCaptureKit delivers it, marked complete.
    private func frame(at t: CMTime) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        let image = try XCTUnwrap(pixels)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: t, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: try XCTUnwrap(format),
                                                 sampleTiming: &timing, sampleBufferOut: &out)
        let sample = try XCTUnwrap(out)
        let info = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary])
        info[0][SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
        return sample
    }

    private var hostNow: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    private func seconds(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
    private func write(_ c: ScreenCapture, _ t: CMTime) throws {
        let f = try frame(at: t)
        c.queue.sync { c.write(f, .screen) }
    }

    func testQuittingWhileTheMovieIsClosingWaitsForTheFile() throws {
        let (c, writer) = try open()
        let from = hostNow - seconds(2)
        for i in 0..<30 { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 30)); usleep(2_000) }
        c.finish()   // the stop button…
        let closed = expectation(description: "closed")
        var status: AVAssetWriter.Status?
        c.stop { status = writer.status; closed.fulfill() }   // …then quitting at once
        wait(for: [closed], timeout: 5)
        XCTAssertEqual(status, .completed, "quitting now would leave a movie that cannot be opened")
    }

    func testTheMovieLastsUntilTheStopEvenWhenTheScreenStoodStill() async throws {
        let (c, _) = try open()
        let ended = expectation(description: "ended")
        c.onEnd { _ in ended.fulfill() }
        // Frames only during the first second, then four seconds of nothing new on screen.
        let from = hostNow - seconds(5)
        for i in 0..<30 { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 30)); usleep(2_000) }
        let stopped = (hostNow - from).seconds   // 5 s and the time the writing took (seconds on a busy Mac)
        c.finish()
        await fulfillment(of: [ended], timeout: 5)
        let picture = try await AVURLAsset(url: movie).loadTracks(withMediaType: .video)
        let length = try await XCTUnwrap(picture.first).load(.timeRange).duration.seconds
        XCTAssertEqual(length, stopped, accuracy: 0.5)
    }

    func testAPauseAtTheEndIsNotInTheMovie() async throws {
        let (c, _) = try open()
        let ended = expectation(description: "ended")
        c.onEnd { _ in ended.fulfill() }
        let from = hostNow - seconds(2)
        for i in 0..<30 { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 30)); usleep(2_000) }
        let paused = (hostNow - from).seconds
        c.setPaused(true)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        c.finish()
        await fulfillment(of: [ended], timeout: 5)
        let length = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertEqual(length, paused, accuracy: 0.5)
    }

    func testAnInterruptedMovieCanStillBeOpened() async throws {
        let (c, _) = try open()
        let from = hostNow - seconds(30)
        for i in 0..<250 { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 10)); usleep(3_000) }   // 25 s
        try await Task.sleep(nanoseconds: 500_000_000)
        // What a crash or a power cut leaves: the file as it is on disk now.
        let copy = dir.appendingPathComponent("copy.mov")
        try FileManager.default.copyItem(at: movie, to: copy)
        let playable = (try? await AVURLAsset(url: copy).load(.isPlayable)) ?? false
        XCTAssertTrue(playable)
        if playable {
            let length = try await AVURLAsset(url: copy).load(.duration).seconds
            XCTAssertGreaterThan(length, 9)
        }
        c.finish()
    }

    /// A real full disk: a 3 MB one in the temporary folder (not shown in Finder).
    func testAFullDiskEndsTheRecordingAndKeepsWhatWasWritten() async throws {
        let image = dir.appendingPathComponent("small.dmg"), disk = dir.appendingPathComponent("disk", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        guard hdiutil(["create", "-size", "3m", "-fs", "HFS+", "-volname", "CaptureTest", image.path]),
              hdiutil(["attach", image.path, "-nobrowse", "-mountpoint", disk.path]) else { throw XCTSkip("no small disk to fill") }
        defer { _ = hdiutil(["detach", disk.path, "-force"]) }
        let file = disk.appendingPathComponent("movie.mov")
        let (c, writer) = try open(at: file)
        let ended = expectation(description: "ended")
        var outcome: ScreenCapture.Outcome?
        c.onEnd { outcome = $0; ended.fulfill() }
        let from = hostNow - seconds(100)
        for i in 0..<250 { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 10)); usleep(3_000) }   // 25 s
        try await Task.sleep(nanoseconds: 300_000_000)
        // Something else fills the disk.
        let filler = Darwin.open(disk.appendingPathComponent("filler").path, O_CREAT | O_WRONLY, 0o600)
        for size in [65_536, 4_096, 512] { let block = [UInt8](repeating: 7, count: size); while Darwin.write(filler, block, size) == size {} }
        close(filler)
        for i in 250..<900 where writer.status == .writing { try write(c, from + CMTime(value: CMTimeValue(i), timescale: 10)); usleep(3_000) }
        XCTAssertEqual(writer.status, .failed, "precondition: the disk is full")
        try write(c, from + seconds(95))   // the next frame ends the recording, nobody presses stop
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(outcome, .partial)
        let length = try await AVURLAsset(url: file).load(.duration).seconds
        XCTAssertGreaterThan(length, 9)
    }

    func testAFolderThatCannotBeWrittenToIsAnErrorAtTheStart() throws {
        XCTAssertThrowsError(try open(at: dir.appendingPathComponent("missing/movie.mov")))
    }

    func testAFileSomebodyElseMadeUnderTheSameNameStays() throws {
        try Data("not ours".utf8).write(to: movie)
        XCTAssertThrowsError(try open())
        XCTAssertEqual(try? Data(contentsOf: movie), Data("not ours".utf8))
    }

    private func hdiutil(_ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = arguments + ["-quiet"]
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

/// The real start and stop, with a stand-in for the screen and the sound: `stop()` at every moment of the start.
final class CaptureStartStopTests: XCTestCase {
    private enum Moment: CaseIterable { case beforeTheTap, whileTheTapStarts, beforeTheFile, whileTheStreamStarts, onceReady }

    private final class Tap: SoundTap {
        var starts = 0, stops = 0, onStart = {}
        func start(queue: DispatchQueue, onSample: @escaping (CMSampleBuffer) -> Void) -> Bool { starts += 1; onStart(); return true }
        func stop() { stops += 1 }
    }
    private final class Stream: CaptureStream {
        var starts = 0, stops = 0, onStart: () throws -> Void = {}
        func startCapture() async throws { starts += 1; try onStart() }
        func stopCapture() async throws { stops += 1 }
    }

    private var file: URL!
    private let c = ScreenCapture(), tap = Tap(), stream = Stream()
    private var readies: [Bool] = [], ends: [ScreenCapture.Outcome] = []

    override func setUp() { file = FileManager.default.temporaryDirectory.appendingPathComponent("start-\(UUID().uuidString).mov") }
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func record(_ c: ScreenCapture, _ tap: Tap, _ stream: Stream, sourceReady: () -> Void = {}, streamMade: @escaping () -> Void = {}) async {
        c.onEnd { self.ends.append($0) }
        await c.record(to: file, options: .init(systemAudio: true, microphone: false), tap: tap, ready: { self.readies.append($0) }) {
            sourceReady()
            return .init(width: 64, height: 64) { _ in streamMade(); return stream }
        }
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 200_000_000) }

    func testAStopAtAnyMomentOfTheStartEndsItAll() async {
        for moment in Moment.allCases {
            let c = ScreenCapture(), tap = Tap(), stream = Stream()
            readies = []; ends = []
            let closed = expectation(description: "closed, \(moment)")
            let stop = { c.stop { closed.fulfill() } }
            if moment == .whileTheTapStarts { tap.onStart = stop }
            if moment == .whileTheStreamStarts { stream.onStart = stop }
            await record(c, tap, stream, sourceReady: { if moment == .beforeTheTap { stop() } }, streamMade: { if moment == .beforeTheFile { stop() } })
            if moment == .onceReady { stop() }
            await fulfillment(of: [closed], timeout: 5)
            await settle()
            XCTAssertEqual(tap.stops, tap.starts, "\(moment): the tap, once")
            XCTAssertEqual(tap.starts, moment == .beforeTheTap ? 0 : 1, "\(moment)")
            XCTAssertEqual(stream.stops, stream.starts, "\(moment): the stream, once")
            XCTAssertEqual(ends, [.lost], "\(moment)")
            XCTAssertEqual(readies, moment == .onceReady ? [true] : [], "\(moment)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(moment)")
            let again = expectation(description: "nothing left to wait for, \(moment)")
            c.stop { again.fulfill() }
            await fulfillment(of: [again], timeout: 5)
        }
    }

    func testAStartThatFailsStopsTheTapAndSaysSo() async {
        stream.onStart = { throw CocoaError(.featureUnsupported) }
        await record(c, tap, stream)
        await settle()
        XCTAssertEqual(tap.stops, 1)
        XCTAssertEqual(readies, [false])
        XCTAssertEqual(ends, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// Closing the file has begun while the stream was starting, and a part of the movie is kept. Then the start fails too.
    func testAFailedStartLeavesAFileThatIsAlreadyBeingClosed() async {
        stream.onStart = { [c, file] in
            c.finish()
            c.queue.sync {}
            try Data("the part that was kept".utf8).write(to: file!)
            throw CocoaError(.featureUnsupported)
        }
        await record(c, tap, stream)
        await settle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(ends, [.lost], "from closing the file")
        XCTAssertEqual(readies, [], "one answer")
        XCTAssertEqual(tap.stops, 1)
    }
}
