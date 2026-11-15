import Testing
import Foundation
import CoreGraphics
@testable import LectureCaptureCore

// MARK: - 座標変換

@Suite("座標変換")
struct CoordinateTests {
    // 主ディスプレイ 1512x982pt（原点0,0）、右側に 1920x1080pt の外部ディスプレイ（y=-98 にずれている）
    let primary = DisplayInfo(displayID: 1, frameX: 0, frameY: 0, widthPoints: 1512, heightPoints: 982, scale: 2)
    let external = DisplayInfo(displayID: 2, frameX: 1512, frameY: -98, widthPoints: 1920, heightPoints: 1080, scale: 1)

    @Test func primaryDisplayCorners() {
        let m = CoordinateMapper(display: primary, primaryDisplayHeight: 982)
        // Cocoa座標は左下原点 → 左上原点の正規化
        #expect(m.normalized(fromCocoa: CGPoint(x: 0, y: 982)) == CGPoint(x: 0, y: 0))
        #expect(m.normalized(fromCocoa: CGPoint(x: 1512, y: 0)) == CGPoint(x: 1, y: 1))
        #expect(m.normalized(fromCocoa: CGPoint(x: 756, y: 491)) == CGPoint(x: 0.5, y: 0.5))
        // 範囲外は nil（クリック対象が収録ディスプレイにない場合は無視）
        #expect(m.normalized(fromCocoa: CGPoint(x: 1600, y: 500)) == nil)
    }

    @Test func nonZeroOriginDisplay() throws {
        let m = CoordinateMapper(display: external, primaryDisplayHeight: 982)
        let n = try #require(m.normalized(fromCocoa: CGPoint(x: 1512 + 480, y: -98 + 1080 - 270)))
        #expect(abs(n.x - 0.25) < 1e-9)
        #expect(abs(n.y - 0.25) < 1e-9)
        // 往復
        let back = m.cocoa(fromNormalized: n)
        #expect(abs(back.x - 1992) < 1e-9 && abs(back.y - 712) < 1e-9)
        // 主ディスプレイ上の点は外部ディスプレイ録画では無視
        #expect(m.normalized(fromCocoa: CGPoint(x: 100, y: 100)) == nil)
    }

    @Test func cocoaToCGGlobalForAccessibility() {
        let m = CoordinateMapper(display: external, primaryDisplayHeight: 982)
        // CGグローバル座標は主ディスプレイ左上原点・y下向き
        #expect(m.cgGlobal(fromCocoa: CGPoint(x: 10, y: 982)) == CGPoint(x: 10, y: 0))
        #expect(m.cgGlobal(fromCocoa: CGPoint(x: 1600, y: -98)) == CGPoint(x: 1600, y: 1080))
    }

    @Test func axFrameToNormalizedRect() throws {
        let m = CoordinateMapper(display: external, primaryDisplayHeight: 982)
        // 外部ディスプレイの上端はCGグローバルで y = 982 - (-98 + 1080) = 0
        let r = try #require(m.normalizedRect(fromCGGlobal: CGRect(x: 1512 + 192, y: 108, width: 192, height: 54)))
        #expect(abs(r.x - 0.1) < 1e-9 && abs(r.y - 0.1) < 1e-9)
        #expect(abs(r.width - 0.1) < 1e-9 && abs(r.height - 0.05) < 1e-9)
    }

    @Test func retinaPixelMapping() {
        // 正規化座標はRetina倍率に依存しない。ピクセル座標は収録サイズから求める
        let px = CoordinateMapper.pixel(fromNormalized: CGPoint(x: 0.5, y: 0.25), size: PixelSize(width: 3024, height: 1964))
        #expect(px == CGPoint(x: 1512, y: 491))
    }

    @Test func outputSizeKeepsAspect() {
        let s = OutputSizing.fit(source: PixelSize(width: 3024, height: 1964), maxWidth: 1920, maxHeight: 1080)
        #expect(s.height == 1080)
        #expect(abs(Double(s.width) / Double(s.height) - 3024.0 / 1964.0) < 0.01)
        #expect(s.width % 2 == 0)
        let fhd = OutputSizing.fit(source: PixelSize(width: 3840, height: 2160), maxWidth: 1920, maxHeight: 1080)
        #expect(fhd == PixelSize(width: 1920, height: 1080))
        // 拡大はしない
        #expect(OutputSizing.fit(source: PixelSize(width: 640, height: 360), maxWidth: 1920, maxHeight: 1080) == PixelSize(width: 640, height: 360))
    }
}

