import Foundation
import ScreenCaptureKit
import CoreMedia
import MacToMacShared

/// 1回の接続ぶん：仮想ディスプレイを撮って、圧縮して、送る。
final class StreamSession: NSObject, SCStreamOutput, SCStreamDelegate {
    let virtualDisplay: VirtualDisplay
    let encoder: VideoEncoder
    private let connection: FramedConnection
    private let videoQueue = DispatchQueue(label: "mactomac.video", qos: .userInteractive)

    private var stream: SCStream?
    private var stopped = false
    private var lastPixelBuffer: CVPixelBuffer?

    // 統計(1秒ごとに取り出してリセット)
    private let statsLock = NSLock()
    private var sentFrames = 0
    private var skippedFrames = 0
    private var sentBytes = 0

    func takeStats() -> (sent: Int, skipped: Int, bytes: Int) {
        statsLock.lock(); defer { statsLock.unlock() }
        let r = (sentFrames, skippedFrames, sentBytes)
        sentFrames = 0; skippedFrames = 0; sentBytes = 0
        return r
    }

    var onError: ((String) -> Void)?

    init(virtualDisplay: VirtualDisplay, encoder: VideoEncoder, connection: FramedConnection) {
        self.virtualDisplay = virtualDisplay
        self.encoder = encoder
        self.connection = connection
        super.init()

        encoder.onEncoded = { [weak self] params, data, pts, keyframe in
            self?.send(params: params, data: data, pts: pts, keyframe: keyframe)
        }
    }

    func start(pixelWidth: Int, pixelHeight: Int) {
        let displayID = virtualDisplay.displayID
        Task {
            do {
                // 仮想ディスプレイが ScreenCaptureKit から見えるまで少し待つ
                var scDisplay: SCDisplay?
                for _ in 0..<40 {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    scDisplay = content.displays.first { $0.displayID == displayID }
                    if scDisplay != nil { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                guard let scDisplay else {
                    self.onError?("仮想ディスプレイが見つかりません")
                    return
                }

                let config = SCStreamConfiguration()
                config.width = pixelWidth
                config.height = pixelHeight
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.showsCursor = true
                config.queueDepth = 5
                config.capturesAudio = false

                let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
                try await stream.startCapture()

                let shouldStop = await MainActor.run { () -> Bool in
                    self.stream = stream
                    return self.stopped
                }
                if shouldStop { try? await stream.stopCapture() }
            } catch {
                self.onError?("画面の取り込みを開始できません: \(error.localizedDescription)")
            }
        }
    }

    /// main スレッドで呼ぶこと
    func stop() {
        stopped = true
        if let stream {
            stream.stopCapture { _ in }
        }
        stream = nil
        videoQueue.async {
            self.lastPixelBuffer = nil
            self.encoder.invalidate()
        }
    }

    func forceKeyframe() {
        videoQueue.async {
            if let pb = self.lastPixelBuffer {
                // 画面が止まっていても、最後の画面をキーフレームとして送り直す
                self.encoder.encode(pb, pts: CMClockGetTime(CMClockGetHostTimeClock()), forceKeyframe: true)
            } else {
                self.encoder.requestKeyframe()
            }
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        lastPixelBuffer = pb
        // 回線が詰まっていたら、このフレームは圧縮せずに捨てる(遅延をためない)
        if connection.pendingSends > 4 {
            statsLock.lock(); skippedFrames += 1; statsLock.unlock()
            return
        }
        encoder.encode(pb, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?("画面の取り込みが止まりました: \(error.localizedDescription)")
    }

    // MARK: 送信

    private func send(params: [Data]?, data: Data, pts: CMTime, keyframe: Bool) {
        if let params, !params.isEmpty {
            var d = Data()
            d.append(encoder.codec.rawValue)
            d.append(UInt8(params.count))
            for p in params {
                d.appendBE(UInt32(p.count))
                d.append(p)
            }
            connection.send(.formatDesc, d)
        }
        var d = Data(capacity: data.count + 9)
        let micros = pts.isValid ? UInt64(max(0, pts.seconds * 1_000_000)) : 0
        d.appendBE(micros)
        d.append(keyframe ? 1 : 0)
        d.append(data)
        connection.send(.videoFrame, d)
        statsLock.lock(); sentFrames += 1; sentBytes += d.count; statsLock.unlock()
    }
}
