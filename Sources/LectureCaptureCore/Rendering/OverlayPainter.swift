import Foundation
import CoreGraphics
import CoreText

/// 字幕・カーソル・リップルなどをCGContextに描く（座標は左上原点で受け取り、内部で変換）。
public struct OverlayPainter: Sendable {
    public init() {}

    static let captionFontName = "HiraginoSans-W6" as CFString

    /// 出力フレームに演出を描画する。
    /// - Parameters:
    ///   - ctx: 左下原点（CoreGraphics標準）のコンテキスト
    ///   - size: 出力フレームのピクセルサイズ
    public func paint(_ state: FrameState, in ctx: CGContext, size: CGSize) {
        let unit = size.height / 1080.0
        let cam = state.camera

        for r in state.ripples {
            let p = cam.project(x: r.x, y: r.y)
            drawRipple(ctx: ctx, at: toCG(p, size), progress: r.progress, type: r.type, unit: unit, zoom: cam.scale)
        }
        if let c = state.cursor {
            let p = cam.project(x: c.x, y: c.y)
            if p.x >= -0.05 && p.x <= 1.05 && p.y >= -0.05 && p.y <= 1.05 {
                drawCursor(ctx: ctx, tip: toCG(p, size), pressed: state.cursorPressed, unit: unit, zoom: cam.scale)
            }
        }
        if let caption = state.caption {
            drawCaption(ctx: ctx, text: caption, size: size, atTop: state.captionAtTop, unit: unit)
        }
        for m in state.manualCaptions {
            drawCaption(ctx: ctx, text: m.text, size: size, atTop: m.atTop, unit: unit)
        }
    }

    /// 左上原点の正規化座標 → CG（左下原点）のピクセル座標
    func toCG(_ p: (x: Double, y: Double), _ size: CGSize) -> CGPoint {
        CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
    }

    func drawRipple(ctx: CGContext, at c: CGPoint, progress: Double, type: InputEventType, unit: CGFloat, zoom: Double) {
        let e = Easing.easeOut(progress)
        let base = unit * CGFloat(sqrt(zoom))
        let alpha = CGFloat(1 - progress) * 0.9
        let color: CGColor
        switch type {
        case .leftClick, .typing: color = CGColor(srgbRed: 0.18, green: 0.55, blue: 1.0, alpha: alpha)
        case .rightClick: color = CGColor(srgbRed: 1.0, green: 0.55, blue: 0.1, alpha: alpha)
        case .doubleClick: color = CGColor(srgbRed: 0.55, green: 0.35, blue: 1.0, alpha: alpha)
        }
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(5 * base)
        let radius = (14 + 46 * e) * base
        ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        if type == .doubleClick {
            let r2 = (8 + 28 * e) * base
            ctx.strokeEllipse(in: CGRect(x: c.x - r2, y: c.y - r2, width: r2 * 2, height: r2 * 2))
        }
        // 中心の淡い塗り
        ctx.setFillColor(color.copy(alpha: alpha * 0.25) ?? color)
        ctx.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    func drawCursor(ctx: CGContext, tip: CGPoint, pressed: Bool, unit: CGFloat, zoom: Double) {
        let s = unit * 1.6 * CGFloat(pow(zoom, 0.6))
        ctx.saveGState()
        // 強調ハロー
        let haloR = (pressed ? 20 : 26) * s
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.85, blue: 0.1, alpha: pressed ? 0.45 : 0.30))
        ctx.fillEllipse(in: CGRect(x: tip.x - haloR, y: tip.y - haloR, width: haloR * 2, height: haloR * 2))

        // 矢印ポインタ（独自形状。dx,dy は左上原点で右下方向が正）
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 18), (4.6, 13.8), (7.8, 20.6), (10.6, 19.4), (7.5, 12.8), (13.2, 12.8)]
        let path = CGMutablePath()
        for (i, p) in pts.enumerated() {
            let q = CGPoint(x: tip.x + p.0 * s, y: tip.y - p.1 * s)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * s), blur: 3 * s,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(1.3 * s)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    func drawCaption(ctx: CGContext, text: String, size: CGSize, atTop: Bool, unit: CGFloat) {
        let fontSize = max(14, 42 * unit)
        let font = CTFontCreateWithName(Self.captionFontName, fontSize, nil)
        let para: CTParagraphStyle = {
            var alignment = CTTextAlignment.center
            var spacing: CGFloat = fontSize * 0.25
            return withUnsafeMutablePointer(to: &alignment) { a in
                withUnsafeMutablePointer(to: &spacing) { sp in
                    let settings = [
                        CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: a),
                        CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: sp),
                    ]
                    return CTParagraphStyleCreate(settings, settings.count)
                }
            }
        }()
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            kCTParagraphStyleAttributeName: para,
        ]
        let attr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let maxTextWidth = size.width * 0.82
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: maxTextWidth, height: size.height * 0.4), nil)
        let textW = ceil(fit.width) + 2, textH = ceil(fit.height) + 2
        let padX = 30 * unit, padY = 16 * unit
        let margin = 48 * unit
        let band = CGRect(x: (size.width - textW) / 2 - padX,
                          y: atTop ? size.height - margin - textH - padY * 2 : margin,
                          width: textW + padX * 2, height: textH + padY * 2)
        ctx.saveGState()
        let bandPath = CGPath(roundedRect: band, cornerWidth: 14 * unit, cornerHeight: 14 * unit, transform: nil)
        ctx.addPath(bandPath)
        ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.05, blue: 0.08, alpha: 0.78))
        ctx.fillPath()
        let textRect = CGRect(x: band.minX + padX, y: band.minY + padY, width: textW, height: textH)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), CGPath(rect: textRect, transform: nil), nil)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}