// MARK: - 時刻同期

@Suite("時刻同期")
struct TimeSyncTests {
    @Test func clickTimesAlignToFirstFrame() {
        // ホスト時刻 1000.0 に最初のフレーム。録画ボタンを押した時刻(999.2)ではなくフレーム基準で合わせる
        let sync = TimeSync(firstFrameHostTime: 1000.0)
        let clicks = [
            InputMonitor.RawClick(hostTime: 999.5, type: .leftClick, normalized: CGPoint(x: 0.1, y: 0.1)),   // 先頭フレーム前→除外
            InputMonitor.RawClick(hostTime: 1003.42, type: .leftClick, normalized: CGPoint(x: 0.34, y: 0.27)),
            InputMonitor.RawClick(hostTime: 1001.0, type: .rightClick, normalized: CGPoint(x: 0.5, y: 0.5)),
            InputMonitor.RawClick(hostTime: 1011.0, type: .leftClick, normalized: CGPoint(x: 0.5, y: 0.5)),   // 終了後→除外
        ]
        let log = EventLogBuilder.build(clicks: clicks, cursor: [], timeSync: sync, duration: 10,
                                        captureSize: PixelSize(width: 1920, height: 1080), display: nil, permissions: nil)
        #expect(log.events.count == 2)
        #expect(log.events.map(\.type) == [.rightClick, .leftClick])   // 時刻順
        #expect(abs(log.events[0].timeSeconds - 1.0) < 1e-9)
        #expect(abs(log.events[1].timeSeconds - 3.42) < 1e-9)
        #expect(log.events.map(\.id) == ["event-001", "event-002"])
    }

    @Test func clickWithoutUIInfoStillRecorded() {
        // AX取得に失敗（info=nil）しても記録は続き、字幕はフォールバック
        let log = EventLogBuilder.build(
            clicks: [InputMonitor.RawClick(hostTime: 5, type: .leftClick, normalized: CGPoint(x: 0.2, y: 0.2), info: nil)],
            cursor: [], timeSync: TimeSync(firstFrameHostTime: 4), duration: 3,
            captureSize: PixelSize(width: 100, height: 100), display: nil, permissions: nil)
        #expect(log.events.count == 1)
        #expect(CaptionGenerator.caption(for: log.events[0]) == "ここをクリック")
    }
}

// MARK: - 字幕生成

@Suite("字幕生成")
struct CaptionTests {
    func info(_ role: String?, _ title: String? = nil, desc: String? = nil, subrole: String? = nil) -> UIElementInfo {
        UIElementInfo(role: role, subrole: subrole, title: title, description: desc)
    }

    @Test func buttonCaption() {
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXButton", "実行")) == "「実行」ボタンをクリック")
        #expect(CaptionGenerator.caption(type: .rightClick, info: info("AXButton", "実行")) == "「実行」ボタンを右クリック")
        #expect(CaptionGenerator.caption(type: .doubleClick, info: info("AXCell", "data.csv")) == "「data.csv」をダブルクリック")
    }

    @Test func roleVariants() {
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXMenuItem", "保存")) == "「保存」メニュー項目を選択")
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXLink", "ドライブ")) == "「ドライブ」リンクをクリック")
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXRadioButton", "コード", subrole: "AXTabButton")) == "「コード」タブをクリック")
        // titleがなければdescription
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXButton", nil, desc: "セルを実行")) == "「セルを実行」ボタンをクリック")
    }

    @Test func fallbacks() {
        #expect(CaptionGenerator.caption(type: .leftClick, info: nil) == "ここをクリック")
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXGroup", "   \n ")) == "ここをクリック")
        #expect(CaptionGenerator.caption(type: .rightClick, info: info(nil)) == "ここを右クリック")
        #expect(CaptionGenerator.caption(type: .leftClick, info: info("AXTextField")) == "入力欄をクリック")
    }

    @Test func secureFieldNeverNamed() {
        let i = info("AXTextField", "パスワード", subrole: "AXSecureTextField")
        #expect(CaptionGenerator.caption(type: .leftClick, info: i) == "入力欄をクリック")
    }

