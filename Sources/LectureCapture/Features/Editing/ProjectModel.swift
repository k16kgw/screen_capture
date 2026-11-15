import SwiftUI
import AVFoundation
import AppKit
import LectureCaptureCore

enum TaskState: Equatable {
    case idle
    case running(Double)
    case done(URL)
    case failed(String)

    var isRunning: Bool { if case .running = self { return true } else { return false } }
}

/// 開いているプロジェクト：イベントログ（読み取り専用）＋編集データ（project.json）＋プレビュー
@MainActor
final class ProjectModel: ObservableObject {
    let bundle: ProjectBundle
    let eventLog: EventLog
    let eventsByID: [String: ClickEvent]
    let player = AVPlayer()

    @Published var edits: ProjectEdits {
        didSet {
            guard edits != oldValue else { return }
            isDirty = true
            scheduleSaveAndPreview()
        }
    }
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var previewError: String?
    @Published private(set) var isDirty = false
    @Published var videoExport: TaskState = .idle
    @Published var guideExport: TaskState = .idle
    @Published var videoDestination: URL
    @Published var guideDestination: URL

    private var pendingRebuild: Task<Void, Never>?
    private var videoTask: Task<Void, Never>?
    private var guideTask: Task<Void, Never>?
    private var timeObserver: Any?

