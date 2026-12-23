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

    private func open(sound: Bool = false) throws -> (ScreenCapture, AVAssetWriter) {
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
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
        c.begin(writer, video: video, sound: audio)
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
}
