import Foundation
import AVFoundation
import CoreGraphics
import CoreText

/// 録画権限なしでレンダリング・出力を試験するための、合成動画と合成イベントを作る。
/// 画面には架空のボタン（ラベル付き）を描き、イベントはそのボタンと四隅をクリックする。
public enum SampleProjectGenerator {

    public struct FakeButton: Sendable {
        public var title: String
        public var role: String
        public var rect: NormalizedRect
    }

    public static let buttons: [FakeButton] = [
        FakeButton(title: "実行", role: "AXButton", rect: NormalizedRect(x: 0.05, y: 0.12, width: 0.10, height: 0.06)),
        FakeButton(title: "ファイル", role: "AXMenuBarItem", rect: NormalizedRect(x: 0.20, y: 0.02, width: 0.09, height: 0.045)),
        FakeButton(title: "Save <as> *.ipynb", role: "AXButton", rect: NormalizedRect(x: 0.55, y: 0.45, width: 0.22, height: 0.07)),
        FakeButton(title: "コード", role: "AXLink", rect: NormalizedRect(x: 0.40, y: 0.80, width: 0.12, height: 0.06)),
        FakeButton(title: "コードセル", role: "AXTextArea", rect: NormalizedRect(x: 0.05, y: 0.40, width: 0.33, height: 0.07)),
    ]

