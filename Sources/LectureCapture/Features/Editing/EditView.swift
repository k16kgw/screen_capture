import SwiftUI
import AVKit
import LectureCaptureCore

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .inline
        v.showsFrameSteppingButtons = true
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

struct EditView: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                PlayerView(player: project.player)
                    .frame(minWidth: 480, minHeight: 300)
                    .background(Color.black)
                HStack {
                    Button {
                        project.addCaptionAtCurrentTime()
                    } label: {
                        Label("現在位置に字幕を追加", systemImage: "captions.bubble")
                    }
                    .keyboardShortcut("k", modifiers: [.command])
                    .help("再生を止めた位置から字幕を追加します（⌘K）")
                    Text(String(format: "再生位置 %.1f 秒", project.currentTime))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                }
                .controlSize(.small)
                TrimBar(project: project)
                if let err = project.previewError {
                    Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.caption)
                }
                settingsBar
            }
            .padding(12)
            .frame(minWidth: 520)

            VStack(spacing: 0) {
                Picker("", selection: $project.sidePanel) {
                    Text("操作ステップ（\(project.edits.steps.count)）").tag(ProjectModel.SidePanel.steps)
                    Text("字幕（\(project.edits.manualCaptions.count)）").tag(ProjectModel.SidePanel.captions)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding([.horizontal, .top], 10)
                switch project.sidePanel {
                case .steps: StepListView(project: project)
                case .captions: CaptionListView(project: project)
                }
            }
            .frame(minWidth: 380, idealWidth: 440)
        }
    }

    private var settingsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("タイトル")
                TextField("手順書のタイトル", text: $project.edits.title).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 16) {
                Toggle("自動ズーム", isOn: $project.edits.settings.zoomEnabled)
                Toggle("クリック波紋", isOn: $project.edits.settings.rippleEnabled)
                Toggle("自動字幕", isOn: $project.edits.settings.captionsEnabled)
                    .help("操作ステップから作る字幕。手動で追加した字幕は「字幕」タブで個別にON/OFFします")
                Toggle("カーソル強調", isOn: $project.edits.settings.cursorEnabled)
                Toggle("入力位置ズーム", isOn: $project.edits.settings.typingZoomEnabled)
            }
            HStack {
                Text("既定ズーム")
                Slider(value: $project.edits.settings.defaultZoom, in: RenderSettings.zoomRange, step: 0.1).frame(width: 160)
                Text(String(format: "%.1fx", project.edits.settings.defaultZoom)).monospacedDigit()
                Button("全ステップに適用") { project.applyZoomToAll(project.edits.settings.defaultZoom) }
                Spacer()
                Text(project.isDirty ? "未保存" : "保存済み").font(.caption).foregroundStyle(.secondary)
            }
            Text("プレビューは書き出しと同じ描画処理を使用します。編集は自動で project.json に保存され、元動画は変更されません。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StepListView: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("操作ステップ（\(project.edits.steps.count)）").font(.headline)
                Spacer()
                Text(String(format: "%.1f / %.1f 秒", project.currentTime, project.duration))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()
            if project.edits.steps.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Text("クリックイベントがありません").foregroundStyle(.secondary)
                    if project.eventLog.permissions?.clickMonitoring == false {
                        Text("録画時にクリック監視を開始できませんでした。").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array($project.edits.steps.enumerated()), id: \.element.id) { index, $step in
                            if let event = project.eventsByID[step.eventID] {
                                StepRow(index: index + 1, event: event, step: $step,
                                        isActive: project.activeStepID == step.eventID,
                                        outOfRange: !project.isInTrimRange(event),
                                        seek: { project.seek(to: event.timeSeconds - 0.6) },
                                        resetCaption: { project.resetCaption(step.eventID) })
                                    .id(step.eventID)
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
    }
}

struct StepRow: View {
    let index: Int
    let event: ClickEvent
    @Binding var step: StepEdit
    let isActive: Bool
    let outOfRange: Bool
    let seek: () -> Void
    let resetCaption: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: $step.enabled).labelsHidden().help("このイベントのズーム・波紋・字幕・手順書を有効にする")
                Text("\(index)").font(.headline.monospacedDigit()).frame(minWidth: 20)
                Text(event.type == .typing
                     ? String(format: "%6.2fs〜%.1fs", event.timeSeconds, event.durationSeconds ?? 0)
                     : String(format: "%6.2fs", event.timeSeconds)).font(.callout.monospacedDigit())
                Text(event.type.displayName)
                    .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Text(String(format: "(%.2f, %.2f)", event.xNormalized, event.yNormalized))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if outOfRange {
                    Text("トリミング範囲外")
                        .font(.caption).foregroundStyle(.orange)
                        .help("動画・手順書には含まれません")
                }
                Spacer()
                Button(action: seek) { Image(systemName: "play.circle") }
                    .buttonStyle(.borderless).help("この操作の少し前へ移動")
            }
            TextField("字幕・手順の説明", text: $step.caption, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
            HStack {
                Text("ズーム").font(.caption)
                Slider(value: $step.zoom, in: RenderSettings.zoomRange, step: 0.1).frame(maxWidth: 140)
                Text(String(format: "%.1fx", step.zoom)).font(.caption.monospacedDigit())
                Spacer()
                Toggle("手順書", isOn: $step.includeInGuide).toggleStyle(.checkbox).font(.caption)
                Button("自動生成に戻す", action: resetCaption).buttonStyle(.link).font(.caption)
            }
            Text(uiSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
        .opacity(step.enabled && !outOfRange ? 1 : 0.45)
        .listRowBackground(isActive ? Color.accentColor.opacity(0.12) : Color.clear)
    }

    private var uiSummary: String {
        var parts: [String] = []
        if let a = event.appName { parts.append(a) }
        if let r = event.uiRole { parts.append(r) }
        if let n = CaptionGenerator.displayName(from: event.uiMetadata) { parts.append("「\(n)」") }
        if event.type == .typing {
            parts.append("ズーム位置：" + (event.positionSource?.displayName ?? "不明"))
        }
        return parts.isEmpty ? "UI要素：取得できませんでした" : "UI要素：" + parts.joined(separator: " / ")
    }
}