    @Test func sanitize() {
        #expect(CaptionGenerator.sanitize("  Run\n  all  ") == "Run all")
        #expect(CaptionGenerator.sanitize("「A」") == "『A』")
        #expect(CaptionGenerator.sanitize(String(repeating: "あ", count: 100))?.count == 61)
        #expect(CaptionGenerator.sanitize("") == nil)
    }

    @Test func sentence() {
        #expect(CaptionGenerator.sentence(fromCaption: "「実行」ボタンをクリック") == "「実行」ボタンをクリックします。")
        #expect(CaptionGenerator.sentence(fromCaption: "結果を確認してください") == "結果を確認してください。")
        #expect(CaptionGenerator.sentence(fromCaption: "完了！") == "完了！")
    }
}

// MARK: - ズーム計画

@Suite("ズーム計画")
struct ZoomTests {
    func step(_ id: String, _ t: Double, _ x: Double, _ y: Double, zoom: Double = 1.6, enabled: Bool = true) -> ResolvedStep {
        ResolvedStep(event: ClickEvent(id: id, timeSeconds: t, type: .leftClick, xNormalized: x, yNormalized: y),
                     edit: StepEdit(eventID: id, enabled: enabled, caption: "c", zoom: zoom))
    }

    func assertInside(_ plan: ZoomPlan, duration: Double) {
        var t = 0.0
        while t <= duration {
            let v = plan.camera(at: t).viewport
            #expect(v.x >= -1e-9 && v.y >= -1e-9, "t=\(t) \(v)")
            #expect(v.x + v.width <= 1 + 1e-9 && v.y + v.height <= 1 + 1e-9, "t=\(t) \(v)")
            t += 1.0 / 30
        }
    }

