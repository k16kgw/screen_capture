import Foundation
import AVFoundation

/// 演出を焼き込んだ H.264 / MP4 を書き出す。
/// プレビューと同じ CompositionBuilder（= LectureCompositor + FrameRenderer）を通して読み出したフレームを、
/// AVAssetWriter でエンコードする。原動画は変更しない。
public enum VideoExporter {

    public struct Result: Sendable {
        public var url: URL
        public var outputSize: PixelSize
        public var duration: Double
        public var frameCount: Int
    }

    /// - Parameter progress: 0...1 の進捗（任意スレッドから呼ばれる）
    public static func export(source: URL, eventLog: EventLog, edits: ProjectEdits, to destination: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        let asset = AVURLAsset(url: source)
        let timeline = RenderTimeline(eventLog: eventLog, edits: edits)
        let built = try await CompositionBuilder.make(asset: asset, timeline: timeline,
                                                      maxWidth: edits.settings.maxOutputWidth,
                                                      maxHeight: edits.settings.maxOutputHeight,
                                                      fps: edits.settings.fps, applyTrim: true)
        let outSize = built.renderer.outputSize
        let total = built.duration.seconds

        let reader = try AVAssetReader(asset: built.asset)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [built.track],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = built.composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LectureError.readerFailed("出力を追加できません") }
        reader.add(output)

        // 一時ファイルへ書き、成功時のみ置き換える
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).mp4")
        try? fm.removeItem(at: tmp)

        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let pixels = Double(outSize.width * outSize.height)
        let bitrate = Int(max(2_000_000, min(16_000_000, pixels * Double(edits.settings.fps) * 0.13)))
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outSize.width,
            AVVideoHeightKey: outSize.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: edits.settings.fps,
                AVVideoMaxKeyFrameIntervalKey: edits.settings.fps * 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw LectureError.writerFailed("入力を追加できません") }
        writer.add(input)

        guard writer.startWriting() else {
            throw LectureError.writerFailed(writer.error?.localizedDescription ?? "開始できません")
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw LectureError.readerFailed(reader.error?.localizedDescription ?? "開始できません")
        }
        writer.startSession(atSourceTime: .zero)

        let box = PumpState()
        let io = IO(reader: reader, output: output, input: input)
        let queue = DispatchQueue(label: "VideoExporter.pump")
        let pumpResult: PumpOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<PumpOutcome, Never>) in
                io.input.requestMediaDataWhenReady(on: queue) {
                    let input = io.input, output = io.output, reader = io.reader
                    guard !box.finished else { return }
                    while input.isReadyForMoreMediaData {
                        if box.cancelled {
                            box.finished = true
                            cont.resume(returning: .cancelled)
                            return
                        }
                        guard let sb = output.copyNextSampleBuffer() else {
                            box.finished = true
                            cont.resume(returning: reader.status == .failed ? .readerFailed : .done)
                            return
                        }
                        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
                        if !input.append(sb) {
                            box.finished = true
                            cont.resume(returning: .writerFailed)
                            return
                        }
                        box.frames += 1
                        if total > 0 { progress?(min(1, pts.seconds / total)) }
                    }
                }
            }
        } onCancel: {
            box.cancelled = true
        }

        switch pumpResult {
        case .done:
            input.markAsFinished()
            writer.endSession(atSourceTime: built.duration)
            await writer.finishWriting()
            if writer.status != .completed {
                try? fm.removeItem(at: tmp)
                throw LectureError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
            }
        case .cancelled:
            reader.cancelReading()
            writer.cancelWriting()
            try? fm.removeItem(at: tmp)
            throw LectureError.cancelled
        case .readerFailed:
            writer.cancelWriting()
            try? fm.removeItem(at: tmp)
            throw LectureError.readerFailed(reader.error?.localizedDescription ?? "不明なエラー")
        case .writerFailed:
            reader.cancelReading()
            writer.cancelWriting()
            try? fm.removeItem(at: tmp)
            throw LectureError.writerFailed(writer.error?.localizedDescription ?? "不明なエラー")
        }

        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: destination)
        }
        progress?(1)
        return Result(url: destination, outputSize: outSize, duration: total, frameCount: box.frames)
    }

    /// AVFoundationのオブジェクトを専用キューで使うための入れ物（そのキュー以外からは触らない）
    private struct IO: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderVideoCompositionOutput
        let input: AVAssetWriterInput
    }

    private enum PumpOutcome { case done, cancelled, readerFailed, writerFailed }

    private final class PumpState: @unchecked Sendable {
        private let lock = NSLock()
        private var _cancelled = false
        var finished = false
        var frames = 0
        var cancelled: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _cancelled }
            set { lock.lock(); _cancelled = newValue; lock.unlock() }
        }
    }
}
