import CoreMedia
import Foundation

/// Turns depacketized H.264 into `CMSampleBuffer`s that `AVSampleBufferDisplayLayer` can
/// render.
///
/// There is deliberately no `VTDecompressionSession` here. The display layer accepts
/// compressed sample buffers and decodes them itself, in hardware, which removes a whole
/// subsystem — session creation, callbacks, pixel-buffer pools, and the error handling for
/// all three — from a path that has to survive unattended for months.
public enum H264SampleBuffer {
    public enum Failure: Error, Equatable {
        case missingParameterSets
        case formatDescription(OSStatus)
        case blockBuffer(OSStatus)
        case sampleBuffer(OSStatus)
    }

    /// Builds the format description every sample buffer must carry.
    ///
    /// The parameter sets are passed to Apple's own parser rather than being interpreted
    /// here: the SPS encodes its dimensions in exp-Golomb fields that are genuinely fiddly
    /// to read, and getting them wrong would mean a stream that decodes but renders at the
    /// wrong size.
    public static func formatDescription(sps: Data, pps: Data) -> Result<CMFormatDescription, Failure> {
        guard !sps.isEmpty, !pps.isEmpty else { return .failure(.missingParameterSets) }

        var description: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes -> OSStatus in
            pps.withUnsafeBytes { ppsBytes -> OSStatus in
                let pointers = [
                    spsBytes.bindMemory(to: UInt8.self).baseAddress!,
                    ppsBytes.bindMemory(to: UInt8.self).baseAddress!,
                ]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: pointerBuffer.baseAddress!,
                            parameterSetSizes: sizeBuffer.baseAddress!,
                            // 4-byte length prefixes: the depacketizer emits AVCC, so this
                            // must agree with it or every NAL is read at the wrong offset.
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &description)
                    }
                }
            }
        }
        guard status == noErr, let description else { return .failure(.formatDescription(status)) }
        return .success(description)
    }

    /// Wraps one access unit for display.
    ///
    /// Timing is given as a duration-less presentation stamp taken from the RTP clock. The
    /// layer is told to display immediately rather than scheduled against a timebase: this
    /// is a live view where the only sensible policy is "show the newest frame", and a
    /// timebase would buffer to smooth a stream that nobody is going to scrub.
    public static func sampleBuffer(avcc: Data,
                                    formatDescription: CMFormatDescription,
                                    presentationTime: CMTime) -> Result<CMSampleBuffer, Failure> {
        // Let Core Media own the storage and copy into it. The alternative - pointing a
        // block buffer at the Data's bytes with kCFAllocatorNull - hands the display layer
        // memory that stops existing when this function returns, which is a use-after-free
        // that happens to work right up until it does not.
        let length = avcc.count
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer)
        guard blockStatus == kCMBlockBufferNoErr, let owned = blockBuffer else {
            return .failure(.blockBuffer(blockStatus))
        }

        let copyStatus = avcc.withUnsafeBytes { bytes -> OSStatus in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!,
                                          blockBuffer: owned,
                                          offsetIntoDestination: 0,
                                          dataLength: length)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            return .failure(.blockBuffer(copyStatus))
        }

        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: presentationTime,
                                        decodeTimeStamp: .invalid)
        var sampleSize = length
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: owned,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample)
        guard status == noErr, let sample else { return .failure(.sampleBuffer(status)) }

        // Tell the layer not to wait: attachment is on the first (only) sample.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample,
                                                                     createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                      to: CFMutableDictionary.self)
            CFDictionarySetValue(first,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return .success(sample)
    }
}
