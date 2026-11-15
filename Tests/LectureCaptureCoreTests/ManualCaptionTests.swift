import Testing
import Foundation
import AVFoundation
@testable import LectureCaptureCore

@Suite("手動字幕")
struct ManualCaptionTests {
    func setup(_ captions: [ManualCaption], autoOff: Bool = false) -> RenderTimeline {
        let events = [ClickEvent(id: "e1", timeSeconds: 2, type: .leftClick, xNormalized: 0.3, yNormalized: 0.3,
                                 uiRole: "AXButton", uiTitle: "実行")]
        let log = EventLog(captureSize: PixelSize(width: 100, height: 100), durationSeconds: 20, events: events, cursorSamples: [])
        var e = ProjectEdits.makeDefault(title: "T", events: events)
        e.manualCaptions = captions
        e.settings.captionsEnabled = !autoOff
        return RenderTimeline(eventLog: log, edits: e)
    }

    @Test func showsOnlyDuringItsInterval() {
        let tl = setup([ManualCaption(start: 10, duration: 3, text: "ここで結果を確認します")])
        #expect(tl.state(at: 9.9).manualCaptions.isEmpty)
        #expect(tl.state(at: 10).manualCaptions == [.init(text: "ここで結果を確認します", atTop: false)])
        #expect(tl.state(at: 12.9).manualCaptions.count == 1)
        #expect(tl.state(at: 13.0).manualCaptions.isEmpty)
    }

    @Test func manualOverridesAutoAtSamePlacementOnly() {
        // 2秒のクリックで自動字幕（下）が出る時刻に、手動字幕を重ねる
        let bottom = setup([ManualCaption(start: 1.9, duration: 2, text: "補足説明")])
        let s = bottom.state(at: 2.1)
        #expect(s.caption == nil)
        #expect(s.manualCaptions.map(\.text) == ["補足説明"])
        // 上に置けば自動字幕（下）と両方出る
        let top = setup([ManualCaption(start: 1.9, duration: 2, text: "補足説明", placement: .top)])
        let s2 = top.state(at: 2.1)
        #expect(s2.caption == "「実行」ボタンをクリック")
        #expect(s2.manualCaptions == [.init(text: "補足説明", atTop: true)])
    }

    @Test func disabledEmptyAndAutoToggle() {
        #expect(setup([ManualCaption(start: 5, text: "x", enabled: false)]).state(at: 6).manualCaptions.isEmpty)
        #expect(setup([ManualCaption(start: 5, text: "   ")]).state(at: 6).manualCaptions.isEmpty)
        // 自動字幕をOFFにしても手動字幕は表示される
        #expect(setup([ManualCaption(start: 5, text: "手動")], autoOff: true).state(at: 6).manualCaptions.count == 1)
        // 同じ位置で重なったら後から始まった方
        let tl = setup([ManualCaption(start: 5, duration: 5, text: "前"), ManualCaption(start: 6, duration: 2, text: "後")])
        #expect(tl.state(at: 7).manualCaptions.map(\.text) == ["後"])
        #expect(tl.state(at: 9).manualCaptions.map(\.text) == ["前"])
    }

    @Test func codableAndBackwardCompatible() throws {
        var e = ProjectEdits(title: "T", steps: [])
        e.manualCaptions = [ManualCaption(id: "caption-1", start: 1.5, duration: 2, text: "A\nB", placement: .top, includeInGuide: false)]
        let data = try JSONEncoder().encode(e)
        #expect(try JSONDecoder().decode(ProjectEdits.self, from: data) == e)
        let old = #"{"version":1,"title":"T","settings":{},"steps":[],"trimStart":1}"#
        let o = try JSONDecoder().decode(ProjectEdits.self, from: Data(old.utf8))
        #expect(o.manualCaptions.isEmpty && o.trimStart == 1)
    }

    @Test func mystNotesAreEscapedAndOrdered() {
        let md = MySTWriter.document(title: "T", items: [
            .note("最初に *準備* をします"),
            .step(.init(number: 1, caption: "「実行」ボタンをクリック", imageRelativePath: "images/step-01.png")),
            .note("```危険```\n:name: x"),
        ])
        #expect(md.contains("```{note}\n最初に \\*準備\\* をします\n```"))
        let noteIdx = md.range(of: "{note}")!.lowerBound, stepIdx = md.range(of: "## 1.")!.lowerBound
        #expect(noteIdx < stepIdx)
        // フェンスや行頭の : が注記ブロックを壊さない
        #expect(md.contains("\\`\\`\\`危険\\`\\`\\`\n\\:name: x\n```"))
    }
}

@Suite("手動字幕（書き出し）", .serialized)
struct ManualCaptionExportTests {
    @Test func manualCaptionBurnedIntoMP4AndGuide() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-mc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try await SampleProjectGenerator.makeProject(in: dir, size: PixelSize(width: 480, height: 300), duration: 12)
        let log = try bundle.loadEvents()
        var edits = try bundle.loadEdits(events: log)
        edits.settings.zoomEnabled = false
        edits.settings.captionsEnabled = false
        edits.settings.rippleEnabled = false
        let base = dir.appendingPathComponent("base.mp4")
        _ = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits, to: base)

        edits.manualCaptions = [ManualCaption(start: 5.0, duration: 1.5, text: "ここでセルを実行します")]
        try bundle.saveEdits(edits)
        let withCap = dir.appendingPathComponent("cap.mp4")
        _ = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: try bundle.loadEdits(events: log), to: withCap)

        // 字幕の表示中だけ下部が変わる
        let a = try await RenderingIntegrationTests.frame(withCap, at: 5.5), b = try await RenderingIntegrationTests.frame(base, at: 5.5)
        #expect(a.meanDiff(b, y0: 0.8, y1: 1.0) > 3)
        #expect(a.meanDiff(b, y0: 0.0, y1: 0.7) < 1.5)
        let a2 = try await RenderingIntegrationTests.frame(withCap, at: 7.0), b2 = try await RenderingIntegrationTests.frame(base, at: 7.0)
        #expect(a2.meanDiff(b2, y0: 0.8, y1: 1.0) < 1.5)

        // 文言を変えて再出力すると変わる
        var edits2 = try bundle.loadEdits(events: log)
        edits2.manualCaptions[0].text = "別の説明"
        let changed = dir.appendingPathComponent("cap2.mp4")
        _ = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits2, to: changed)
        let c = try await RenderingIntegrationTests.frame(changed, at: 5.5)
        #expect(a.meanDiff(c, y0: 0.8, y1: 1.0) > 2)

        // 手順書には時刻順に note として入る（event-005 は 6.0 秒なのでその前）
        let g = try await GuideExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits2, to: dir.appendingPathComponent("guide"))
        let md = try String(contentsOf: g.markdownURL, encoding: .utf8)
        let note = try #require(md.range(of: "```{note}\n別の説明\n```"))
        let step5 = try #require(md.range(of: "## 5. "))
        let step4 = try #require(md.range(of: "## 4. "))
        #expect(step4.lowerBound < note.lowerBound && note.lowerBound < step5.lowerBound)
    }
}