    @Test(arguments: [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0), (0.02, 0.98), (0.5, 0.0)])
    func cornersNeverLeaveFrame(x: Double, y: Double) {
        let plan = ZoomPlan.make(steps: [step("a", 2, x, y, zoom: 2.5)], duration: 6, enabled: true)
        assertInside(plan, duration: 6)
        let c = plan.camera(at: 2)
        #expect(abs(c.scale - 2.5) < 1e-6)
    }

    @Test func zoomCentersOnClickWhenPossible() {
        let plan = ZoomPlan.make(steps: [step("a", 3, 0.5, 0.4)], duration: 8, enabled: true)
        let c = plan.camera(at: 3)
        #expect(abs(c.cx - 0.5) < 1e-6 && abs(c.cy - 0.4) < 1e-6 && abs(c.scale - 1.6) < 1e-6)
        // 開始時と終了時は全体表示
        #expect(plan.camera(at: 0) == .identity)
        #expect(plan.camera(at: 8).scale == 1)
    }

    @Test func multipleClicksStayInside() {
        var steps: [ResolvedStep] = []
        for i in 0..<20 {
            let t: Double = 0.5 + Double(i) * 0.37
            let x: Double = Double(i % 5) / 4
            let y: Double = Double((i * 7) % 5) / 4
            let z: Double = 1 + Double(i % 4) * 0.5
            steps.append(step("s\(i)", t, x, y, zoom: z))
        }
        let plan = ZoomPlan.make(steps: steps, duration: 10, enabled: true)
        assertInside(plan, duration: 10)
        // キーフレームの時刻は単調増加
        for i in 1..<plan.keyframes.count { #expect(plan.keyframes[i].time >= plan.keyframes[i - 1].time) }
    }

    @Test func nearbyRapidClicksDoNotMoveCamera() {
        let single = ZoomPlan.make(steps: [step("a", 2, 0.5, 0.5)], duration: 8, enabled: true)
        let rapid = ZoomPlan.make(steps: [step("a", 2, 0.5, 0.5), step("b", 2.3, 0.52, 0.5), step("c", 2.6, 0.49, 0.51)],
                                  duration: 8, enabled: true)
        // 近接連続クリックはまとめられ、移動のキーフレームが増えない（揺れない）
        #expect(rapid.keyframes.count == single.keyframes.count)
        #expect(rapid.camera(at: 2.6) == rapid.camera(at: 2.0))
    }

    @Test func farClicksPanWithoutZoomingOut() {
        let plan = ZoomPlan.make(steps: [step("a", 2, 0.2, 0.2), step("b", 3, 0.8, 0.8)], duration: 8, enabled: true)
        // 間でズームアウトせずパンする
        var t = 2.0
        while t <= 3 { #expect(plan.camera(at: t).scale > 1.5); t += 0.05 }
        let c = plan.camera(at: 3)
        // 0.8 は 1.6倍では画面端の制約で 1 - 0.5/1.6 に収まる
        #expect(abs(c.cx - (1 - 0.5 / 1.6)) < 1e-6)
        #expect(c.contains(x: 0.8, y: 0.8, margin: 0))
    }

    @Test func disabledZoom() {
        let plan = ZoomPlan.make(steps: [step("a", 2, 0.2, 0.2)], duration: 8, enabled: false)
        #expect(plan.camera(at: 2) == .identity)
    }

    @Test func easingMonotonic() {
        var prev = -1.0
        for i in 0...100 {
            let v = Easing.easeInOut(Double(i) / 100)
            #expect(v >= prev)
            prev = v
        }
        #expect(Easing.easeInOut(0) == 0 && Easing.easeInOut(1) == 1)
    }
}

// MARK: - レンダリングのタイムライン

@Suite("演出タイムライン")
struct TimelineTests {
    func project() -> (EventLog, ProjectEdits) {
        let events = [
            ClickEvent(id: "e1", timeSeconds: 2, type: .leftClick, xNormalized: 0.3, yNormalized: 0.3, uiRole: "AXButton", uiTitle: "実行"),
            ClickEvent(id: "e2", timeSeconds: 6, type: .rightClick, xNormalized: 0.7, yNormalized: 0.9),
        ]
        let log = EventLog(captureSize: PixelSize(width: 640, height: 360), durationSeconds: 10, events: events, cursorSamples: [])
        return (log, ProjectEdits.makeDefault(title: "T", events: events))
    }

    @Test func captionAndRippleAtClick() {
        let (log, edits) = project()
        let tl = RenderTimeline(eventLog: log, edits: edits)
        let s = tl.state(at: 2.1)
        #expect(s.caption == "「実行」ボタンをクリック")
        #expect(s.ripples.count == 1)
        #expect(tl.state(at: 0.5).caption == nil)
        #expect(tl.state(at: 6.1).caption == "ここを右クリック")
        // 下部のクリックでは字幕を上に置く
        #expect(tl.state(at: 6.1).captionAtTop)
        #expect(!s.captionAtTop)
    }

    @Test func disabledEventHasNoEffects() {
        var (log, edits) = project()
        edits.steps[0].enabled = false
        let tl = RenderTimeline(eventLog: log, edits: edits)
        let s = tl.state(at: 2.1)
        #expect(s.caption == nil)
        #expect(s.ripples.isEmpty)
        #expect(s.camera == .identity)
        log.events.removeAll()
    }

    @Test func globalToggles() {
        var (log, edits) = project()
        edits.settings.captionsEnabled = false
        edits.settings.rippleEnabled = false
        edits.settings.zoomEnabled = false
        let s = RenderTimeline(eventLog: log, edits: edits).state(at: 2.1)
        #expect(s.caption == nil && s.ripples.isEmpty && s.camera == .identity)
        log.cursorSamples = []
    }

    @Test func editedCaptionIsUsed() {
        let (log, edits0) = project()
        var edits = edits0
        edits.steps[0].caption = "ここで Shift+Enter"
        #expect(RenderTimeline(eventLog: log, edits: edits).state(at: 2.1).caption == "ここで Shift+Enter")
    }

    @Test func cursorInterpolation() {
        var (log, edits) = project()
        log.cursorSamples = [CursorSample(t: 0, x: 0, y: 0), CursorSample(t: 1, x: 1, y: 0.5)]
        let tl = RenderTimeline(eventLog: log, edits: edits)
        let c = tl.cursorPosition(at: 0.5)!
        #expect(abs(c.x - 0.5) < 1e-9 && abs(c.y - 0.25) < 1e-9)
        edits.settings.cursorEnabled = false
        #expect(RenderTimeline(eventLog: log, edits: edits).state(at: 0.5).cursor == nil)
    }
}

// MARK: - 保存形式・プライバシー

@Suite("データ形式とプライバシー")
struct DataTests {
    @Test func roundTripAndReconcile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try ProjectBundle.createUnique(in: dir, baseName: "Test")
        let bundle2 = try ProjectBundle.createUnique(in: dir, baseName: "Test")
        #expect(bundle.url != bundle2.url)   // 名前の衝突を避ける
        #expect(bundle2.url.lastPathComponent == "Test-2.lecturecapture")

        let events = SampleProjectGenerator.makeEvents(duration: 12)
        let log = EventLog(captureSize: PixelSize(width: 100, height: 100), durationSeconds: 12, events: events, cursorSamples: [])
        try bundle.saveEvents(log)
        var edits = ProjectEdits.makeDefault(title: "T", events: events)
        edits.steps[1].caption = "編集済み"
        edits.steps[2].enabled = false
        edits.steps[3].zoom = 2.2
        try bundle.saveEdits(edits)

        let log2 = try bundle.loadEvents()
        #expect(log2 == log)
        let edits2 = try bundle.loadEdits(events: log2)
        #expect(edits2 == edits)
    }

    @Test func eventJSONHasNoSensitiveFields() throws {
        let events = SampleProjectGenerator.makeEvents(duration: 12)
        let log = EventLog(captureSize: PixelSize(width: 100, height: 100), durationSeconds: 12, events: events,
                           cursorSamples: [CursorSample(t: 0, x: 0, y: 0)])
        let json = String(data: try JSONEncoder().encode(log), encoding: .utf8)!
        for forbidden in ["\"value\"", "keystroke", "keyCode", "characters", "password", "clipboard", "pasteboard", "url\""] {
            #expect(!json.lowercased().contains(forbidden.lowercased()), "\(forbidden)")
        }
        // イベントの種類はマウス操作と「文字入力の区間」だけ（キーの内容を表す種類はない）
        #expect(Set(InputEventType.allCases.map(\.rawValue)) == ["leftClick", "rightClick", "doubleClick", "typing"])
    }

    @Test func readmeExampleDecodes() throws {
        let json = """
        {"version":1,"captureSize":{"width":1920,"height":1080},"timeBase":"firstVideoFrame","durationSeconds":10,
         "events":[{"id":"event-001","timeSeconds":3.42,"type":"leftClick","xNormalized":0.34,"yNormalized":0.27,
                    "uiRole":"button","uiTitle":"実行"}],"cursorSamples":[]}
        """
        let log = try JSONDecoder().decode(EventLog.self, from: Data(json.utf8))
        #expect(log.events[0].uiTitle == "実行")
    }
}

