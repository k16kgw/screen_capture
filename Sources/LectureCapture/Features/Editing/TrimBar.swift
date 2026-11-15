import SwiftUI
import LectureCaptureCore

/// 時間方向のトリミング：元動画全体のバーの上で開始・終了をドラッグして指定する。
/// 範囲外は暗く表示し、プレビューの再生も範囲内に制限する（非破壊。project.json の trimStart/trimEnd）。
struct TrimBar: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        let r = project.trimRange
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Label("トリミング", systemImage: "timeline.selection").font(.subheadline.bold())
                Text("\(fmt(r.lowerBound)) 〜 \(fmt(r.upperBound))（長さ \(fmt(r.upperBound - r.lowerBound)) / 元 \(fmt(project.duration))）")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("操作の前後に合わせる") { project.autoTrim() }
                    .help("最初の操作の1.5秒前から、最後の操作の2.5秒後までにします（録画開始直後の準備と停止操作を除く）")
                Button("リセット") { project.resetTrim() }.disabled(!project.isTrimmed)
            }
            .controlSize(.small)

            RangeTrack(duration: project.duration, start: r.lowerBound, end: r.upperBound,
                       current: project.currentTime,
                       markers: project.eventLog.events.map(\.timeSeconds),
                       captionSpans: project.edits.manualCaptions.filter(\.enabled).map { ($0.start, $0.end) },
                       onStart: { project.setTrimStart($0) },
                       onEnd: { project.setTrimEnd($0) },
                       onScrub: { project.seek(to: $0) })
                .frame(height: 34)

            HStack(spacing: 8) {
                Button("現在位置を開始に") { project.setTrimStart(project.currentTime) }
                Button("現在位置を終了に") { project.setTrimEnd(project.currentTime) }
                Divider().frame(height: 14)
                Button("開始へ") { project.seek(to: r.lowerBound) }
                Button("終了へ") { project.seek(to: max(r.lowerBound, r.upperBound - 0.05)) }
                Spacer()
                Text("書き出す動画・手順書はこの範囲だけになります。元動画は変更しません。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
    }

    private func fmt(_ t: Double) -> String {
        let t = max(0, t)
        return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}

/// 開始・終了の2つのハンドルを持つバー
struct RangeTrack: View {
    let duration: Double
    let start: Double
    let end: Double
    let current: Double
    let markers: [Double]
    var captionSpans: [(Double, Double)] = []
    let onStart: (Double) -> Void
    let onEnd: (Double) -> Void
    let onScrub: (Double) -> Void

    private let handleWidth: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width - handleWidth * 2)
            let x: (Double) -> CGFloat = { t in handleWidth + CGFloat(duration > 0 ? t / duration : 0) * w }
            let time: (CGFloat) -> Double = { px in Double(min(max(0, (px - handleWidth) / w), 1)) * duration }
            let h = geo.size.height

            ZStack(alignment: .topLeading) {
                // 全体のバー（クリック・ドラッグで再生位置を移動）
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: w, height: h - 12)
                    .offset(x: handleWidth, y: 6)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { v in onScrub(time(v.location.x)) })

                // 採用範囲
                Rectangle()
                    .fill(Color.accentColor.opacity(0.28))
                    .frame(width: max(0, x(end) - x(start)), height: h - 12)
                    .offset(x: x(start), y: 6)
                    .allowsHitTesting(false)

                // 手動字幕の表示区間
                ForEach(Array(captionSpans.enumerated()), id: \.offset) { _, span in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.orange.opacity(0.85))
                        .frame(width: max(2, x(min(span.1, duration)) - x(span.0)), height: 4)
                        .offset(x: x(span.0), y: h - 10)
                        .allowsHitTesting(false)
                }

                // 操作イベントの目印
                ForEach(Array(markers.enumerated()), id: \.offset) { _, t in
                    Rectangle()
                        .fill((t >= start && t <= end) ? Color.primary.opacity(0.55) : Color.secondary.opacity(0.35))
                        .frame(width: 1.5, height: h - 20)
                        .offset(x: x(t) - 0.75, y: 10)
                        .allowsHitTesting(false)
                }

                // 再生位置
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2, height: h)
                    .offset(x: x(current) - 1)
                    .allowsHitTesting(false)

                // 開始ハンドル
                handle(edge: .leading)
                    .offset(x: x(start) - handleWidth)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("track")).onChanged { v in onStart(time(v.location.x + handleWidth / 2)) })
                    .help("開始位置（ドラッグで調整）")

                // 終了ハンドル
                handle(edge: .trailing)
                    .offset(x: x(end))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("track")).onChanged { v in onEnd(time(v.location.x - handleWidth / 2)) })
                    .help("終了位置（ドラッグで調整）")
            }
            .coordinateSpace(name: "track")
        }
    }

    private func handle(edge: HorizontalEdge) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: edge == .leading ? 4 : 0, bottomLeadingRadius: edge == .leading ? 4 : 0,
                               bottomTrailingRadius: edge == .trailing ? 4 : 0, topTrailingRadius: edge == .trailing ? 4 : 0)
            .fill(Color.accentColor)
            .frame(width: handleWidth)
            .overlay(Capsule().fill(.white.opacity(0.9)).frame(width: 2, height: 12))
            .contentShape(Rectangle())
    }
}
