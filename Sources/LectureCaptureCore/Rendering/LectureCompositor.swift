import Foundation
import AVFoundation
import CoreVideo

/// FrameRenderer を保持する合成命令。
public final class LectureCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    public let sourceTrackID: CMPersistentTrackID
    public let renderer: FrameRenderer

    public init(timeRange: CMTimeRange, sourceTrackID: CMPersistentTrackID, renderer: FrameRenderer) {
        self.timeRange = timeRange
        self.sourceTrackID = sourceTrackID
        self.requiredSourceTrackIDs = [NSNumber(value: sourceTrackID)]
        self.renderer = renderer
    }
}

/// AVPlayerのプレビューとAVAssetReaderによる書き出しの両方で使うカスタム合成器。
/// これにより「プレビューで見える演出 = MP4に焼き込まれる演出」を保証する。
public final class LectureCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "LectureCompositor.render")
    private var cancelled = false

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.cancelled {
                request.finishCancelledRequest()
                return
            }
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? LectureCompositionInstruction else {
                    request.finish(with: NSError(domain: "LectureCompositor", code: 1,
                                                 userInfo: [NSLocalizedDescriptionKey: "合成命令が不正です"]))
                    return
                }
                guard let src = request.sourceFrame(byTrackID: instruction.sourceTrackID),
                      let dst = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "LectureCompositor", code: 2,
                                                 userInfo: [NSLocalizedDescriptionKey: "フレームを取得できません"]))
                    return
                }
                instruction.renderer.render(source: src, time: request.compositionTime.seconds, into: dst)
                request.finish(withComposedVideoFrame: dst)
            }
        }
    }

    public func cancelAllPendingVideoCompositionRequests() {
        cancelled = true
        queue.async { [weak self] in self?.cancelled = false }
    }
}

public enum CompositionBuilder {
    public struct Built {
        /// 読み出す素材（トリミング時は範囲だけを並べた AVComposition）
        public var asset: AVAsset
        public var composition: AVVideoComposition
        public var renderer: FrameRenderer
        public var track: AVAssetTrack
        public var duration: CMTime
    }

    /// ソース動画とタイムラインから、プレビュー／書き出し共通のビデオコンポジションを作る。
    /// - Parameter applyTrim: true なら timeline.range の区間だけを 0 秒から並べる（書き出し用）。
    ///   false なら元動画全体（プレビュー用。再生範囲は AVPlayerItem 側で制限する）。
    public static func make(asset source: AVAsset, timeline: RenderTimeline, maxWidth: Int, maxHeight: Int, fps: Int,
                            applyTrim: Bool = false) async throws -> Built
    {
        guard let srcTrack = try await source.loadTracks(withMediaType: .video).first else {
            throw LectureError.noVideoTrack
        }
        let natural = try await srcTrack.load(.naturalSize)
        var asset: AVAsset = source
        var track: AVAssetTrack = srcTrack
        var duration = try await source.load(.duration)
        var offset = 0.0
        if applyTrim {
            let r = timeline.range
            let start = CMTime(seconds: r.lowerBound, preferredTimescale: 600)
            let end = CMTimeMinimum(CMTime(seconds: r.upperBound, preferredTimescale: 600), duration)
            let comp = AVMutableComposition()
            guard let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw LectureError.readerFailed("トリミング用のトラックを作れません")
            }
            try ct.insertTimeRange(CMTimeRange(start: start, end: end), of: srcTrack, at: .zero)
            ct.preferredTransform = try await srcTrack.load(.preferredTransform)
            asset = comp
            track = ct
            duration = CMTimeSubtract(end, start)
            offset = start.seconds
        }
        let srcSize = PixelSize(width: Int(natural.width.rounded()), height: Int(natural.height.rounded()))
        let outSize = OutputSizing.fit(source: srcSize, maxWidth: maxWidth, maxHeight: maxHeight)
        let renderer = FrameRenderer(timeline: timeline, outputSize: outSize, timeOffset: offset)
        let instruction = LectureCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration),
            sourceTrackID: track.trackID, renderer: renderer)
        let comp = AVMutableVideoComposition()
        comp.customVideoCompositorClass = LectureCompositor.self
        comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        comp.renderSize = CGSize(width: outSize.width, height: outSize.height)
        comp.instructions = [instruction]
        return Built(asset: asset, composition: comp, renderer: renderer, track: track, duration: duration)
    }
}

public enum LectureError: LocalizedError, Equatable {
    case noVideoTrack
    case cancelled
    case writerFailed(String)
    case readerFailed(String)
    case invalidProject(String)
    case imageGenerationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "動画トラックが見つかりません。"
        case .cancelled: return "キャンセルされました。"
        case .writerFailed(let s): return "動画の書き込みに失敗しました: \(s)"
        case .readerFailed(let s): return "元動画の読み込みに失敗しました: \(s)"
        case .invalidProject(let s): return "プロジェクトを読み込めません: \(s)"
        case .imageGenerationFailed(let s): return "静止画の生成に失敗しました: \(s)"
        }
    }
}