// MARK: - MyST

@Suite("MyST出力")
struct MySTTests {
    @Test func escaping() {
        #expect(MySTWriter.escapeInline("「Save <as> *.ipynb」") == "「Save \\<as\\> \\*.ipynb」")
        #expect(MySTWriter.escapeInline("a_b [c](d) `x` $y$ #z |w|") == "a\\_b \\[c\\](d) \\`x\\` \\$y\\$ \\#z \\|w\\|")
        #expect(MySTWriter.escapeInline(":name: x") == "\\:name: x")
        #expect(MySTWriter.escapeInline("1. 手順") == "1\\. 手順")
        #expect(MySTWriter.escapeInline("- リスト") == "\\- リスト")
        #expect(MySTWriter.escapeInline("改行\nあり") == "改行 あり")
        #expect(MySTWriter.escapeInline("日本語とABC123") == "日本語とABC123")
    }

    @Test func slug() {
        #expect(MySTWriter.labelSlug("Google Colabの基本操作") == "google-colab")
        #expect(MySTWriter.labelSlug("基本操作") == "lecture")
    }

    @Test func documentStructure() {
        let md = MySTWriter.document(title: "Google Colabの基本操作",
                                     steps: [.init(number: 1, caption: "「実行」ボタンをクリック", imageRelativePath: "images/step-01.png")])
        #expect(md.hasPrefix("# Google Colabの基本操作\n"))
        #expect(md.contains("## 1. 「実行」ボタンをクリック\n\n「実行」ボタンをクリックします。\n"))
        #expect(md.contains("```{figure} images/step-01.png\n:width: 90%\n:align: center\n:name: fig-google-colab-step-01\n"))
        #expect(md.contains("\n\n「実行」ボタンをクリック\n```\n"))
    }
}
