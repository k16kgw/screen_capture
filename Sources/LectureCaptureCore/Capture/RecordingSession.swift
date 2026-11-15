import Foundation
import ScreenCaptureKit
import AppKit

/// 録画対象のディスプレイ（SCDisplay + NSScreen の情報）
public struct CaptureDisplay: Identifiable, @unchecked Sendable {
    public var id: CGDirectDisplayID { scDisplay.displayID }
    public let scDisplay: SCDisplay
    public let info: DisplayInfo
    public let name: String

    public var pixelSize: PixelSize {
        PixelSize(width: Int((info.widthPoints * info.scale).rounded()), height: Int((info.heightPoints * info.scale).rounded()))
    }

    public var label: String {
        "\(name)（\(Int(info.widthPoints))×\(Int(info.heightPoints)) pt, @\(info.scale.formatted())x）"
    }
}

public enum DisplayCatalog {
    /// 収録可能なディスプレイ一覧（画面収録権限が必要）
    @MainActor
    public static func load() async throws -> [CaptureDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.map { d in
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID
            }
            let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: d.width, height: d.height)
            let scale = screen?.backingScaleFactor ?? 1
            let info = DisplayInfo(displayID: d.displayID, frameX: frame.minX, frameY: frame.minY,
                                   widthPoints: frame.width, heightPoints: frame.height, scale: scale)
            return CaptureDisplay(scDisplay: d, info: info, name: screen?.localizedName ?? "Display \(d.displayID)")
        }
    }

    /// 録画できるウィンドウ一覧（通常のウィンドウのみ。自アプリ・小さすぎるもの・メニューバー等は除く）
    @MainActor
    public static func loadWindows() async throws -> [CaptureWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows
            .filter { w in
                w.isOnScreen && w.windowLayer == 0 && w.frame.width >= 160 && w.frame.height >= 120
                    && w.owningApplication != nil && w.owningApplication?.processID != ownPID
            }
            .map { CaptureWindow(scWindow: $0) }
            .sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }
    }

    /// 指定IDのウィンドウの最新状態（録画開始直前の位置取得用）
    @MainActor
    public static func currentWindow(id: CGWindowID) async throws -> CaptureWindow? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.first { $0.windowID == id }.map { CaptureWindow(scWindow: $0) }
    }

    /// 主ディスプレイ（メニューバーのあるCG座標原点）の高さ
    @MainActor
    public static var primaryDisplayHeight: Double {
        Double(NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height)
    }
}

/// 録画対象のウィンドウ
public struct CaptureWindow: Identifiable, @unchecked Sendable {
    public var id: CGWindowID { scWindow.windowID }
    public let scWindow: SCWindow
    public var appName: String { scWindow.owningApplication?.applicationName ?? "不明なアプリ" }
    public var title: String { scWindow.title ?? "" }
    public var pid: pid_t? { scWindow.owningApplication?.processID }
    /// CGグローバル座標（左上原点、point）
    public var frameCG: CGRect { scWindow.frame }

    public var label: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        let name = t.isEmpty ? appName : "\(appName) — \(t.count > 50 ? String(t.prefix(50)) + "…" : t)"
        return "\(name)（\(Int(frameCG.width))×\(Int(frameCG.height))）"
    }
}

/// 録画対象：ディスプレイ全体、またはウィンドウ
public enum CaptureTarget: @unchecked Sendable {
    case display(CaptureDisplay)
    case window(CaptureWindow)
}

public struct RecordingOptions: Sendable {
    public var collectUIMetadata = true
    /// 文字入力の区間と位置を記録する（キーの内容は記録しない）
    public var collectTyping = true
    public var enableChromiumAccessibility = true
    public var excludeOwnApp = true
    public var fps = 30
    /// Retina解像度で録画するか（falseならpoint解像度）
    public var nativeResolution = true
    public init() {}
}

/// 録画1回分（画面録画＋イベント収集）をまとめる。停止時に events.json / project.json を保存する。
@MainActor
public final class RecordingSession {
    public let bundle: ProjectBundle
    public let display: CaptureDisplay
    /// 録画範囲（ディスプレイ全体、またはウィンドウの範囲）
    public let region: CaptureRegion
    let targetInfo: CaptureTargetInfo
    private let recorder: ScreenRecorder
    private let input: InputMonitor
    private let options: RecordingOptions
    private let mapper: CoordinateMapper
    public private(set) var startedAt: Date?
    public private(set) var notes: [String] = []

    public var onStreamError: ((String) -> Void)?

    public convenience init(display: CaptureDisplay, saveDirectory: URL, projectName: String? = nil, options: RecordingOptions) async throws {
        try await self.init(target: .display(display), displays: [display], saveDirectory: saveDirectory,
                            projectName: projectName, options: options)
    }

