import Testing
import Foundation
import CoreGraphics
@testable import LectureCaptureCore

@Suite("ウィンドウ録画の範囲")
struct WindowCaptureTests {
    // 主ディスプレイ 1512×982pt @2x、右に外部 1920×1080pt @1x（Cocoa y=-98）
    let primary = DisplayInfo(displayID: 1, frameX: 0, frameY: 0, widthPoints: 1512, heightPoints: 982, scale: 2)
    let external = DisplayInfo(displayID: 2, frameX: 1512, frameY: -98, widthPoints: 1920, heightPoints: 1080, scale: 1)
    let ph = 982.0

    @Test func windowOnPrimaryDisplay() throws {
        // CG座標（左上原点）で (100, 50) から 800×600 のウィンドウ
        let r = try #require(CaptureRegion.window(frameCG: CGRect(x: 100, y: 50, width: 800, height: 600), display: primary, primaryDisplayHeight: ph))
        #expect(r.sourceRect == CGRect(x: 100, y: 50, width: 800, height: 600))
        #expect(r.pixelSize == PixelSize(width: 1600, height: 1200))   // Retina 2倍
        // Cocoa座標（左下原点）での範囲
        #expect(r.info.frameX == 100 && r.info.frameY == 982 - 650)
        #expect(r.info.widthPoints == 800 && r.info.heightPoints == 600 && r.info.scale == 2)
    }

    @Test func clicksAreNormalizedToWindowAndOutsideIgnored() throws {
        let r = try #require(CaptureRegion.window(frameCG: CGRect(x: 100, y: 50, width: 800, height: 600), display: primary, primaryDisplayHeight: ph))
        let m = CoordinateMapper(display: r.info, primaryDisplayHeight: ph)
        // ウィンドウ左上（CG: 100,50 → Cocoa: 100, 932）が (0,0)、右下が (1,1)
        #expect(m.normalized(fromCocoa: CGPoint(x: 100, y: 932)) == CGPoint(x: 0, y: 0))
        #expect(m.normalized(fromCocoa: CGPoint(x: 900, y: 332)) == CGPoint(x: 1, y: 1))
        #expect(m.normalized(fromCocoa: CGPoint(x: 500, y: 632)) == CGPoint(x: 0.5, y: 0.5))
        // ウィンドウ外（同じディスプレイ上でも）は無視
        #expect(m.normalized(fromCocoa: CGPoint(x: 50, y: 500)) == nil)
        #expect(m.normalized(fromCocoa: CGPoint(x: 1000, y: 500)) == nil)
        // AXの要素枠（CG座標）もウィンドウ基準に変換
        let f = try #require(m.normalizedRect(fromCGGlobal: CGRect(x: 180, y: 110, width: 80, height: 30)))
        #expect(abs(f.x - 0.1) < 1e-9 && abs(f.y - 0.1) < 1e-9 && abs(f.width - 0.1) < 1e-9 && abs(f.height - 0.05) < 1e-9)
    }

    @Test func windowOnExternalDisplay() throws {
        // 外部ディスプレイのCG座標上端は 982 - (-98 + 1080) = 0、左端は 1512
        let frame = CGRect(x: 1612, y: 100, width: 1000, height: 700)
        let d = try #require(CaptureRegion.displayContaining(windowFrameCG: frame, displays: [primary, external], primaryDisplayHeight: ph))
        #expect(d.displayID == 2)
        let r = try #require(CaptureRegion.window(frameCG: frame, display: d, primaryDisplayHeight: ph))
        #expect(r.sourceRect == CGRect(x: 100, y: 100, width: 1000, height: 700))   // ディスプレイ左上基準
        #expect(r.pixelSize == PixelSize(width: 1000, height: 700))
        let m = CoordinateMapper(display: r.info, primaryDisplayHeight: ph)
        // CG (1612,100) → Cocoa (1612, 882) がウィンドウ左上
        #expect(m.normalized(fromCocoa: CGPoint(x: 1612, y: 882)) == CGPoint(x: 0, y: 0))
    }

    @Test func windowPartlyOffscreenIsClipped() throws {
        let r = try #require(CaptureRegion.window(frameCG: CGRect(x: -200, y: 700, width: 600, height: 500), display: primary, primaryDisplayHeight: ph))
        #expect(r.sourceRect == CGRect(x: 0, y: 700, width: 400, height: 282))
        #expect(r.pixelSize.width % 2 == 0 && r.pixelSize.height % 2 == 0)
        // 完全に画面外なら nil
        #expect(CaptureRegion.window(frameCG: CGRect(x: 3000, y: 0, width: 300, height: 300), display: primary, primaryDisplayHeight: ph) == nil)
    }

    @Test func fractionalFramesAndOddPixels() throws {
        let r = try #require(CaptureRegion.window(frameCG: CGRect(x: 1522.4, y: 20.6, width: 301.3, height: 200.2), display: external, primaryDisplayHeight: ph))
        let s = try #require(r.sourceRect)
        #expect(s.origin.x == s.origin.x.rounded() && s.size.width == s.size.width.rounded())
        #expect(r.pixelSize.width % 2 == 0 && r.pixelSize.height % 2 == 0)
    }

    @Test func fullDisplayRegion() {
        let r = CaptureRegion.display(primary)
        #expect(r.sourceRect == nil && r.info == primary && r.pixelSize == PixelSize(width: 3024, height: 1964))
    }

    @Test func captureTargetStoredWithoutWindowTitle() throws {
        var log = EventLog(captureSize: PixelSize(width: 10, height: 10), durationSeconds: 1, events: [], cursorSamples: [])
        log.captureTarget = CaptureTargetInfo(kind: .window, appName: "Google Chrome")
        let json = String(data: try JSONEncoder().encode(log), encoding: .utf8)!
        #expect(json.contains("\"window\"") && !json.contains("title\""))
        #expect(try JSONDecoder().decode(EventLog.self, from: Data(json.utf8)) == log)
    }
}
