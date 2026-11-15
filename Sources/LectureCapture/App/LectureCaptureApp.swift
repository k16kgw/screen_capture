import SwiftUI
import AppKit
import LectureCaptureCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` で .app バンドル外から起動した場合でも通常のアプリとして前面に出す
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct LectureCaptureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppModel()

    var body: some Scene {
        Window("LectureCapture", id: "main") {
            ContentView()
                .environmentObject(app)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("プロジェクトを開く…") { app.openProjectPanel() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .saveItem) {
                Button("編集内容を保存") { app.project?.save() }
                    .keyboardShortcut("s")
                    .disabled(app.project == nil)
            }
            CommandMenu("録画") {
                Button(app.recorder.isRecording ? "録画を停止" : "録画を開始") {
                    Task { await app.recorder.isRecording ? app.stopRecording() : app.startRecording() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        // 収録中であることを常に可視化し、ウィンドウを隠していても停止できるようにする
        MenuBarExtra(isInserted: .constant(true)) {
            MenuBarContent().environmentObject(app)
        } label: {
            if app.recorder.isRecording {
                Label("録画中 \(app.recorder.elapsedText)", systemImage: "record.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "video.circle")
            }
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        if app.recorder.isRecording {
            Text("● 録画中 \(app.recorder.elapsedText)")
            Button("録画を停止") { Task { await app.stopRecording() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        } else {
            Button("録画を開始") { Task { await app.startRecording() } }
                .disabled(!app.recorder.canStart)
        }
        Divider()
        Button("LectureCapture を表示") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.identifier?.rawValue == "main" || $0.title == "LectureCapture" }?.makeKeyAndOrderFront(nil)
        }
        Button("終了") { NSApp.terminate(nil) }
    }
}

struct ContentView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $app.tab) {
                Text("録画").tag(AppModel.Tab.record)
                Text("編集").tag(AppModel.Tab.edit)
                Text("書き出し").tag(AppModel.Tab.export)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch app.tab {
                case .record: RecordView(rec: app.recorder)
                case .edit:
                    if let project = app.project { EditView(project: project) } else { NoProjectView() }
                case .export:
                    if let project = app.project { ExportView(project: project) } else { NoProjectView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert(item: $app.alert) { a in
            Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text("OK")))
        }
    }
}

struct NoProjectView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("プロジェクトが開かれていません").font(.title3)
            Text("録画するか、既存のプロジェクト（.lecturecapture）を開いてください。").foregroundStyle(.secondary)
            HStack {
                Button("録画画面へ") { app.tab = .record }
                Button("プロジェクトを開く…") { app.openProjectPanel() }
            }
        }
    }
}
