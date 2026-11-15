import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// 講義ノート用の注釈付きPNGとMyST手順書（guide.md）を書き出す。
public enum GuideExporter {

    public struct Result: Sendable {
        public var markdownURL: URL
        public var imageURLs: [URL]
    }

    /// クリック直前のフレームを使う（クリック後に画面が変わる前の状態）
    public static let frameOffset = -0.1
    public static let maxImageWidth = 1600

    public static func export(source: URL, eventLog: EventLog, edits: ProjectEdits, to directory: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        let fm = FileManager.default
        let imagesDir = directory.appendingPathComponent("images", isDirectory: true)
        try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        // 以前の出力の step-*.png を消す（番号がずれた古い画像が残らないように）
        if let old = try? fm.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil) {
            for f in old where f.lastPathComponent.hasPrefix("step-") && f.pathExtension == "png" {
                try? fm.removeItem(at: f)
            }
        }

        // トリミング範囲外の操作は手順書にも含めない
        let range = edits.trimRange(duration: eventLog.durationSeconds)
        let steps = edits.resolvedSteps(events: eventLog.events, onlyEnabled: true)
            .filter { $0.edit.includeInGuide && range.contains($0.time) }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = .zero

        var mystSteps: [MySTWriter.Step] = []
        var urls: [URL] = []
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            let number = i + 1
            // クリックは操作直前、文字入力は入力後（入力した結果が見える）のフレーム
            let base = step.event.type == .typing ? step.event.endTimeSeconds + 0.3 : step.time + frameOffset
            let t = min(max(0, base), max(0, duration - 0.01))
            let frame: CGImage
            do {
                frame = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            } catch {
                throw LectureError.imageGenerationFailed("ステップ\(number): \(error.localizedDescription)")
            }
            guard let annotated = StepImageAnnotator.annotate(frame, step: step, number: number, maxWidth: maxImageWidth) else {
                throw LectureError.imageGenerationFailed("ステップ\(number)の描画に失敗")
            }
            let name = String(format: "step-%02d.png", number)
            let url = imagesDir.appendingPathComponent(name)
            try writePNG(annotated, to: url)
            urls.append(url)
            mystSteps.append(.init(number: number, caption: step.edit.caption, imageRelativePath: "images/\(name)"))
            progress?(Double(number) / Double(max(1, steps.count)))
        }

        // 手動字幕（手順書に含めるもの）を、時刻順に補足として差し込む
        var timed: [(time: Double, order: Int, item: MySTWriter.Item)] = []
        for (i, s) in mystSteps.enumerated() { timed.append((steps[i].time, 1, .step(s))) }
        for c in edits.sortedManualCaptions where c.enabled && c.includeInGuide && range.contains(c.start) {
            timed.append((c.start, 0, .note(c.text)))
        }
        timed.sort { ($0.time, $0.order) < ($1.time, $1.order) }
        let md = MySTWriter.document(title: edits.title, items: timed.map(\.item))
        let mdURL = directory.appendingPathComponent("guide.md")
        try md.write(to: mdURL, atomically: true, encoding: .utf8)
        progress?(1)
        return Result(markdownURL: mdURL, imageURLs: urls)
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LectureError.imageGenerationFailed("PNGを作成できません: \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LectureError.imageGenerationFailed("PNGを書き込めません: \(url.lastPathComponent)")
        }
    }
}

/// 静止画に丸囲み（または要素枠）・矢印・番号を描く。
public enum StepImageAnnotator {
    static let accent = CGColor(srgbRed: 0.90, green: 0.16, blue: 0.24, alpha: 1)

    public static func annotate(_ image: CGImage, step: ResolvedStep, number: Int, maxWidth: Int) -> CGImage? {
        let scale = min(1.0, Double(maxWidth) / Double(image.width))
        let w = Int((Double(image.width) * scale).rounded()), h = Int((Double(image.height) * scale).rounded())
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let W = CGFloat(w), H = CGFloat(h)
        let unit = max(W, H) / 1600
        // 左上原点の正規化 → CG座標
        func cg(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * W, y: CGFloat(1 - y) * H) }
        let click = cg(step.x, step.y)

