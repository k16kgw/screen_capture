import Foundation
import CoreGraphics

/// 録画範囲（ディスプレイ全体、またはウィンドウの範囲）。
///
/// ウィンドウ録画は「そのウィンドウの範囲をディスプレイから切り出す」方式。
/// 範囲内に表示されるメニュー・ポップアップも映る（講義の操作説明向け）。範囲は録画開始時の位置で固定。
/// `info` を録画範囲そのものとして CoordinateMapper に渡すため、正規化座標は範囲の左上が原点になる。
public struct CaptureRegion: Sendable, Equatable {
    /// SCStreamConfiguration.sourceRect（ディスプレイ左上原点、point）。nil = ディスプレイ全体
    public var sourceRect: CGRect?
    /// 録画範囲（Cocoaグローバル座標・point・倍率）。座標変換の基準
    public var info: DisplayInfo
    /// 録画するピクセルサイズ（偶数）
    public var pixelSize: PixelSize

    /// ディスプレイ全体
    public static func display(_ d: DisplayInfo) -> CaptureRegion {
        CaptureRegion(sourceRect: nil, info: d,
                      pixelSize: evenSize(width: d.widthPoints * d.scale, height: d.heightPoints * d.scale))
    }

    /// ウィンドウの範囲。
    /// - Parameters:
    ///   - windowFrameCG: ウィンドウの枠（CGグローバル座標、左上原点、point。SCWindow.frame）
    ///   - display: ウィンドウが主に表示されているディスプレイ
    ///   - primaryDisplayHeight: 主ディスプレイの高さ（Cocoa↔CG変換用）
    /// - Returns: ディスプレイと重ならない場合は nil
    public static func window(frameCG windowFrameCG: CGRect, display: DisplayInfo, primaryDisplayHeight: Double) -> CaptureRegion? {
        // ディスプレイのCGグローバル座標での枠
        let displayCG = CGRect(x: display.frameX,
                               y: primaryDisplayHeight - (display.frameY + display.heightPoints),
                               width: display.widthPoints, height: display.heightPoints)
        // ディスプレイからはみ出した部分は切り捨て、ピクセル境界に合わせる
        var r = windowFrameCG.intersection(displayCG)
        guard !r.isNull, r.width >= 16, r.height >= 16 else { return nil }
        r = r.integral.intersection(displayCG)
        let source = CGRect(x: r.minX - displayCG.minX, y: r.minY - displayCG.minY, width: r.width, height: r.height)
        let info = DisplayInfo(displayID: display.displayID,
                               frameX: Double(r.minX),
                               frameY: primaryDisplayHeight - Double(r.maxY),
                               widthPoints: Double(r.width), heightPoints: Double(r.height),
                               scale: display.scale)
        return CaptureRegion(sourceRect: source, info: info,
                             pixelSize: evenSize(width: Double(r.width) * display.scale, height: Double(r.height) * display.scale))
    }

    /// ウィンドウの中心を含むディスプレイ（なければ最も重なりが大きいもの）
    public static func displayContaining(windowFrameCG: CGRect, displays: [DisplayInfo], primaryDisplayHeight: Double) -> DisplayInfo? {
        func cg(_ d: DisplayInfo) -> CGRect {
            CGRect(x: d.frameX, y: primaryDisplayHeight - (d.frameY + d.heightPoints), width: d.widthPoints, height: d.heightPoints)
        }
        let center = CGPoint(x: windowFrameCG.midX, y: windowFrameCG.midY)
        if let d = displays.first(where: { cg($0).contains(center) }) { return d }
        return displays.max { a, b in
            let ia = cg(a).intersection(windowFrameCG), ib = cg(b).intersection(windowFrameCG)
            return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }
    }

    static func evenSize(width: Double, height: Double) -> PixelSize {
        PixelSize(width: max(2, Int(width.rounded()) / 2 * 2), height: max(2, Int(height.rounded()) / 2 * 2))
    }
}

/// events.json に保存する録画対象の種類（ウィンドウのタイトルは文書名などを含み得るため保存しない）
public struct CaptureTargetInfo: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case display, window }
    public var kind: Kind
    public var appName: String?

    public init(kind: Kind, appName: String? = nil) {
        self.kind = kind
        self.appName = appName
    }
}
