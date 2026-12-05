import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation

/// The Mac's own sound through a Core Audio process tap (macOS 14.2+), for screen recordings. ScreenCaptureKit can take
/// the sound too, but starting its audio capture briefly interrupts what is playing; the tap is the route Apple suggests
/// for system audio. Samples come as `CMSampleBuffer`s stamped on the host clock, the same clock ScreenCaptureKit
/// stamps its frames with, so picture and sound line up in the movie.
final class SystemAudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var format: CMAudioFormatDescription?
    private var asbd = AudioStreamBasicDescription()

    /// Starts delivering samples to `onSample` on `queue`. False (and nothing left behind) if the tap cannot be made:
    /// older macOS, no permission, no output device.
    func start(queue: DispatchQueue, onSample: @escaping (CMSampleBuffer) -> Void) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(desc, &tapID) == noErr, tapID != kAudioObjectUnknown else { return fail() }

        guard let outputUID = Self.defaultOutputUID() else { return fail() }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "GrindIsland Recording",
            kAudioAggregateDeviceUIDKey: "com.grindisland.recording.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr else { return fail() }

        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd) == noErr, asbd.mSampleRate > 0,
              CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                             magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                             formatDescriptionOut: &format) == noErr, let format = format else { return fail() }

        let rate = asbd.mSampleRate
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, inputTime, _, _ in
            guard inputTime.pointee.mFlags.contains(.hostTimeValid),
                  let sample = Self.sampleBuffer(input, format: format, rate: rate,
                                                 hostTime: inputTime.pointee.mHostTime) else { return }
            onSample(sample)
        }
        guard status == noErr, procID != nil, AudioDeviceStart(aggregateID, procID) == noErr else { return fail() }
        return true
    }

    func stop() {
        if let p = procID {
            AudioDeviceStop(aggregateID, p)
            AudioDeviceDestroyIOProcID(aggregateID, p)
            procID = nil
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID); aggregateID = kAudioObjectUnknown }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
            tapID = kAudioObjectUnknown
        }
    }

    private func fail() -> Bool { stop(); return false }

    /// Copies one IO cycle's audio into a sample buffer stamped with its host time.
    private static func sampleBuffer(_ list: UnsafePointer<AudioBufferList>, format: CMAudioFormatDescription,
                                     rate: Double, hostTime: UInt64) -> CMSampleBuffer? {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = abl.first, first.mDataByteSize > 0,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee, asbd.mBytesPerFrame > 0 else { return nil }
        let frames = CMItemCount(first.mDataByteSize / asbd.mBytesPerFrame)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(hostTime),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                                   refcon: nil, formatDescription: format, sampleCount: frames, sampleTimingEntryCount: 1,
                                   sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sample) == noErr, let s = sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(s, blockBufferAllocator: kCFAllocatorDefault,
                                                             blockBufferMemoryAllocator: kCFAllocatorDefault,
                                                             flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                             bufferList: list) == noErr else { return nil }
        return s
    }

    private static func defaultOutputUID() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        addr.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &uid) == noErr, let u = uid else { return nil }
        return u.takeRetainedValue() as String
    }
}