        // 対象の強調：要素の枠が妥当な大きさなら角丸矩形、そうでなければ円
        let circleRadius: CGFloat = 34 * unit
        var highlightRect: CGRect? = nil
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(5 * unit)
        if let f = step.event.uiFrameNormalized, f.width * f.height < 0.08, f.width > 0.005, f.height > 0.005,
           step.x >= f.x - 0.01, step.x <= f.x + f.width + 0.01, step.y >= f.y - 0.01, step.y <= f.y + f.height + 0.01 {
            let pad = 6 * unit
            let r = CGRect(x: CGFloat(f.x) * W - pad, y: CGFloat(1 - f.y - f.height) * H - pad,
                           width: CGFloat(f.width) * W + pad * 2, height: CGFloat(f.height) * H + pad * 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8 * unit, cornerHeight: 8 * unit, transform: nil))
            ctx.strokePath()
            highlightRect = r
        } else {
            ctx.strokeEllipse(in: CGRect(x: click.x - circleRadius, y: click.y - circleRadius,
                                         width: circleRadius * 2, height: circleRadius * 2))
        }

        // 矢印：画像の中心方向から対象へ向ける（画像外にはみ出さない）
        var dx = W / 2 - click.x, dy = H / 2 - click.y
        let len = hypot(dx, dy)
        if len < 1 { dx = -1; dy = 1 } else { dx /= len; dy /= len }
        // 斜めに傾けて、文字の上に重なりにくくする
        let angle: CGFloat = 0.35
        let rdx = dx * cos(angle) - dy * sin(angle), rdy = dx * sin(angle) + dy * cos(angle)
        let arrowLen = 150 * unit
        // 矢印の先端は強調枠（円または矩形）の外側に置く
        var tipGap = circleRadius + 6 * unit
        if let r = highlightRect {
            let tx = abs(rdx) > 1e-6 ? (rdx > 0 ? (r.maxX - click.x) / rdx : (r.minX - click.x) / rdx) : .infinity
            let ty = abs(rdy) > 1e-6 ? (rdy > 0 ? (r.maxY - click.y) / rdy : (r.minY - click.y) / rdy) : .infinity
            tipGap = max(0, min(tx, ty)) + 8 * unit
        }
        let tip = CGPoint(x: click.x + rdx * tipGap, y: click.y + rdy * tipGap)
        var tail = CGPoint(x: tip.x + rdx * arrowLen, y: tip.y + rdy * arrowLen)
        let badgeR = 26 * unit
        tail.x = min(max(tail.x, badgeR * 2), W - badgeR * 2)
        tail.y = min(max(tail.y, badgeR * 2), H - badgeR * 2)

        ctx.setLineCap(.round)
        ctx.setLineWidth(6 * unit)
        ctx.move(to: tail)
        ctx.addLine(to: tip)
        ctx.strokePath()
        // 矢じり
        let ang = atan2(tip.y - tail.y, tip.x - tail.x)
        let headLen = 22 * unit, headW: CGFloat = 0.5
        let p1 = CGPoint(x: tip.x - headLen * cos(ang - headW), y: tip.y - headLen * sin(ang - headW))
        let p2 = CGPoint(x: tip.x - headLen * cos(ang + headW), y: tip.y - headLen * sin(ang + headW))
        ctx.setFillColor(accent)
        ctx.move(to: tip); ctx.addLine(to: p1); ctx.addLine(to: p2); ctx.closePath()
        ctx.fillPath()

        // 番号バッジ
        ctx.setShadow(offset: CGSize(width: 0, height: -2 * unit), blur: 4 * unit,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.fillEllipse(in: CGRect(x: tail.x - badgeR, y: tail.y - badgeR, width: badgeR * 2, height: badgeR * 2))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(3 * unit)
        ctx.strokeEllipse(in: CGRect(x: tail.x - badgeR, y: tail.y - badgeR, width: badgeR * 2, height: badgeR * 2))
        drawCenteredText("\(number)", at: tail, size: 30 * unit, in: ctx)

        return ctx.makeImage()
    }

    static func drawCenteredText(_ s: String, at c: CGPoint, size: CGFloat, in ctx: CGContext) {
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                      kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!)
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: c.x - b.midX, y: c.y - b.midY)
        CTLineDraw(line, ctx)
    }
}
