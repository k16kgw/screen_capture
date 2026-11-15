import Foundation
import CoreImage
import CoreVideo
import CoreGraphics

/// 1フレームの合成（ズーム＋演出）。プレビューとMP4書き出しで同じ実装を使う。
public final class FrameRenderer: @unchecked Sendable {
    public let timeline: RenderTimeline
    public let outputSize: PixelSize
    /// 合成の時刻 → 元動画の時刻 のずれ（トリミング開始位置）
    public let timeOffset: Double
    private let ciContext: CIContext
    private let painter = OverlayPainter()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(timeline: RenderTimeline, outputSize: PixelSize, timeOffset: Double = 0) {
        self.timeline = timeline
        self.outputSize = outputSize
        self.timeOffset = timeOffset
        self.ciContext = CIContext(options: [.cacheIntermediates: false])
    }

    /// source（任意サイズ、BGRA）を合成時刻tの状態で destination（outputSize、BGRA）に描く。
    public func render(source: CVPixelBuffer, time t: Double, into destination: CVPixelBuffer) {
        let state = timeline.state(at: t + timeOffset)
        render(source: CIImage(cvPixelBuffer: source), state: state, into: destination)
    }

    public func render(source image: CIImage, state: FrameState, into destination: CVPixelBuffer) {
        let outW = CGFloat(CVPixelBufferGetWidth(destination))
        let outH = CGFloat(CVPixelBufferGetHeight(destination))
        let ext = image.extent
        let v = state.camera.viewport
        // CIImageは左下原点
        let crop = CGRect(x: ext.minX + CGFloat(v.x) * ext.width,
                          y: ext.minY + CGFloat(1 - v.y - v.height) * ext.height,
                          width: CGFloat(v.width) * ext.width,
                          height: CGFloat(v.height) * ext.height)
        let sx = outW / crop.width, sy = outH / crop.height
        let transformed = image
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy)))
            .cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
        ciContext.render(transformed, to: destination, bounds: CGRect(x: 0, y: 0, width: outW, height: outH), colorSpace: colorSpace)

        CVPixelBufferLockBaseAddress(destination, [])
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        guard let base = CVPixelBufferGetBaseAddress(destination),
              let ctx = CGContext(data: base, width: Int(outW), height: Int(outH), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(destination), space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        // CVPixelBufferのメモリは上端から並ぶが、CGContextは下端を原点とするため、そのまま左下原点として扱える
        painter.paint(state, in: ctx, size: CGSize(width: outW, height: outH))
    }

    /// 静止画用：CGImage全体に演出を描画したCGImageを返す（テスト・サムネイル用）
    public func renderImage(source: CGImage, time t: Double) -> CGImage? {
        guard let buffer = PixelBufferUtil.make(width: outputSize.width, height: outputSize.height) else { return nil }
        render(source: CIImage(cgImage: source), state: timeline.state(at: t), into: buffer)
        return PixelBufferUtil.cgImage(from: buffer)
    }
}

public enum PixelBufferUtil {
    public static func make(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        return pb
    }

    public static func cgImage(from pb: CVPixelBuffer) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pb)
        return CIContext().createCGImage(ci, from: ci.extent)
    }

    /// BGRAバッファの画素 (x, y: 左上原点) を RGBA の 0-255 で返す
    public static func pixel(_ pb: CVPixelBuffer, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(pb)
        let p = base + y * row + x * 4
        return (Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3]))
    }
}
