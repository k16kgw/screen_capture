import Foundation

/// 演出全体の設定。
public struct RenderSettings: Codable, Sendable, Equatable {
    public var zoomEnabled: Bool = true
    public var rippleEnabled: Bool = true
    public var captionsEnabled: Bool = true
    public var cursorEnabled: Bool = true
    /// 文字入力の位置へのズーム
    public var typingZoomEnabled: Bool = true
    public var defaultZoom: Double = 1.6
    /// 出力の最大サイズ（縦横比は保持して内接させる）
    public var maxOutputWidth: Int = 1920
    public var maxOutputHeight: Int = 1080
    public var fps: Int = 30

    public init() {}

    public static let zoomRange: ClosedRange<Double> = 1.0...2.5

    enum CodingKeys: String, CodingKey {
        case zoomEnabled, rippleEnabled, captionsEnabled, cursorEnabled, typingZoomEnabled, defaultZoom
        case maxOutputWidth, maxOutputHeight, fps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RenderSettings()
        zoomEnabled = try c.decodeIfPresent(Bool.self, forKey: .zoomEnabled) ?? d.zoomEnabled
        rippleEnabled = try c.decodeIfPresent(Bool.self, forKey: .rippleEnabled) ?? d.rippleEnabled
        captionsEnabled = try c.decodeIfPresent(Bool.self, forKey: .captionsEnabled) ?? d.captionsEnabled
        cursorEnabled = try c.decodeIfPresent(Bool.self, forKey: .cursorEnabled) ?? d.cursorEnabled
        typingZoomEnabled = try c.decodeIfPresent(Bool.self, forKey: .typingZoomEnabled) ?? d.typingZoomEnabled
        defaultZoom = try c.decodeIfPresent(Double.self, forKey: .defaultZoom) ?? d.defaultZoom
        maxOutputWidth = try c.decodeIfPresent(Int.self, forKey: .maxOutputWidth) ?? d.maxOutputWidth
        maxOutputHeight = try c.decodeIfPresent(Int.self, forKey: .maxOutputHeight) ?? d.maxOutputHeight
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
    }
}

/// 1イベントに対する編集内容（字幕・ズーム・有効/無効）。
/// 動画字幕とMyST手順書は、この同じ `caption` から生成される。
public struct StepEdit: Codable, Sendable, Equatable, Identifiable {
    public var eventID: String
    public var enabled: Bool
    public var caption: String
    public var zoom: Double
    /// MyST図版にこのステップを含めるか
    public var includeInGuide: Bool

    public var id: String { eventID }

    public init(eventID: String, enabled: Bool = true, caption: String, zoom: Double, includeInGuide: Bool = true) {
        self.eventID = eventID
        self.enabled = enabled
        self.caption = caption
        self.zoom = zoom
        self.includeInGuide = includeInGuide
    }
}

/// 手動で追加した字幕（録画後に動画を見ながら任意の時刻に入れる）
public struct ManualCaption: Codable, Sendable, Equatable, Identifiable {
    public enum Placement: String, Codable, Sendable, CaseIterable {
        case bottom, top
        public var displayName: String { self == .bottom ? "下" : "上" }
    }

    public var id: String
    /// 表示開始（元動画の秒）
    public var start: Double
    /// 表示時間（秒）
    public var duration: Double
    public var text: String
    public var placement: Placement
    public var enabled: Bool
    /// 手順書（guide.md）に補足として入れるか
    public var includeInGuide: Bool

    public static let defaultDuration = 3.0
    public static let minimumDuration = 0.3

    public init(id: String = "caption-" + UUID().uuidString.prefix(8).lowercased(), start: Double,
                duration: Double = ManualCaption.defaultDuration, text: String,
                placement: Placement = .bottom, enabled: Bool = true, includeInGuide: Bool = true) {
        self.id = id
        self.start = start
        self.duration = duration
        self.text = text
        self.placement = placement
        self.enabled = enabled
        self.includeInGuide = includeInGuide
    }

    public var end: Double { start + max(Self.minimumDuration, duration) }

