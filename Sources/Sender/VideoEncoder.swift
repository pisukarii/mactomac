import Foundation
import VideoToolbox
import CoreMedia
import MacToMacShared

/// 画面のフレームを HEVC / H.264 に圧縮する(Apple Silicon のメディアエンジンを使う)
final class VideoEncoder {
    let codec: VideoCodecID
    private(set) var bitrate: Int
    private var session: VTCompressionSession?
    private var width = 0
    private var height = 0
    private var forceNext = true

    /// (パラメータセット(キーフレーム時のみ), 圧縮データ, 時刻, キーフレームか)
    var onEncoded: ((_ paramSets: [Data]?, _ data: Data, _ pts: CMTime, _ keyframe: Bool) -> Void)?

    init(codec: VideoCodecID, bitrate: Int) {
        self.codec = codec
        self.bitrate = bitrate
    }

    deinit { invalidate() }

    func invalidate() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    func setBitrate(_ bps: Int) {
        bitrate = bps
        if let session {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
        }
    }

    func requestKeyframe() { forceNext = true }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, forceKeyframe: Bool = false) {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        if session == nil || w != width || h != height {
            invalidate()
            makeSession(width: w, height: h)
            forceNext = true
        }
        guard let session else { return }

        var props: CFDictionary?
        if forceNext || forceKeyframe {
            props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            forceNext = false
        }
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                        duration: .invalid, frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handle(sampleBuffer)
        }
    }

    private func makeSession(width w: Int, height h: Int) {
        width = w
        height = h
        let codecType: CMVideoCodecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264

        var s: VTCompressionSession?
        let lowLatencySpec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true]
        var status = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: codecType,
                                                encoderSpecification: lowLatencySpec as CFDictionary, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        if status != noErr {
            status = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: codecType,
                                                encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard status == noErr, let s else {
            NSLog("MacToMac: エンコーダを作れませんでした status=\(status)")
            return
        }

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 60 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 3600 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 60 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
    }

    private func handle(_ sb: CMSampleBuffer) {
        var keyframe = true
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = atts.first?[kCMSampleAttachmentKey_NotSync] as? Bool {
            keyframe = !notSync
        }

        var params: [Data]?
        if keyframe, let fmt = CMSampleBufferGetFormatDescription(sb) {
            params = parameterSets(fmt)
        }

        guard let bb = CMSampleBufferGetDataBuffer(sb) else { return }
        let len = CMBlockBufferGetDataLength(bb)
        var data = Data(count: len)
        data.withUnsafeMutableBytes { raw in
            _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: raw.baseAddress!)
        }
        onEncoded?(params, data, CMSampleBufferGetPresentationTimeStamp(sb), keyframe)
    }

    private func parameterSets(_ fmt: CMFormatDescription) -> [Data] {
        var count = 0
        var result: [Data] = []
        if codec == .hevc {
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                     parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                     nalUnitHeaderLengthOut: nil) == noErr else { return [] }
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                      parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                      nalUnitHeaderLengthOut: nil) == noErr, let ptr {
                    result.append(Data(bytes: ptr, count: size))
                }
            }
        } else {
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                     parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                     nalUnitHeaderLengthOut: nil) == noErr else { return [] }
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                      parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                      nalUnitHeaderLengthOut: nil) == noErr, let ptr {
                    result.append(Data(bytes: ptr, count: size))
                }
            }
        }
        return result
    }
}
