import Testing
import Foundation
import CoreGraphics
@testable import LectureCaptureCore

@Suite("文字入力の位置へのズーム")
struct TypingTests {

    func typing(_ id: String, _ t: Double, _ d: Double, _ x: Double, _ y: Double,
                follow: [CursorSample] = [], title: String? = nil, role: String? = "AXTextArea") -> ClickEvent {
        ClickEvent(id: id, timeSeconds: t, type: .typing, xNormalized: x, yNormalized: y,
                   uiRole: role, uiTitle: title, durationSeconds: d, followPoints: follow.isEmpty ? nil : follow)
    }

    func timeline(_ events: [ClickEvent], configure: (inout ProjectEdits) -> Void = { _ in }) -> RenderTimeline {
        let log = EventLog(captureSize: PixelSize(width: 1920, height: 1080), durationSeconds: 20, events: events, cursorSamples: [])
        var edits = ProjectEdits.makeDefault(title: "T", events: events)
        configure(&edits)
        return RenderTimeline(eventLog: log, edits: edits)
    }

    @Test func captions() {
        #expect(CaptionGenerator.caption(type: .typing, info: UIElementInfo(role: "AXTextField", title: "検索")) == "「検索」入力欄に入力")
        #expect(CaptionGenerator.caption(type: .typing, info: UIElementInfo(role: "AXTextArea")) == "入力欄に入力")
        #expect(CaptionGenerator.caption(type: .typing, info: nil) == "ここに入力")
        #expect(CaptionGenerator.caption(type: .typing, info: UIElementInfo(role: "AXGroup", title: "セル")) == "「セル」に入力")
        // パスワード欄は名前を出さない
        #expect(CaptionGenerator.caption(type: .typing, info: UIElementInfo(role: "AXTextField", subrole: "AXSecureTextField", title: "PW")) == "入力欄に入力")
        #expect(CaptionGenerator.sentence(fromCaption: "入力欄に入力") == "入力欄に入力します。")
    }

    @Test func zoomHeldDuringWholeTypingSegment() {
        let tl = timeline([typing("t1", 3, 6, 0.4, 0.6)])
        var t = 3.0
        while t <= 9.0 {
            let c = tl.state(at: t).camera
            #expect(abs(c.scale - 1.6) < 1e-6, "t=\(t)")
            t += 0.25
        }
        #expect(tl.state(at: 14).camera == .identity)
    }

    @Test func noRippleButCaptionForWholeSegment() {
        let tl = timeline([typing("t1", 3, 6, 0.4, 0.6, title: "コード")])
        #expect(tl.state(at: 3.1).ripples.isEmpty)
        #expect(!tl.state(at: 3.05).cursorPressed)
        #expect(tl.state(at: 3.1).caption == "「コード」入力欄に入力")
        #expect(tl.state(at: 8.5).caption == "「コード」入力欄に入力")   // 4秒を超えても入力中は表示
    }

    @Test func followsCaretWhenItLeavesViewport() {
        // 左から右へ長い行を入力：キャレットが表示範囲外へ出たらパンする
        let follow = stride(from: 0.5, through: 6.0, by: 0.5).map { CursorSample(t: 3 + $0, x: 0.1 + 0.8 * $0 / 6, y: 0.5) }
        let tl = timeline([typing("t1", 3, 6, 0.1, 0.5, follow: follow)])
        let early = tl.state(at: 3.0).camera
        let late = tl.state(at: 9.0).camera
        #expect(late.cx > early.cx + 0.2)
        #expect(late.contains(x: 0.9, y: 0.5, margin: 0))
        // 小さな移動ではカメラを動かさない（揺れ防止）
        let small = (1...10).map { CursorSample(t: 3 + Double($0) * 0.4, x: 0.5 + Double($0) * 0.005, y: 0.5) }
        let tl2 = timeline([typing("t2", 3, 4, 0.5, 0.5, follow: small)])
        #expect(tl2.state(at: 3.0).camera == tl2.state(at: 7.0).camera)
    }

    @Test func viewportStaysInsideAtEdges() {
        let follow = [CursorSample(t: 4, x: 0.999, y: 0.999), CursorSample(t: 5, x: 0.0, y: 0.0)]
        let tl = timeline([typing("t1", 3, 3, 0.98, 0.02, follow: follow)]) { $0.steps[0].zoom = 2.5 }
        var t = 0.0
        while t < 10 {
            let v = tl.state(at: t).camera.viewport
            #expect(v.x >= -1e-9 && v.y >= -1e-9 && v.x + v.width <= 1 + 1e-9 && v.y + v.height <= 1 + 1e-9)
            t += 1.0 / 30
        }
    }

