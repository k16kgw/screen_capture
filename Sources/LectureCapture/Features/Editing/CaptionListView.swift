import SwiftUI
import LectureCaptureCore

/// 手動字幕の一覧と編集
struct CaptionListView: View {
    @ObservedObject var project: ProjectModel
    @FocusState private var focused: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("動画を見ながら、任意の時刻に字幕を追加できます。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    project.addCaptionAtCurrentTime()
                } label: { Label("追加", systemImage: "plus") }
                .controlSize(.small)
            }
            .padding(10)
            Divider()
            if project.edits.manualCaptions.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "captions.bubble").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("字幕はまだありません").foregroundStyle(.secondary)
                    Text("プレビューを字幕を入れたい位置で止め、［現在位置に字幕を追加］（⌘K）を押してください。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Spacer()
                }
                .padding()
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(sortedIDs, id: \.self) { id in
                            if let binding = binding(for: id) {
                                CaptionRow(caption: binding,
                                           isActive: project.activeCaptionIDs.contains(id),
                                           focused: $focused,
                                           seek: { project.seek(to: binding.wrappedValue.start) },
                                           setStart: { project.setCaptionStartToCurrent(id) },
                                           setEnd: { project.setCaptionEndToCurrent(id) },
                                           delete: { project.deleteCaption(id) })
                                    .id(id)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .onChange(of: project.focusCaptionID) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                        focused = id
                        project.focusCaptionID = nil
                    }
                    .onAppear {
                        if let id = project.focusCaptionID {
                            proxy.scrollTo(id)
                            focused = id
                            project.focusCaptionID = nil
                        }
                    }
                }
            }
        }
    }

    private var sortedIDs: [String] { project.edits.sortedManualCaptions.map(\.id) }

    private func binding(for id: String) -> Binding<ManualCaption>? {
        guard project.edits.manualCaptions.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { project.edits.manualCaptions.first { $0.id == id } ?? ManualCaption(start: 0, text: "") },
            set: { newValue in
                if let i = project.edits.manualCaptions.firstIndex(where: { $0.id == id }) {
                    project.edits.manualCaptions[i] = newValue
                }
            })
    }
}

struct CaptionRow: View {
    @Binding var caption: ManualCaption
    let isActive: Bool
    var focused: FocusState<String?>.Binding
    let seek: () -> Void
    let setStart: () -> Void
    let setEnd: () -> Void
    let delete: () -> Void

    private let secondsFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: $caption.enabled).labelsHidden().help("この字幕を表示する")
                Text(String(format: "%.1f〜%.1f 秒", caption.start, caption.end)).font(.callout.monospacedDigit())
                Picker("", selection: $caption.placement) {
                    ForEach(ManualCaption.Placement.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 80)
                .help("字幕の位置（同じ位置に自動字幕がある間は、こちらを優先して表示）")
                Spacer()
                Button(action: seek) { Image(systemName: "play.circle") }
                    .buttonStyle(.borderless).help("この字幕の位置へ移動")
                Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("削除")
            }
            TextField("字幕の文言（改行可）", text: $caption.text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .focused(focused, equals: caption.id)
            HStack(spacing: 6) {
                Text("開始").font(.caption)
                TextField("", value: $caption.start, format: secondsFormat)
                    .frame(width: 56).textFieldStyle(.roundedBorder).font(.caption.monospacedDigit())
                Button("現在位置", action: setStart).font(.caption).buttonStyle(.link)
                Text("表示").font(.caption).padding(.leading, 6)
                TextField("", value: $caption.duration, format: secondsFormat)
                    .frame(width: 48).textFieldStyle(.roundedBorder).font(.caption.monospacedDigit())
                Text("秒").font(.caption)
                Button("終了を現在位置に", action: setEnd).font(.caption).buttonStyle(.link)
                Spacer()
                Toggle("手順書", isOn: $caption.includeInGuide).toggleStyle(.checkbox).font(.caption)
                    .help("guide.md に補足（note）として入れる")
            }
        }
        .padding(.vertical, 4)
        .opacity(caption.enabled ? 1 : 0.45)
        .listRowBackground(isActive ? Color.orange.opacity(0.12) : Color.clear)
    }
}