    /// - Parameters:
    ///   - target: ディスプレイ全体、またはウィンドウ（ウィンドウは開始時の位置で範囲を固定）
    ///   - displays: ウィンドウがどのディスプレイにあるかを決めるための一覧
    public init(target: CaptureTarget, displays: [CaptureDisplay], saveDirectory: URL, projectName: String? = nil,
                options: RecordingOptions) async throws {
        let primaryHeight = DisplayCatalog.primaryDisplayHeight
        let display: CaptureDisplay
        let region: CaptureRegion
        var initialNotes: [String] = []
        switch target {
        case .display(let d):
            display = d
            region = .display(d.info)
            self.targetInfo = CaptureTargetInfo(kind: .display)
        case .window(let w):
            guard let info = CaptureRegion.displayContaining(windowFrameCG: w.frameCG, displays: displays.map(\.info),
                                                              primaryDisplayHeight: primaryHeight),
                  let d = displays.first(where: { $0.id == info.displayID }),
                  let r = CaptureRegion.window(frameCG: w.frameCG, display: d.info, primaryDisplayHeight: primaryHeight) else {
                throw LectureError.invalidProject("ウィンドウが画面上に見つかりません（最小化・別のデスクトップにある可能性があります）")
            }
            display = d
            region = r
            self.targetInfo = CaptureTargetInfo(kind: .window, appName: CaptionGenerator.sanitize(w.appName))
            if w.frameCG.width > CGFloat(r.info.widthPoints) + 1 || w.frameCG.height > CGFloat(r.info.heightPoints) + 1 {
                initialNotes.append("ウィンドウが画面からはみ出しているため、画面内の部分だけを録画します。")
            }
        }
        self.display = display
        self.region = region
        self.notes = initialNotes
        self.options = options
        self.bundle = try ProjectBundle.createUnique(in: saveDirectory, baseName: projectName ?? ProjectBundle.timestampName())
        // 座標の基準は録画範囲（ウィンドウ録画ならウィンドウの左上が原点）
        self.mapper = CoordinateMapper(display: region.info, primaryDisplayHeight: primaryHeight)

        var excluded: [SCRunningApplication] = []
        if options.excludeOwnApp {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            excluded = content.applications.filter { $0.processID == ownPID }
        }
        var size = region.pixelSize
        if !options.nativeResolution {
            size = CaptureRegion.evenSize(width: region.info.widthPoints, height: region.info.heightPoints)
        }
        self.recorder = ScreenRecorder(display: display.scDisplay, excludingApplications: excluded,
                                       pixelSize: size, outputURL: bundle.sourceVideoURL, fps: options.fps,
                                       sourceRect: region.sourceRect)
        let axOK = Permissions.isGranted(.accessibility)
        self.input = InputMonitor(mapper: mapper, collectUIMetadata: options.collectUIMetadata && axOK,
                                  collectTyping: options.collectTyping && axOK)
        if (options.collectUIMetadata || options.collectTyping) && !axOK {
            notes.append("アクセシビリティが未許可のため、UI要素名と文字入力の位置は取得しません（字幕は「ここをクリック」になり、入力位置へのズームは行いません）。")
        }
    }

    public func start() async throws {
        if options.enableChromiumAccessibility && options.collectUIMetadata && Permissions.isGranted(.accessibility) {
            let apps = AXInspector.enableManualAccessibilityForRunningChromiumApps()
            if !apps.isEmpty { notes.append("Web内容のアクセシビリティを有効化: \(apps.joined(separator: ", "))") }
        }
        recorder.onStreamError = { [weak self] msg in
            Task { @MainActor in self?.onStreamError?(msg) }
        }
        // イベント収集を先に開始（最初のフレームより前のクリックは後で除外される）
        input.start()
        do {
            try await recorder.start()
        } catch {
            input.stop()
            try? FileManager.default.removeItem(at: bundle.url)
            throw error
        }
        startedAt = Date()
        if !input.isMonitoringClicks {
            notes.append("クリック監視を開始できませんでした。カーソル位置のみ記録します。")
        }
    }

    /// 停止して保存する。録画が異常終了していても、可能な限りデータを確定する。
    public func stop() async throws -> ProjectBundle {
        let result = await recorder.stop()
        input.stop()
        let (clicks, cursor) = await input.collected()
        if result.frameCount == 0 {
            throw LectureError.writerFailed(result.error ?? "映像を記録できませんでした")
        }
        var log = EventLogBuilder.build(
            clicks: clicks, cursor: cursor,
            timeSync: TimeSync(firstFrameHostTime: result.firstFrameHostTime),
            duration: result.duration, captureSize: result.size, display: region.info,
            permissions: CapturePermissions(screenRecording: true,
                                            accessibility: Permissions.isGranted(.accessibility),
                                            clickMonitoring: input.isMonitoringClicks))
        log.captureTarget = targetInfo
        try bundle.saveEvents(log)
        try bundle.saveEdits(ProjectEdits.makeDefault(title: bundle.name, events: log.events))
        if let err = result.error { notes.append("録画中のエラー: \(err)") }
        return bundle
    }
}
