import SwiftUI
import LectureCaptureCore

struct RecordView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var rec: RecorderModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                permissionsSection
                privacyNotice
                targetSection
                controlSection
                if !rec.notes.isEmpty { notesSection }
                recentSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            await rec.refreshPermissions()
            rec.startPermissionPolling()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await rec.refreshPermissions() }
        }
    }

    // MARK: 権限

    private var permissionsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                PermissionRow(kind: .screenRecording, granted: rec.screenGranted, required: true,
                              request: { rec.requestScreenRecording() },
                              reset: { rec.resetAndRequest(.screenRecording) },
                              relaunch: rec.canRelaunch ? { rec.relaunch() } : nil) {
                    Task { await rec.refreshPermissions() }
                }
                Divider()
                PermissionRow(kind: .accessibility, granted: rec.accessibilityGranted, required: false,
                              request: { Permissions.request(.accessibility) },
                              reset: { rec.resetAndRequest(.accessibility) }) {
                    Task { await rec.refreshPermissions() }
                }
                Text("権限を変更した後、反映されない場合は LectureCapture を終了して再起動してください（macOSの仕様）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(6)
        } label: {
            Label("権限", systemImage: "lock.shield")
        }
    }

    private var privacyNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("録画前の確認").bold()
                Text("選択したディスプレイ全体（またはウィンドウの範囲）が録画されます。メール・通知・個人情報・パスワード管理画面などが映り込まないよう、不要なウィンドウを閉じ、通知を停止（集中モード）してから開始してください。キー入力やクリップボードは記録しませんが、画面に表示された内容は動画に残ります。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: 録画対象

    private var targetSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Picker("録画範囲", selection: $rec.targetMode) {
                    Text("画面全体").tag(RecorderModel.TargetMode.display)
                    Text("ウィンドウ").tag(RecorderModel.TargetMode.window)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)
                .onChange(of: rec.targetMode) { _, mode in
                    if mode == .window { Task { await rec.loadWindows() } }
                }

                if rec.targetMode == .display {
                    HStack {
                        Picker("ディスプレイ", selection: $rec.selectedDisplayID) {
                            if rec.displays.isEmpty { Text("（取得できません）").tag(CGDirectDisplayID?.none) }
                            ForEach(rec.displays) { d in Text(d.label).tag(Optional(d.id)) }
                        }
                        .frame(maxWidth: 480)
                        Button { Task { await rec.loadDisplays() } } label: { Image(systemName: "arrow.clockwise") }
                            .help("ディスプレイ一覧を再読み込み")
                    }
                } else {
                    HStack {
                        Picker("ウィンドウ", selection: $rec.selectedWindowID) {
                            if rec.windows.isEmpty { Text("（ウィンドウがありません）").tag(CGWindowID?.none) }
                            ForEach(rec.windows) { w in Text(w.label).tag(Optional(w.id)) }
                        }
                        .frame(maxWidth: 520)
                        Button { Task { await rec.loadWindows() } } label: { Image(systemName: "arrow.clockwise") }
                            .help("ウィンドウ一覧を再読み込み")
                    }
                    Toggle("録画開始時にこのウィンドウを前面に出す", isOn: $rec.bringWindowToFront)
                    Label("録画開始時のウィンドウの位置・大きさで範囲を固定します。録画中はウィンドウを動かしたり大きさを変えたりしないでください。範囲内に開いたメニューやポップアップ、上に重なった他のウィンドウも映ります。",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !rec.screenGranted {
                    Text("画面収録を許可し、LectureCapture を再起動するとディスプレイが表示されます。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let err = rec.displayLoadError, rec.displays.isEmpty {
                    Text("ディスプレイ一覧を取得できません：\(err)")
                        .font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Text("保存先")
                    Text(rec.saveDirectory.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("変更…") { rec.chooseSaveDirectory() }
                }
                TextField("プロジェクト名（空欄なら日時）", text: $rec.projectName)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                Toggle("クリックしたUI要素名を取得して字幕を生成（アクセシビリティ）", isOn: $rec.collectUIMetadata)
                Toggle("Chrome・Edge・VS Code 等の Web 内容のボタン名を取得できるようにする", isOn: $rec.enableChromiumAccessibility)
                    .disabled(!rec.collectUIMetadata)
                    .help("Chromium系アプリの公式属性 AXManualAccessibility を有効化します。")
                Toggle("文字を入力している位置にもズームする（キーの内容は記録しません・アクセシビリティが必要）", isOn: $rec.collectTyping)
                    .help("キーが押された時刻と入力カーソルの位置だけを使います。押されたキーや文字、パスワード欄での入力は記録しません。")
                Toggle("Retina解像度で録画（オフにすると point 解像度で軽量）", isOn: $rec.nativeResolution)
                Toggle("録画開始時に LectureCapture のウィンドウを隠す（停止はメニューバーから）", isOn: $rec.hideWindowOnStart)
            }
            .padding(6)
        } label: {
            Label("録画対象", systemImage: "display")
        }
    }

    // MARK: 開始・停止

    private var controlSection: some View {
        HStack(spacing: 16) {
            switch rec.state {
            case .idle:
                Button {
                    Task { await app.startRecording() }
                } label: {
                    Label("録画開始", systemImage: "record.circle").frame(minWidth: 120)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!rec.canStart)
                if !rec.screenGranted {
                    Text("画面収録の権限が必要です").foregroundStyle(.secondary)
                }
            case .starting:
                ProgressView().controlSize(.small)
                Text("開始しています…")
            case .recording:
                Button {
                    Task { await app.stopRecording() }
                } label: {
                    Label("録画停止", systemImage: "stop.circle.fill").frame(minWidth: 120)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Text("録画中 \(rec.elapsedText)").font(.title3.monospacedDigit())
                }
            case .stopping:
                ProgressView().controlSize(.small)
                Text("保存しています…")
            }
            Spacer()
            Text("⌘⇧R で開始／停止").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rec.notes, id: \.self) { n in
                Label(n, systemImage: "info.circle").font(.callout)
            }
        }
    }

    private var recentSection: some View {
        let recents = RecentProjects.list()
        return Group {
            if !recents.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(recents, id: \.self) { url in
                            HStack {
                                Image(systemName: "film")
                                Text(url.deletingPathExtension().lastPathComponent)
                                Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("開く") { app.open(bundle: ProjectBundle(url: url)); app.tab = .edit }
                            }
                        }
                    }
                    .padding(6)
                } label: {
                    Label("最近のプロジェクト", systemImage: "clock")
                }
            }
        }
    }
}

