import Foundation
import CoreGraphics

/// 座標系の変換。
///
/// - Cocoaグローバル座標: 主ディスプレイ左下が原点、y上向き、単位point（NSEvent.mouseLocation, NSScreen.frame）
/// - CGグローバル座標: 主ディスプレイ左上が原点、y下向き、単位point（AXUIElementCopyElementAtPosition, CGDisplayBounds）
/// - 正規化座標: 収録ディスプレイ左上が原点、[0,1]（保存形式）
/// - ピクセル座標: 収録フレームの画素（正規化 × captureSize）
public struct CoordinateMapper: Sendable, Equatable {
    public var display: DisplayInfo
    /// 主ディスプレイの高さ（Cocoa↔CG変換用、point）
    public var primaryDisplayHeight: Double

    public init(display: DisplayInfo, primaryDisplayHeight: Double) {
        self.display = display
        self.primaryDisplayHeight = primaryDisplayHeight
    }

    /// Cocoaグローバル座標 → 収録ディスプレイの正規化座標（範囲外なら nil）
    public func normalized(fromCocoa p: CGPoint, clampTolerance: Double = 0) -> CGPoint? {
        let nx = (Double(p.x) - display.frameX) / display.widthPoints
        let ny = (display.frameY + display.heightPoints - Double(p.y)) / display.heightPoints
        let lo = -clampTolerance, hi = 1 + clampTolerance
        guard nx >= lo, nx <= hi, ny >= lo, ny <= hi else { return nil }
        return CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
    }

    /// 正規化座標 → Cocoaグローバル座標
    public func cocoa(fromNormalized n: CGPoint) -> CGPoint {
        CGPoint(x: display.frameX + Double(n.x) * display.widthPoints,
                y: display.frameY + display.heightPoints - Double(n.y) * display.heightPoints)
    }

    /// Cocoaグローバル座標 → CGグローバル座標（Accessibility API用）
    public func cgGlobal(fromCocoa p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: primaryDisplayHeight - Double(p.y))
    }

    /// CGグローバル座標 → Cocoaグローバル座標
    public func cocoa(fromCGGlobal p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: primaryDisplayHeight - Double(p.y))
    }

    /// CGグローバル座標の矩形（AXPosition/AXSize）→ 正規化矩形（ディスプレイ内にクリップ）
    public func normalizedRect(fromCGGlobal r: CGRect) -> NormalizedRect? {
        // 収録ディスプレイのCGグローバル座標での原点
        let displayTopCG = primaryDisplayHeight - (display.frameY + display.heightPoints)
        let x0 = (Double(r.minX) - display.frameX) / display.widthPoints
        let y0 = (Double(r.minY) - displayTopCG) / display.heightPoints
        let x1 = (Double(r.maxX) - display.frameX) / display.widthPoints
        let y1 = (Double(r.maxY) - displayTopCG) / display.heightPoints
        let cx0 = max(0, min(1, x0)), cy0 = max(0, min(1, y0))
        let cx1 = max(0, min(1, x1)), cy1 = max(0, min(1, y1))
        guard cx1 > cx0, cy1 > cy0 else { return nil }
        return NormalizedRect(x: cx0, y: cy0, width: cx1 - cx0, height: cy1 - cy0)
    }

    /// 正規化座標 → 収録フレームのピクセル座標（左上原点）
    public static func pixel(fromNormalized n: CGPoint, size: PixelSize) -> CGPoint {
        CGPoint(x: Double(n.x) * Double(size.width), y: Double(n.y) * Double(size.height))
    }
}

/// 単調増加クロック（ホスト時刻）と動画時刻の対応。
/// 0秒 = 動画ファイル中の最初の実フレームの提示時刻。
public struct TimeSync: Sendable, Equatable {
    /// 最初の実フレームのホスト時刻（秒）
    public var firstFrameHostTime: Double

    public init(firstFrameHostTime: Double) {
        self.firstFrameHostTime = firstFrameHostTime
    }

    public func videoTime(fromHostTime t: Double) -> Double {
        t - firstFrameHostTime
    }
}

/// 出力サイズの計算（縦横比を保持し、最大枠に内接、偶数に丸める）
public enum OutputSizing {
    public static func fit(source: PixelSize, maxWidth: Int, maxHeight: Int) -> PixelSize {
        guard source.width > 0, source.height > 0 else { return PixelSize(width: maxWidth, height: maxHeight) }
        // 拡大はしない（元より大きくしても画質は上がらない）
        let s = min(1.0, min(Double(maxWidth) / Double(source.width), Double(maxHeight) / Double(source.height)))
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded(.down)) * 2) }
        return PixelSize(width: even(Double(source.width) * s), height: even(Double(source.height) * s))
    }
}