    @Test func typingZoomToggleAndPerStepDisable() {
        let ev = [typing("t1", 3, 4, 0.3, 0.3)]
        let off = timeline(ev) { $0.settings.typingZoomEnabled = false }
        #expect(off.state(at: 5).camera == .identity)
        #expect(off.state(at: 5).caption != nil)   // 字幕は残る
        let disabled = timeline(ev) { $0.steps[0].enabled = false }
        #expect(disabled.state(at: 5).camera == .identity)
        #expect(disabled.state(at: 5).caption == nil)
    }

    @Test func clickThenTypingDoesNotZoomOutInBetween() {
        let click = ClickEvent(id: "c1", timeSeconds: 2, type: .leftClick, xNormalized: 0.3, yNormalized: 0.4)
        let tl = timeline([click, typing("t1", 2.8, 3, 0.31, 0.4)])
        var t = 2.0
        while t <= 5.8 { #expect(tl.state(at: t).camera.scale > 1.5, "t=\(t)"); t += 0.1 }
    }

    @Test func eventLogBuilderConvertsTypingSegments() {
        let sync = TimeSync(firstFrameHostTime: 100)
        let raw = [
            InputMonitor.RawClick(hostTime: 102, type: .typing, normalized: CGPoint(x: 0.2, y: 0.3), endHostTime: 105,
                                  follow: [.init(hostTime: 103, normalized: CGPoint(x: 0.4, y: 0.3)),
                                           .init(hostTime: 110, normalized: CGPoint(x: 0.9, y: 0.3))]),   // 区間外→除外
            InputMonitor.RawClick(hostTime: 106, type: .typing, normalized: CGPoint(x: 0.5, y: 0.5), endHostTime: 107,
                                  discarded: true),                                                     // パスワード欄など
        ]
        let log = EventLogBuilder.build(clicks: raw, cursor: [], timeSync: sync, duration: 20,
                                        captureSize: PixelSize(width: 100, height: 100), display: nil, permissions: nil)
        #expect(log.events.count == 1)
        let e = log.events[0]
        #expect(e.type == .typing)
        #expect(abs(e.timeSeconds - 2) < 1e-9 && abs((e.durationSeconds ?? 0) - 3) < 1e-9)
        #expect(e.followPoints?.count == 1)
        #expect(abs((e.followPoints?.first?.t ?? 0) - 3) < 1e-9)
    }

    @Test func typingJSONContainsNoKeyContent() throws {
        let e = typing("t1", 1, 2, 0.1, 0.1, follow: [CursorSample(t: 1.5, x: 0.2, y: 0.1)], title: "検索")
        let json = String(data: try JSONEncoder().encode(e), encoding: .utf8)!.lowercased()
        for forbidden in ["keycode", "characters", "\"value\"", "text\"", "keys", "password"] {
            #expect(!json.contains(forbidden), "\(forbidden)")
        }
        // 保存される項目は時刻・長さ・位置・表示名だけ
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as! [String: Any]
        #expect(Set(obj.keys).isSubset(of: ["id", "timeSeconds", "type", "xNormalized", "yNormalized", "uiRole", "uiTitle",
                                             "durationSeconds", "followPoints"]))
    }

    @Test func caretRectPlausibility() {
        let field = CGRect(x: 100, y: 200, width: 600, height: 300)
        // 入力欄内のキャレット（幅0〜1・行の高さ）は採用
        #expect(AXInspector.plausible(CGRect(x: 350, y: 260, width: 0, height: 18), in: field))
        #expect(AXInspector.plausible(CGRect(x: 350, y: 260, width: 1, height: 18), in: nil))
        // ゼロ矩形・高さ0・巨大・入力欄から大きく外れた矩形は不採用（中心やゴミ値にズームしない）
        #expect(!AXInspector.plausible(.zero, in: field))
        #expect(!AXInspector.plausible(CGRect(x: 350, y: 260, width: 5, height: 0), in: field))
        #expect(!AXInspector.plausible(CGRect(x: 0, y: 0, width: 1500, height: 900), in: field))
        #expect(!AXInspector.plausible(CGRect(x: 1500, y: 900, width: 1, height: 18), in: field))
    }

    @Test func positionSourceIsRecorded() {
        var raw = InputMonitor.RawClick(hostTime: 11, type: .typing, normalized: CGPoint(x: 0.45, y: 0.42), endHostTime: 12)
        raw.positionSource = .textMarker
        let log = EventLogBuilder.build(clicks: [raw], cursor: [], timeSync: TimeSync(firstFrameHostTime: 10), duration: 5,
                                        captureSize: PixelSize(width: 100, height: 100), display: nil, permissions: nil)
        #expect(log.events[0].positionSource == .textMarker)
        // ズームの中心は記録した入力位置（入力欄の中心ではない）
        let edits = ProjectEdits.makeDefault(title: "T", events: log.events)
        let cam = RenderTimeline(eventLog: log, edits: edits).state(at: 1.5).camera
        #expect(abs(cam.cx - 0.45) < 1e-6 && abs(cam.cy - 0.42) < 1e-6)
        #expect(CaretSource.click.isCaret == false && CaretSource.caret.isCaret)
    }
}