struct PermissionRow: View {
    let kind: Permissions.Kind
    let granted: Bool
    let required: Bool
    let request: () -> Void
    var reset: (() -> Void)? = nil
    var relaunch: (() -> Void)? = nil
    let recheck: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : (required ? "xmark.octagon.fill" : "exclamationmark.circle.fill"))
                .foregroundStyle(granted ? .green : (required ? .red : .orange))
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(kind.title).bold()
                    Text(granted ? "許可済み" : (required ? "未許可（必須）" : "未許可（任意）"))
                        .foregroundStyle(granted ? Color.secondary : (required ? .red : .orange))
                }
                Text(kind.purpose).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !granted {
                    HStack {
                        Button("許可をリクエスト") { request(); recheck() }
                        Button("システム設定を開く") { Permissions.openSettings(kind) }
                        if let relaunch {
                            Button("LectureCapture を再起動", action: relaunch)
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("再確認") { recheck() }
                        }
                    }
                    .controlSize(.small)
                    if let reset {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("設定でオンにしても「未許可」のままの場合は、以前のビルドの許可が残っています。")
                                .font(.caption2).foregroundStyle(.secondary)
                            Button("許可情報をリセット", action: reset).controlSize(.small)
                        }
                        .help("このアプリの許可情報だけを削除し（tccutil reset）、許可をやり直します。リセット後、設定で再度オンにしてください。")
                    }
                    Text(kind == .screenRecording
                         ? "手順：システム設定 › プライバシーとセキュリティ › 画面とシステムオーディオ収録 で LectureCapture をオンにし、［LectureCapture を再起動］を押します（許可は再起動後に有効になります）。"
                         : "手順：システム設定 › プライバシーとセキュリティ › アクセシビリティ で LectureCapture をオンにします。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}
