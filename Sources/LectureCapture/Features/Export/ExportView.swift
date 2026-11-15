import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LectureCaptureCore

struct ExportView: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(project.bundle.name).font(.title2.bold())
                Text(project.bundle.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)

                shareWarning

                if project.isTrimmed {
                    let r = project.trimRange
                    Label(String(format: "トリミング：元動画の %.1f〜%.1f 秒（長さ %.1f 秒）を書き出します。範囲外の操作は手順書にも含めません。",
                                 r.lowerBound, r.upperBound, r.upperBound - r.lowerBound),
                          systemImage: "timeline.selection")
                        .font(.callout)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("ズーム・カーソル強調・クリック波紋・字幕を焼き込んだ H.264 / MP4 を書き出します（最大 \(project.edits.settings.maxOutputWidth)×\(project.edits.settings.maxOutputHeight)、\(project.edits.settings.fps)fps、縦横比維持）。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        destinationRow(url: project.videoDestination, choose: chooseVideoDestination)
                        stateRow(state: project.videoExport, start: project.exportVideo, cancel: project.cancelVideoExport,
                                 startTitle: "動画を書き出す")
                    }
                    .padding(6)
                } label: {
                    Label("解説動画（MP4）", systemImage: "film")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("各操作の直前のフレームに番号・矢印・枠を描いた PNG（images/step-01.png …）と、それを MyST の figure で参照する guide.md を書き出します。説明文は字幕と同じデータから作られます。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        destinationRow(url: project.guideDestination, choose: chooseGuideDestination)
                        stateRow(state: project.guideExport, start: project.exportGuide, cancel: project.cancelGuideExport,
                                 startTitle: "講義ノートを書き出す")
                    }
                    .padding(6)
                } label: {
                    Label("講義ノート（MyST + PNG）", systemImage: "doc.richtext")
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var shareWarning: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "eye.trianglebadge.exclamationmark").foregroundStyle(.orange)
            Text("外部に共有する前に、書き出した動画と画像に個人情報・学生情報・認証情報・通知などが映っていないか必ず確認してください。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func destinationRow(url: URL, choose: @escaping () -> Void) -> some View {
        HStack {
            Text("保存先")
            Text(url.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer()
            Button("変更…", action: choose)
        }
    }

    @ViewBuilder
    private func stateRow(state: TaskState, start: @escaping () -> Void, cancel: @escaping () -> Void, startTitle: String) -> some View {
        HStack(spacing: 12) {
            switch state {
            case .running(let p):
                ProgressView(value: p).frame(width: 240)
                Text("\(Int(p * 100))%").monospacedDigit()
                Button("キャンセル", action: cancel)
            default:
                Button(startTitle, action: start).buttonStyle(.borderedProminent)
            }
            switch state {
            case .done(let url):
                Label("完了", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("開く") { NSWorkspace.shared.open(url) }
            case .failed(let msg):
                Label(msg, systemImage: "xmark.octagon.fill").foregroundStyle(.red).lineLimit(3)
            default:
                EmptyView()
            }
        }
    }

    private func chooseVideoDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = project.videoDestination.deletingLastPathComponent()
        panel.nameFieldStringValue = project.videoDestination.lastPathComponent
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { project.videoDestination = url }
    }

    private func chooseGuideDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "このフォルダに書き出す"
        panel.message = "guide.md と images/ を書き出すフォルダを選択（既存の images/step-*.png は置き換えられます）"
        panel.directoryURL = project.guideDestination
        if panel.runModal() == .OK, let url = panel.url { project.guideDestination = url }
    }
}