    init(bundle: ProjectBundle) throws {
        try bundle.validate()
        self.bundle = bundle
        let log = try bundle.loadEvents()
        self.eventLog = log
        self.eventsByID = Dictionary(uniqueKeysWithValues: log.events.map { ($0.id, $0) })
        self.edits = try bundle.loadEdits(events: log)
        self.videoDestination = bundle.defaultVideoExportURL
        self.guideDestination = bundle.defaultGuideURL
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.currentTime = t.seconds }
        }
        Task { await rebuildPreview() }
    }

    var duration: Double { eventLog.durationSeconds }

    // MARK: 保存・プレビュー

    private func scheduleSaveAndPreview() {
        pendingRebuild?.cancel()
        pendingRebuild = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            self.save()
            await self.rebuildPreview()
        }
    }

    func save() {
        do {
            try bundle.saveEdits(edits)
            isDirty = false
        } catch {
            previewError = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 書き出しと同じ合成器（LectureCompositor）でプレビューを作り直す
    func rebuildPreview() async {
        let asset = AVURLAsset(url: bundle.sourceVideoURL)
        let timeline = RenderTimeline(eventLog: eventLog, edits: edits)
        do {
            let built = try await CompositionBuilder.make(asset: asset, timeline: timeline,
                                                          maxWidth: edits.settings.maxOutputWidth,
                                                          maxHeight: edits.settings.maxOutputHeight,
                                                          fps: edits.settings.fps)
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = built.composition
            var time = player.currentTime()
            let wasPlaying = player.rate != 0
            player.replaceCurrentItem(with: item)
            applyPlaybackRange()
            // トリミング範囲外にいたら範囲の先頭へ
            let r = trimRange
            if !r.contains(time.seconds) || time.seconds >= r.upperBound - 0.05 {
                time = CMTime(seconds: r.lowerBound, preferredTimescale: 600)
            }
            await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            if wasPlaying { player.play() }
            previewError = nil
        } catch {
            previewError = "プレビューを作成できません: \(error.localizedDescription)"
        }
    }

    // MARK: 手動字幕

    enum SidePanel: Hashable { case steps, captions }
    @Published var sidePanel: SidePanel = .steps
    /// 追加直後に入力欄へフォーカスする字幕
    @Published var focusCaptionID: String?

    /// 再生位置に字幕を追加する（再生は一時停止）
    @discardableResult
    func addCaptionAtCurrentTime() -> String {
        player.pause()
        let r = trimRange
        let start = min(max(currentTime, r.lowerBound), max(r.lowerBound, r.upperBound - ManualCaption.minimumDuration))
        let duration = min(ManualCaption.defaultDuration, max(ManualCaption.minimumDuration, r.upperBound - start))
        let c = ManualCaption(start: (start * 10).rounded() / 10, duration: duration, text: "")
        edits.manualCaptions.append(c)
        sidePanel = .captions
        focusCaptionID = c.id
        return c.id
    }

    func deleteCaption(_ id: String) {
        edits.manualCaptions.removeAll { $0.id == id }
    }

    func setCaptionStartToCurrent(_ id: String) {
        guard let i = edits.manualCaptions.firstIndex(where: { $0.id == id }) else { return }
        let end = edits.manualCaptions[i].end
        edits.manualCaptions[i].start = currentTime
        // 終了位置は保つ（現在位置が終了より後なら表示時間を既定に）
        edits.manualCaptions[i].duration = end > currentTime + ManualCaption.minimumDuration
            ? end - currentTime : ManualCaption.defaultDuration
    }

    func setCaptionEndToCurrent(_ id: String) {
        guard let i = edits.manualCaptions.firstIndex(where: { $0.id == id }) else { return }
        let d = currentTime - edits.manualCaptions[i].start
        if d >= ManualCaption.minimumDuration { edits.manualCaptions[i].duration = d }
    }

    /// 再生位置で表示中の手動字幕
    var activeCaptionIDs: Set<String> {
        Set(edits.manualCaptions.filter { currentTime >= $0.start && currentTime < $0.end }.map(\.id))
    }

    // MARK: トリミング

    /// 現在のトリミング範囲（元動画の秒）
    var trimRange: ClosedRange<Double> { edits.trimRange(duration: duration) }

    var isTrimmed: Bool { edits.isTrimmed(duration: duration) }

    func isInTrimRange(_ event: ClickEvent) -> Bool { trimRange.contains(event.timeSeconds) }

    /// プレビューの再生をトリミング範囲内に制限する（映像は元動画全体のまま、範囲外を確認できる）
    func applyPlaybackRange() {
        guard let item = player.currentItem else { return }
        let r = trimRange
        item.reversePlaybackEndTime = CMTime(seconds: r.lowerBound, preferredTimescale: 600)
        item.forwardPlaybackEndTime = r.upperBound >= duration - 0.001
            ? .invalid : CMTime(seconds: r.upperBound, preferredTimescale: 600)
    }

    func setTrimStart(_ t: Double, seekPreview: Bool = true) {
        let end = trimRange.upperBound
        edits.trimStart = min(max(0, t), end - ProjectEdits.minimumTrimLength)
        applyPlaybackRange()
        if seekPreview { seek(to: trimRange.lowerBound) }
    }

    func setTrimEnd(_ t: Double, seekPreview: Bool = true) {
        let start = trimRange.lowerBound
        edits.trimEnd = max(min(duration, t), start + ProjectEdits.minimumTrimLength)
        applyPlaybackRange()
        if seekPreview { seek(to: max(trimRange.lowerBound, trimRange.upperBound - 0.05)) }
    }

    /// 最初の操作の1.5秒前〜最後の操作の2.5秒後に合わせる
    func autoTrim() {
        let r = edits.suggestedTrim(events: eventLog.events, duration: duration)
        var e = edits
        e.trimStart = r.lowerBound
        e.trimEnd = r.upperBound
        edits = e
        applyPlaybackRange()
        seek(to: r.lowerBound)
    }

    func resetTrim() {
        var e = edits
        e.trimStart = nil
        e.trimEnd = nil
        edits = e
        applyPlaybackRange()
    }

    func seek(to t: Double) {
        player.pause()
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// 現在の再生位置で字幕が出ているステップ
    var activeStepID: String? {
        let steps = edits.resolvedSteps(events: eventLog.events).filter { trimRange.contains($0.time) }
        return steps.last { $0.time - 0.2 <= currentTime }?.event.id
    }

    // MARK: 編集操作

    func resetCaption(_ id: String) {
        guard let e = eventsByID[id], let i = edits.steps.firstIndex(where: { $0.eventID == id }) else { return }
        edits.steps[i].caption = CaptionGenerator.caption(for: e)
    }

    func applyZoomToAll(_ z: Double) {
        var e = edits
        e.settings.defaultZoom = z
        for i in e.steps.indices { e.steps[i].zoom = z }
        edits = e
    }

    // MARK: 書き出し

    func exportVideo() {
        guard !videoExport.isRunning else { return }
        save()
        videoExport = .running(0)
        let source = bundle.sourceVideoURL, log = eventLog, edits = edits, dest = videoDestination
        videoTask = Task { [weak self] in
            do {
                let r = try await VideoExporter.export(source: source, eventLog: log, edits: edits, to: dest) { p in
                    Task { @MainActor in
                        if self?.videoExport.isRunning == true { self?.videoExport = .running(p) }
                    }
                }
                self?.videoExport = .done(r.url)
            } catch LectureError.cancelled {
                self?.videoExport = .idle
            } catch {
                self?.videoExport = .failed(error.localizedDescription)
            }
        }
    }

    func cancelVideoExport() { videoTask?.cancel() }

    func exportGuide() {
        guard !guideExport.isRunning else { return }
        save()
        guideExport = .running(0)
        let source = bundle.sourceVideoURL, log = eventLog, edits = edits, dest = guideDestination
        guideTask = Task { [weak self] in
            do {
                let r = try await GuideExporter.export(source: source, eventLog: log, edits: edits, to: dest) { p in
                    Task { @MainActor in
                        if self?.guideExport.isRunning == true { self?.guideExport = .running(p) }
                    }
                }
                self?.guideExport = .done(r.markdownURL)
            } catch is CancellationError {
                self?.guideExport = .idle
            } catch {
                self?.guideExport = .failed(error.localizedDescription)
            }
        }
    }

    func cancelGuideExport() { guideTask?.cancel() }
}
