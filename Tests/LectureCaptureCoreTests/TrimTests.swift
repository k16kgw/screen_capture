import Testing
import Foundation
import AVFoundation
@testable import LectureCaptureCore

@Suite("トリミング（モデル）")
struct TrimModelTests {
    func edits(_ s: Double?, _ e: Double?) -> ProjectEdits {
        var x = ProjectEdits(title: "T", steps: [])
        x.trimStart = s; x.trimEnd = e
        return x
    }

    @Test func rangeIsClampedAndOrdered() {
        #expect(edits(nil, nil).trimRange(duration: 10) == 0...10)
        #expect(edits(2, 8).trimRange(duration: 10) == 2...8)
        #expect(edits(-3, 20).trimRange(duration: 10) == 0...10)
        // 逆転・短すぎる範囲は最短0.5秒に補正
        let r = edits(9.9, 3).trimRange(duration: 10)
        #expect(r.upperBound - r.lowerBound >= ProjectEdits.minimumTrimLength - 1e-9)
        #expect(r.lowerBound >= 0 && r.upperBound <= 10)
        #expect(!edits(nil, nil).isTrimmed(duration: 10))
        #expect(edits(1, nil).isTrimmed(duration: 10))
    }

    @Test func oldProjectJSONWithoutTrimDecodes() throws {
        let json = #"{"version":1,"title":"T","settings":{},"steps":[]}"#
        let e = try JSONDecoder().decode(ProjectEdits.self, from: Data(json.utf8))
        #expect(e.trimStart == nil && e.trimEnd == nil)
        #expect(e.trimRange(duration: 5) == 0...5)
    }

    @Test func suggestedTrimAroundOperations() {
        let events = [
            ClickEvent(id: "a", timeSeconds: 4, type: .leftClick, xNormalized: 0.5, yNormalized: 0.5),
            ClickEvent(id: "b", timeSeconds: 10, type: .typing, xNormalized: 0.5, yNormalized: 0.5, durationSeconds: 3),
            ClickEvent(id: "c", timeSeconds: 18, type: .leftClick, xNormalized: 0.5, yNormalized: 0.5),
        ]
        var e = ProjectEdits.makeDefault(title: "T", events: events)
        #expect(e.suggestedTrim(events: events, duration: 30) == 2.5...20.5)
        // 無効にしたイベントは考慮しない
        e.steps[2].enabled = false
        #expect(e.suggestedTrim(events: events, duration: 30) == 2.5...15.5)
        // イベントがなければ全体
        #expect(ProjectEdits(title: "T", steps: []).suggestedTrim(events: [], duration: 30) == 0...30)
    }

    @Test func eventsOutsideRangeHaveNoEffects() {
        let events = [
            ClickEvent(id: "a", timeSeconds: 1, type: .leftClick, xNormalized: 0.3, yNormalized: 0.3, uiRole: "AXButton", uiTitle: "前"),
            ClickEvent(id: "b", timeSeconds: 5, type: .leftClick, xNormalized: 0.6, yNormalized: 0.6, uiRole: "AXButton", uiTitle: "中"),
        ]
        let log = EventLog(captureSize: PixelSize(width: 100, height: 100), durationSeconds: 10, events: events, cursorSamples: [])
        var e = ProjectEdits.makeDefault(title: "T", events: events)
        e.trimStart = 3; e.trimEnd = 9
        let tl = RenderTimeline(eventLog: log, edits: e)
        #expect(tl.steps.map(\.event.id) == ["b"])
        #expect(tl.state(at: 1.1).caption == nil && tl.state(at: 1.1).ripples.isEmpty)
        #expect(tl.state(at: 5.1).caption == "「中」ボタンをクリック")
        // 終了位置までにズームアウトし終える
        #expect(tl.state(at: 9).camera == .identity)
    }
}

@Suite("トリミング（書き出し）", .serialized)
struct TrimExportTests {
    @Test func trimmedExportHasRangeDurationAndAlignedTime() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-trim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try await SampleProjectGenerator.makeProject(in: dir, size: PixelSize(width: 480, height: 300), duration: 12)
        let log = try bundle.loadEvents()
        var edits = try bundle.loadEdits(events: log)
        edits.trimStart = 2.0
        edits.trimEnd = 8.0
        try bundle.saveEdits(edits)
        let reloaded = try bundle.loadEdits(events: log)
        #expect(reloaded.trimStart == 2.0 && reloaded.trimEnd == 8.0)

        // 演出OFFで時刻の対応を確認
        var off = reloaded
        off.settings.zoomEnabled = false; off.settings.rippleEnabled = false; off.settings.captionsEnabled = false
        let url = dir.appendingPathComponent("trim.mp4")
        let r = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: off, to: url)
        let d = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(d - 6.0) < 0.05, "duration \(d)")
        #expect(abs(Double(r.frameCount) - 180) <= 1)

        // 出力 t 秒 = 元動画 (2 + t) 秒（合成動画の緑バーの長さで逆算）
        for t in [0.5, 2.0, 4.5] {
            let img = try await RenderingIntegrationTests.frame(url, at: t)
            let y = Int(Double(img.height) * (1 - 0.30 - 0.0075))
            var len = 0
            for x in 0..<img.width {
                let (rr, g, b) = img.px(x, y)
                if g > 140 && rr < 120 && b < 140 { len = x + 1 }
            }
            let measured = Double(len) / Double(img.width) * 10
            #expect(abs(measured - (2.0 + t)) < 2.5 / 30, "t=\(t) measured=\(measured)")
        }

        // 演出ONでは、範囲内のイベント（event-002: 元2.6秒）の字幕が出力0.8秒付近に出る
        let on = dir.appendingPathComponent("trim-on.mp4")
        _ = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: reloaded, to: on)
        let a = try await RenderingIntegrationTests.frame(on, at: 0.8)
        let b = try await RenderingIntegrationTests.frame(url, at: 0.8)
        #expect(a.meanDiff(b, y0: 0.8, y1: 1.0) > 3)

        // 手順書も範囲内（2〜8秒）の操作だけ
        let g = try await GuideExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: reloaded,
                                               to: dir.appendingPathComponent("guide"))
        let expected = log.events.filter { $0.timeSeconds >= 2 && $0.timeSeconds <= 8 }.count
        #expect(g.imageURLs.count == expected)
    }
}