    /// 合成動画を書き出す（BGRA→H.264 .mov、30fps）
    public static func writeVideo(to url: URL, size: PixelSize, duration: Double, fps: Int = 30) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw LectureError.writerFailed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        let frameCount = Int((duration * Double(fps)).rounded())
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw LectureError.writerFailed("pool") }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            guard let pb = pbOut else { throw LectureError.writerFailed("pixel buffer") }
            drawFrame(into: pb, index: i, fps: fps)
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            if !adaptor.append(pb, withPresentationTime: pts) {
                throw LectureError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 600))
        await writer.finishWriting()
        if writer.status != .completed {
            throw LectureError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
    }

    static func drawFrame(into pb: CVPixelBuffer, index: Int, fps: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        let W = CGFloat(w), H = CGFloat(h)
        func rect(_ r: NormalizedRect) -> CGRect {
            CGRect(x: CGFloat(r.x) * W, y: CGFloat(1 - r.y - r.height) * H, width: CGFloat(r.width) * W, height: CGFloat(r.height) * H)
        }
        // 背景（明るい灰色）＋格子
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setStrokeColor(CGColor(srgbRed: 0.80, green: 0.82, blue: 0.86, alpha: 1))
        ctx.setLineWidth(1)
        for gx in stride(from: 0, through: W, by: W / 16) { ctx.move(to: CGPoint(x: gx, y: 0)); ctx.addLine(to: CGPoint(x: gx, y: H)) }
        for gy in stride(from: 0, through: H, by: H / 9) { ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: W, y: gy)) }
        ctx.strokePath()
        // メニューバー風の帯
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.87, blue: 0.90, alpha: 1))
        ctx.fill(CGRect(x: 0, y: H * 0.935, width: W, height: H * 0.065))
        // 進行バー（フレームごとに変化させ、時間経過を目視できるように）
        let t = Double(index) / Double(fps)
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.7, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: H * 0.30, width: W * CGFloat((t.truncatingRemainder(dividingBy: 10)) / 10), height: H * 0.015))
        // ボタン
        for b in buttons {
            let r = rect(b.rect)
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 1.0, alpha: 1))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(srgbRed: 0.45, green: 0.50, blue: 0.60, alpha: 1))
            ctx.setLineWidth(max(1, H / 540))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.strokePath()
            drawText(b.title, center: CGPoint(x: r.midX, y: r.midY), size: r.height * 0.42, ctx: ctx)
        }
        drawText(String(format: "t = %.2f s", t), center: CGPoint(x: W * 0.85, y: H * 0.2), size: H * 0.035, ctx: ctx)
    }

    static func drawText(_ s: String, center: CGPoint, size: CGFloat, ctx: CGContext) {
        let font = CTFontCreateWithName("HiraginoSans-W3" as CFString, size, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                      kCTForegroundColorAttributeName: CGColor(srgbRed: 0.1, green: 0.12, blue: 0.16, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!)
        let b = CTLineGetBoundsWithOptions(line, [])
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: center.x - b.width / 2, y: center.y - b.height / 2 - b.minY)
        CTLineDraw(line, ctx)
    }

    /// 合成イベント：ボタン・四隅・名前なし要素・右クリック・ダブルクリック・連続クリックを含む
    public static func makeEvents(duration: Double) -> [ClickEvent] {
        func ev(_ id: Int, _ t: Double, _ type: InputEventType, _ x: Double, _ y: Double, button: FakeButton? = nil) -> ClickEvent {
            var e = ClickEvent(id: String(format: "event-%03d", id), timeSeconds: t, type: type, xNormalized: x, yNormalized: y,
                               appName: "SampleApp")
            if let b = button {
                e.apply(UIElementInfo(role: b.role, title: b.title, frameNormalized: b.rect))
            }
            return e
        }
        let b = buttons
        let s = duration / 12.0   // 12秒基準で時刻を伸縮
        return [
            ev(1, 1.0 * s, .leftClick, b[0].rect.midX, b[0].rect.midY, button: b[0]),
            ev(2, 2.6 * s, .leftClick, b[1].rect.midX, b[1].rect.midY, button: b[1]),
            ev(3, 4.2 * s, .rightClick, b[2].rect.midX, b[2].rect.midY, button: b[2]),
            // 連続クリック（近接）：カメラは揺れずにまとめられるべき
            ev(4, 4.6 * s, .leftClick, b[2].rect.midX + 0.01, b[2].rect.midY, button: b[2]),
            // 四隅（名前なし → フォールバック文言）
            ev(5, 6.0 * s, .leftClick, 0.01, 0.01),
            ev(6, 7.0 * s, .doubleClick, 0.99, 0.01),
            ev(7, 8.0 * s, .leftClick, 0.01, 0.99),
            ev(8, 9.0 * s, .leftClick, 0.99, 0.99),
            ev(9, 10.4 * s, .leftClick, b[3].rect.midX, b[3].rect.midY, button: b[3]),
        ] + [typingEvent(id: 10, start: 10.9 * s, duration: 0.9 * s, field: b[4])]
    }

    /// 合成の文字入力区間：入力欄の左端から右へキャレットが進む
    static func typingEvent(id: Int, start: Double, duration: Double, field: FakeButton) -> ClickEvent {
        let y = field.rect.midY
        let x0 = field.rect.x + 0.01
        let follow = stride(from: 0.4, through: duration, by: 0.4).map { dt in
            CursorSample(t: start + dt, x: x0 + 0.3 * dt / max(duration, 0.01), y: y)
        }
        var e = ClickEvent(id: String(format: "event-%03d", id), timeSeconds: start, type: .typing,
                           xNormalized: x0, yNormalized: y, appName: "SampleApp",
                           durationSeconds: duration, followPoints: follow)
        e.apply(UIElementInfo(role: field.role, title: field.title, frameNormalized: field.rect))
        return e
    }

    public static func makeCursorSamples(events: [ClickEvent], duration: Double, rate: Double = 30) -> [CursorSample] {
        var keys: [(Double, Double, Double)] = [(0, 0.5, 0.5)]
        keys += events.map { ($0.timeSeconds, $0.xNormalized, $0.yNormalized) }
        keys.append((duration, keys.last!.1, keys.last!.2))
        var out: [CursorSample] = []
        var t = 0.0
        var k = 0
        while t <= duration {
            while k + 1 < keys.count - 1 && keys[k + 1].0 <= t { k += 1 }
            let a = keys[k], b = keys[min(k + 1, keys.count - 1)]
            let span = b.0 - a.0
            // クリックの0.5秒前には目的地に着くように動かす
            let moveEnd = max(a.0, b.0 - 0.5 * min(1, span))
            let u = moveEnd > a.0 ? Easing.easeInOut((t - a.0) / (moveEnd - a.0)) : 1
            out.append(CursorSample(t: t, x: a.1 + (b.1 - a.1) * u, y: a.2 + (b.2 - a.2) * u))
            t += 1 / rate
        }
        return out
    }

    /// サンプルプロジェクト一式を作る。
    @discardableResult
    public static func makeProject(in directory: URL, name: String = "SampleTutorial",
                                   size: PixelSize = PixelSize(width: 1440, height: 900),
                                   duration: Double = 12) async throws -> ProjectBundle {
        let bundle = try ProjectBundle.createUnique(in: directory, baseName: name)
        try await writeVideo(to: bundle.sourceVideoURL, size: size, duration: duration)
        let events = makeEvents(duration: duration)
        let log = EventLog(captureSize: size,
                           display: DisplayInfo(displayID: 0, frameX: 0, frameY: 0,
                                                widthPoints: Double(size.width), heightPoints: Double(size.height), scale: 1),
                           durationSeconds: duration,
                           permissions: CapturePermissions(screenRecording: true, accessibility: true, clickMonitoring: true),
                           events: events,
                           cursorSamples: makeCursorSamples(events: events, duration: duration))
        try bundle.saveEvents(log)
        try bundle.saveEdits(ProjectEdits.makeDefault(title: "サンプル：基本操作", events: events))
        return bundle
    }
}
