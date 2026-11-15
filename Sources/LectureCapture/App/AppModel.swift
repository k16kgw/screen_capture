import SwiftUI
import Combine
import AppKit
import LectureCaptureCore

struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

@MainActor
final class AppModel: ObservableObject {
    enum Tab: Hashable { case record, edit, export }

    @Published var tab: Tab = .record
    @Published var project: ProjectModel?
    @Published var alert: AppAlert?
    let recorder = RecorderModel()

    private var recorderObservation: Any?

    init() {
        // RecorderModel の変更でメニューバー表示を更新する
        recorderObservation = recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func startRecording() async {
        do {
            try await recorder.start()
        } catch {
            alert = AppAlert(title: "録画を開始できません", message: error.localizedDescription)
        }
    }

    func stopRecording() async {
        do {
            if let bundle = try await recorder.stop() {
                open(bundle: bundle)
                tab = .edit
                NSApp.activate(ignoringOtherApps: true)
            }
        } catch {
            alert = AppAlert(title: "録画の保存に失敗しました", message: error.localizedDescription)
        }
    }

    func open(bundle: ProjectBundle) {
        do {
            project?.save()
            project = try ProjectModel(bundle: bundle)
            RecentProjects.add(bundle.url)
        } catch {
            alert = AppAlert(title: "プロジェクトを開けません", message: error.localizedDescription)
        }
    }

    func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "LectureCapture プロジェクトを開く"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = recorder.saveDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension == ProjectBundle.fileExtension else {
            alert = AppAlert(title: "プロジェクトではありません", message: "拡張子 .\(ProjectBundle.fileExtension) のフォルダを選んでください。")
            return
        }
        open(bundle: ProjectBundle(url: url))
        tab = .edit
    }
}

enum RecentProjects {
    static let key = "recentProjects"
    static func list() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func add(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(10)), forKey: key)
    }
}
