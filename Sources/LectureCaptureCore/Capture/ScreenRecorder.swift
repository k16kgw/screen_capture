import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia

/// ScreenCaptureKit の SCStream から受け取ったサンプルバッファを AVAssetWriter で .mov に書く。
///
/// SCRecordingOutput（macOS 15+）はファイル内の0秒がホスト時刻のどこに対応するかを公開しないため、
/// クリックとの時刻同期を正確にする目的で、サンプルバッファを直接書き出す方式を採用している。
/// ファイルの0秒 = 最初の完全フレームの PTS（ホスト時刻）。
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {

    public struct Result: Sendable {
        public var url: URL
        public var firstFrameHostTime: Double
        public var duration: Double
        public var size: PixelSize
        public var frameCount: Int
        public var error: String?
    }

    public let outputURL: URL
    public let size: PixelSize
    private let filter: SCContentFilter
    private let fps: Int
    /// ディスプレイから切り出す範囲（ウィンドウ録画）。nil = 全体
    private let sourceRect: CGRect?
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "ScreenRecorder.samples", qos: .userInitiated)

    // 以下は queue 上でのみ変更
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var frames = 0
    private var stoppedError: String?
    private var finished = false

    /// 最初のフレームを受け取ったとき（ホスト時刻秒）
    public var onFirstFrame: (@Sendable (Double) -> Void)?
    /// ストリームが異常停止したとき
    public var onStreamError: (@Sendable (String) -> Void)?

    public init(display: SCDisplay, excludingApplications: [SCRunningApplication], pixelSize: PixelSize,
                outputURL: URL, fps: Int = 30, sourceRect: CGRect? = nil) {
        self.filter = SCContentFilter(display: display, excludingApplications: excludingApplications, exceptingWindows: [])
        self.sourceRect = sourceRect
        self.size = PixelSize(width: pixelSize.width / 2 * 2, height: pixelSize.height / 2 * 2)
        self.outputURL = outputURL
        self.fps = fps
    }

    public func start() async throws {
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        if let sourceRect {
            // ウィンドウの範囲だけを切り出す（範囲内のメニュー・ポップアップも映る）
            config.sourceRect = sourceRect
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        // カーソルは後処理で描画する（二重描画を避けるため収録時は非表示）
        config.showsCursor = false
        config.queueDepth = 6
        config.capturesAudio = false

        try setUpWriter()
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
    }

    private func setUpWriter() throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let pixels = Double(size.width * size.height)
        let bitrate = Int(max(4_000_000, min(40_000_000, pixels * Double(fps) * 0.15)))
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw LectureError.writerFailed("入力を追加できません") }
        writer.add(input)
        guard writer.startWriting() else {
            throw LectureError.writerFailed(writer.error?.localizedDescription ?? "開始できません")
        }
        self.writer = writer
        self.input = input
    }

    // MARK: SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !finished, sampleBuffer.isValid else { return }
        // 完全なフレームのみ（idle/blank等は画像を含まない）
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw), status == .complete else { return }
        guard let writer, let input, writer.status == .writing else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if firstPTS == nil {
            firstPTS = pts
            writer.startSession(atSourceTime: pts)
            onFirstFrame?(pts.seconds)
        }
        if input.isReadyForMoreMediaData {
            if input.append(sampleBuffer) {
                frames += 1
                lastPTS = pts
            }
        }
    }

    // MARK: SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        queue.async { self.stoppedError = message }
        onStreamError?(message)
    }

    /// 録画を止め、ファイルを確定する。異常停止後に呼んでも、それまでの映像を確定する。
    public func stop() async -> Result {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        let stopHost = CMClockGetTime(CMClockGetHostTimeClock())
        return await withCheckedContinuation { cont in
            queue.async {
                self.finished = true
                guard let writer = self.writer, let input = self.input else {
                    cont.resume(returning: Result(url: self.outputURL, firstFrameHostTime: 0, duration: 0,
                                                  size: self.size, frameCount: 0, error: self.stoppedError ?? "書き込み準備に失敗"))
                    return
                }
                guard let first = self.firstPTS else {
                    writer.cancelWriting()
                    cont.resume(returning: Result(url: self.outputURL, firstFrameHostTime: 0, duration: 0, size: self.size,
                                                  frameCount: 0, error: self.stoppedError ?? "フレームを1枚も受信できませんでした"))
                    return
                }
                // 静止画面の場合、最後のフレームを停止時刻まで延長する
                var end = stopHost
                if let last = self.lastPTS, CMTimeCompare(end, last) <= 0 {
                    end = CMTimeAdd(last, CMTime(value: 1, timescale: CMTimeScale(self.fps)))
                }
                input.markAsFinished()
                writer.endSession(atSourceTime: end)
                let frames = self.frames
                let size = self.size
                let url = self.outputURL
                let err = self.stoppedError
                writer.finishWriting {
                    let ok = writer.status == .completed
                    cont.resume(returning: Result(url: url, firstFrameHostTime: first.seconds,
                                                  duration: CMTimeSubtract(end, first).seconds, size: size,
                                                  frameCount: frames,
                                                  error: ok ? err : (writer.error?.localizedDescription ?? "書き込みに失敗")))
                }
            }
        }
    }

    public static func hostTimeNow() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }
}