    public func isActive(at t: Double) -> Bool {
        enabled && t >= start && t < end && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// project.json
public struct ProjectEdits: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var title: String
    public var settings: RenderSettings
    public var steps: [StepEdit]
    /// トリミング開始（元動画の秒）。nil = 先頭
    public var trimStart: Double?
    /// トリミング終了（元動画の秒）。nil = 末尾
    public var trimEnd: Double?
    /// 手動で追加した字幕（開始時刻順とは限らない）
    public var manualCaptions: [ManualCaption] = []

    enum CodingKeys: String, CodingKey {
        case version, title, settings, steps, trimStart, trimEnd, manualCaptions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        title = try c.decode(String.self, forKey: .title)
        settings = try c.decodeIfPresent(RenderSettings.self, forKey: .settings) ?? RenderSettings()
        steps = try c.decodeIfPresent([StepEdit].self, forKey: .steps) ?? []
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart)
        trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd)
        manualCaptions = try c.decodeIfPresent([ManualCaption].self, forKey: .manualCaptions) ?? []
    }

    /// 時刻順の手動字幕
    public var sortedManualCaptions: [ManualCaption] {
        manualCaptions.sorted { $0.start < $1.start }
    }

    public init(title: String, settings: RenderSettings = RenderSettings(), steps: [StepEdit]) {
        self.version = Self.currentVersion
        self.title = title
        self.settings = settings
        self.steps = steps
    }

    /// イベント一覧から初期編集データを生成する。
    public static func makeDefault(title: String, events: [ClickEvent], settings: RenderSettings = RenderSettings()) -> ProjectEdits {
        let steps = events.map { e in
            StepEdit(eventID: e.id, enabled: true,
                     caption: CaptionGenerator.caption(for: e), zoom: settings.defaultZoom)
        }
        return ProjectEdits(title: title, settings: settings, steps: steps)
    }

    /// トリミングの最短の長さ
    public static let minimumTrimLength = 0.5

    /// 有効なトリミング範囲（元動画の秒）。範囲外の値や逆転を補正する。
    public func trimRange(duration: Double) -> ClosedRange<Double> {
        let d = max(0, duration)
        var s = min(max(0, trimStart ?? 0), d)
        var e = min(max(0, trimEnd ?? d), d)
        if e - s < Self.minimumTrimLength {
            // 短すぎる場合は終了を延ばし、それでも足りなければ開始を戻す
            e = min(d, s + Self.minimumTrimLength)
            s = max(0, e - Self.minimumTrimLength)
        }
        return s...e
    }

    public func isTrimmed(duration: Double) -> Bool {
        let r = trimRange(duration: duration)
        return r.lowerBound > 0.001 || r.upperBound < duration - 0.001
    }

    /// 最初の操作の少し前から、最後の操作の少し後までのトリミングを提案する
    /// （録画開始直後の準備と、停止操作の部分を除くため）。
    public func suggestedTrim(events: [ClickEvent], duration: Double,
                              lead: Double = 1.5, tail: Double = 2.5) -> ClosedRange<Double> {
        let steps = resolvedSteps(events: events, onlyEnabled: true)
        guard let first = steps.first, let last = steps.max(by: { $0.event.endTimeSeconds < $1.event.endTimeSeconds }) else {
            return 0...max(0, duration)
        }
        var copy = self
        copy.trimStart = max(0, first.time - lead)
        copy.trimEnd = min(duration, last.event.endTimeSeconds + tail)
        return copy.trimRange(duration: duration)
    }

    public func step(for eventID: String) -> StepEdit? {
        steps.first { $0.eventID == eventID }
    }

    /// イベントログと突き合わせ、欠けているステップを補い、存在しないイベントのステップを除く。
    public mutating func reconcile(with events: [ClickEvent]) {
        var byID: [String: StepEdit] = [:]
        for s in steps { byID[s.eventID] = s }
        steps = events.map { e in
            byID[e.id] ?? StepEdit(eventID: e.id, caption: CaptionGenerator.caption(for: e), zoom: settings.defaultZoom)
        }
    }
}

/// レンダリングに使う、イベントと編集を結合した1ステップ。
public struct ResolvedStep: Sendable, Equatable {
    public var event: ClickEvent
    public var edit: StepEdit

    public var time: Double { event.timeSeconds }
    public var x: Double { event.xNormalized }
    public var y: Double { event.yNormalized }
}

public extension ProjectEdits {
    /// 有効なステップを時刻順で返す。
    func resolvedSteps(events: [ClickEvent], onlyEnabled: Bool = true) -> [ResolvedStep] {
        var byID: [String: StepEdit] = [:]
        for s in steps { byID[s.eventID] = s }
        return events
            .sorted { $0.timeSeconds < $1.timeSeconds }
            .compactMap { e -> ResolvedStep? in
                let edit = byID[e.id] ?? StepEdit(eventID: e.id, caption: CaptionGenerator.caption(for: e), zoom: settings.defaultZoom)
                if onlyEnabled && !edit.enabled { return nil }
                return ResolvedStep(event: e, edit: edit)
            }
    }
}
