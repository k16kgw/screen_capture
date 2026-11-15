import SwiftUI
import AppKit
import LectureCaptureCore

@MainActor
final class RecorderModel: ObservableObject {
    enum State: Equatable { case idle, starting, recording, stopping }

    enum TargetMode: String, Hashable { case display, window }

    @Published var displays: [CaptureDisplay] = []
    @Published var targetMode: TargetMode = .display
    @Published var windows: [CaptureWindow] = []
    @Published var selectedWindowID: CGWindowID?
    @Published var bringWindowToFront = true
    @Published var selectedDisplayID: CGDirectDisplayID?
    @Published var screenGranted = Permissions.isGranted(.screenRecording)
    @Published var accessibilityGranted = Permissions.isGranted(.accessibility)
    @Published var displayLoadError: String?
    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var notes: [String] = []
    @Published var projectName = ""
    @Published var collectUIMetadata = true
    @Published var collectTyping = true
    @Published var enableChromiumAccessibility = true
    @Published var hideWindowOnStart = true
    @Published var nativeResolution = true
    @Published var saveDirectory: URL {
        didSet { UserDefaults.standard.set(saveDirectory.path, forKey: "saveDirectory") }
    }

    private var session: RecordingSession?
    private var timer: Timer?
    private var pollTimer: Timer?

    var isRecording: Bool { state == .recording }
    var canStart: Bool {
        guard state == .idle && screenGranted else { return false }
        switch targetMode {
        case .display: return selectedDisplay != nil
        case .window: return selectedWindow != nil
        }
    }
    var selectedDisplay: CaptureDisplay? { displays.first { $0.id == selectedDisplayID } }
    var selectedWindow: CaptureWindow? { windows.first { $0.id == selectedWindowID } }

    /// 録画できるウィンドウ一覧を読み込む（画面収録の許可が必要）
    func loadWindows() async {
        guard Permissions.isGranted(.screenRecording) else { windows = []; return }
        do {
            windows = try await DisplayCatalog.loadWindows()
            if selectedWindow == nil { selectedWindowID = windows.first?.id }
        } catch {
            windows = []
        }
    }

    var elapsedText: String {
        let s = Int(elapsed)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    init() {
        if let path = UserDefaults.standard.string(forKey: "saveDirectory") {
            saveDirectory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            saveDirectory = movies.appendingPathComponent("LectureCapture", isDirectory: true)
        }
    }

    /// 権限を再確認する。画面収録が未許可のうちは SCShareableContent を呼ばない
    /// （呼ぶとそのたびにシステムの許可ダイアログが表示されるため）。
    func refreshPermissions() async {
        screenGranted = Permissions.isGranted(.screenRecording)
        accessibilityGranted = Permissions.isGranted(.accessibility)
        if screenGranted {
            await loadDisplays()
            if targetMode == .window { await loadWindows() }
        } else {
            displays = []
            displayLoadError = nil
        }
    }

    /// 古い許可情報を消して、許可をやり直す
    func resetAndRequest(_ kind: Permissions.Kind) {
        Permissions.resetAuthorization(kind)
        switch kind {
        case .accessibility:
            Permissions.request(.accessibility)
        case .screenRecording:
            requestScreenRecording()
        }
        Task { await refreshPermissions() }
    }

    /// 未許可のあいだ、アクセシビリティの状態を定期的に確認する（AXIsProcessTrusted は再起動なしで反映される）
    func startPermissionPolling() {
        guard pollTimer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ax = Permissions.isGranted(.accessibility)
                if ax != self.accessibilityGranted { self.accessibilityGranted = ax }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    /// ［許可をリクエスト］が押されたときだけ呼ぶ。
    /// ダイアログはOSが初回しか出さないため、2回目以降はシステム設定を開く。
    func requestScreenRecording() {
        if !Permissions.request(.screenRecording) {
            Permissions.openSettings(.screenRecording)
        }
    }

    /// .app として起動しているか（再起動ボタンの表示条件）
    var canRelaunch: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// 画面収録の許可は再起動後のプロセスにしか反映されないため、自分自身を起動し直す
    func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func loadDisplays() async {
        guard Permissions.isGranted(.screenRecording) else {
            displays = []
            return
        }
        do {
            displays = try await DisplayCatalog.load()
            displayLoadError = nil
            // SCShareableContent が成功した = 画面収録が実際に許可されている
            screenGranted = true
            if selectedDisplay == nil {
                selectedDisplayID = displays.first { $0.id == CGMainDisplayID() }?.id ?? displays.first?.id
            }
        } catch {
            displays = []
            displayLoadError = error.localizedDescription
        }
    }

    func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選択"
        panel.directoryURL = saveDirectory
        if panel.runModal() == .OK, let url = panel.url { saveDirectory = url }
    }

    func start() async throws {
        guard state == .idle else { return }
        let target: CaptureTarget
        switch targetMode {
        case .display:
            guard let display = selectedDisplay else {
                throw LectureError.invalidProject("録画対象のディスプレイを選択してください（画面収録の権限が必要です）")
            }
            target = .display(display)
        case .window:
            guard let w = selectedWindow else {
                throw LectureError.invalidProject("録画対象のウィンドウを選択してください")
            }
            // 対象のウィンドウを前面に出してから、最新の位置で範囲を決める
            if bringWindowToFront, let pid = w.pid {
                NSRunningApplication(processIdentifier: pid)?.activate()
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            guard let current = try await DisplayCatalog.currentWindow(id: w.id) else {
                throw LectureError.invalidProject("ウィンドウが見つかりません（閉じられたか、最小化されています）。一覧を更新してください。")
            }
            if displays.isEmpty { await loadDisplays() }
            target = .window(current)
        }
        state = .starting
        notes = []
        var opts = RecordingOptions()
        opts.collectUIMetadata = collectUIMetadata
        opts.collectTyping = collectTyping
        opts.enableChromiumAccessibility = enableChromiumAccessibility
        opts.nativeResolution = nativeResolution
        do {
            let name = projectName.trimmingCharacters(in: .whitespaces)
            let s = try await RecordingSession(target: target, displays: displays, saveDirectory: saveDirectory,
                                               projectName: name.isEmpty ? nil : name, options: opts)
            s.onStreamError = { [weak self] msg in
                guard let self else { return }
                self.notes.append("録画が中断されました: \(msg)")
                Task { _ = try? await self.stop() }
            }
            try await s.start()
            session = s
            notes = s.notes
            state = .recording
            elapsed = 0
            let started = Date()
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.elapsed = Date().timeIntervalSince(started) }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            if hideWindowOnStart { NSApp.hide(nil) }
        } catch {
            state = .idle
            throw error
        }
    }

    /// 停止して保存したプロジェクトを返す
    func stop() async throws -> ProjectBundle? {
        guard state == .recording, let s = session else { return nil }
        state = .stopping
        timer?.invalidate()
        timer = nil
        defer {
            state = .idle
            session = nil
            projectName = ""
        }
        let bundle = try await s.stop()
        notes = s.notes
        return bundle
    }
}
