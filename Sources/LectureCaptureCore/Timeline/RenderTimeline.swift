import Foundation

/// 1フレームの描画に必要な情報。
public struct FrameState: Sendable, Equatable {
    public var camera: Camera
    /// ソース正規化座標のカーソル位置（なければ非表示）
    public var cursor: (x: Double, y: Double)?
    /// カーソルが押下中（クリック直後）か
    public var cursorPressed: Bool
    public var ripples: [Ripple]
    public var caption: String?
    /// 手動で追加した字幕（自動字幕と同じ位置のものは自動字幕より優先）
    public var manualCaptions: [OverlayCaption] = []

    public struct OverlayCaption: Sendable, Equatable {
        public var text: String
        public var atTop: Bool
    }
    /// 字幕帯を上に置くか（操作対象が下部にあるとき）
    public var captionAtTop: Bool

    public struct Ripple: Sendable, Equatable {
        public var x: Double
        public var y: Double
        /// 0→1 の進行度
        public var progress: Double
        public var type: InputEventType
    }

    public static func == (a: FrameState, b: FrameState) -> Bool {
        a.camera == b.camera && a.cursor?.x == b.cursor?.x && a.cursor?.y == b.cursor?.y
            && a.cursorPressed == b.cursorPressed && a.ripples == b.ripples
            && a.caption == b.caption && a.captionAtTop == b.captionAtTop && a.manualCaptions == b.manualCaptions
    }
}

/// イベントログ＋編集データから、任意時刻の描画状態を計算する（純粋関数・UI非依存）。
/// プレビューとエクスポートは同じ RenderTimeline を共有する。
public struct RenderTimeline: Sendable {
    public let settings: RenderSettings
    public let steps: [ResolvedStep]
    public let zoomPlan: ZoomPlan
    public let cursorSamples: [CursorSample]
    public let duration: Double
    /// トリミング範囲（元動画の秒）。範囲外のイベントは演出しない
    public let range: ClosedRange<Double>
    /// 手動字幕（開始時刻順）
    public let manualCaptions: [ManualCaption]

    public static let rippleDuration = 0.6
    public static let captionLead = 0.2
    public static let captionMaxDuration = 4.0
    public static let captionMinDuration = 1.2

    public init(eventLog: EventLog, edits: ProjectEdits) {
        self.settings = edits.settings
        let range = edits.trimRange(duration: eventLog.durationSeconds)
        self.range = range
        self.manualCaptions = edits.sortedManualCaptions
        self.steps = edits.resolvedSteps(events: eventLog.events, onlyEnabled: true).filter { range.contains($0.time) }
        self.duration = eventLog.durationSeconds
        // トリミング終了までにズームアウトし終える
        self.zoomPlan = ZoomPlan.make(steps: steps, duration: range.upperBound, enabled: edits.settings.zoomEnabled,
                                      includeTyping: edits.settings.typingZoomEnabled)
        self.cursorSamples = eventLog.cursorSamples.sorted { $0.t < $1.t }
    }

    public func state(at t: Double) -> FrameState {
        let camera = zoomPlan.camera(at: t)

        var cursor: (x: Double, y: Double)? = nil
        if settings.cursorEnabled {
            cursor = cursorPosition(at: t)
        }

        var pressed = false
        var ripples: [FrameState.Ripple] = []
        for s in steps where s.event.type.isClick {
            let dt = t - s.time
            if dt >= 0 && dt < 0.15 { pressed = true }
            if settings.rippleEnabled && dt >= 0 && dt <= Self.rippleDuration {
                ripples.append(.init(x: s.x, y: s.y, progress: dt / Self.rippleDuration, type: s.event.type))
            }
        }

        var caption: String? = nil
        var captionAtTop = false
        if settings.captionsEnabled, let s = activeCaptionStep(at: t) {
            let text = s.edit.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                caption = text
                let p = camera.project(x: s.x, y: s.y)
                captionAtTop = p.y > 0.78
            }
        }
        // 手動字幕：表示中のもの（同じ位置に複数あれば後から始まったものを優先）
        var manual: [FrameState.OverlayCaption] = []
        for placement in ManualCaption.Placement.allCases {
            if let m = manualCaptions.last(where: { $0.placement == placement && $0.isActive(at: t) }) {
                manual.append(.init(text: m.text.trimmingCharacters(in: .whitespacesAndNewlines), atTop: placement == .top))
            }
        }
        // 自動字幕と同じ位置に手動字幕があれば、手動を優先して自動字幕は出さない
        if caption != nil, manual.contains(where: { $0.atTop == captionAtTop }) {
            caption = nil
        }
        var state = FrameState(camera: camera, cursor: cursor, cursorPressed: pressed,
                               ripples: ripples, caption: caption, captionAtTop: captionAtTop)
        state.manualCaptions = manual
        return state
    }

    /// 字幕の表示区間：クリックの少し前から、次のクリック直前まで（最大4秒）
    public func captionInterval(for index: Int) -> ClosedRange<Double> {
        let s = steps[index]
        let start = max(0, s.time - Self.captionLead)
        // 文字入力は入力区間のあいだ表示し続ける
        var end = max(s.time + Self.captionMaxDuration, s.event.endTimeSeconds + 1.0)
        if index + 1 < steps.count {
            let next = steps[index + 1].time - Self.captionLead
            end = min(end, max(next, s.time + Self.captionMinDuration))
        }
        return start...max(start, end)
    }

    func activeCaptionStep(at t: Double) -> ResolvedStep? {
        // 後のステップを優先（重なった場合）
        for i in stride(from: steps.count - 1, through: 0, by: -1) {
            if captionInterval(for: i).contains(t) { return steps[i] }
        }
        return nil
    }

    /// カーソル位置の線形補間。サンプルがなければクリック位置から推定する。
    public func cursorPosition(at t: Double) -> (x: Double, y: Double)? {
        let samples: [CursorSample]
        if cursorSamples.isEmpty {
            samples = steps.map { CursorSample(t: $0.time, x: $0.x, y: $0.y) }
        } else {
            samples = cursorSamples
        }
        guard let first = samples.first, let last = samples.last else { return nil }
        if t <= first.t { return (first.x, first.y) }
        if t >= last.t { return (last.x, last.y) }
        // 二分探索
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if samples[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        let span = b.t - a.t
        let u = span > 0 ? (t - a.t) / span : 0
        return (a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u)
    }
}
