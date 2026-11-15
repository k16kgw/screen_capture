import Foundation
import AVFoundation
import LectureCaptureCore
import AppKit

// LectureCapture のヘッドレスCLI。録画権限なしで、合成サンプル・MP4書き出し・MyST出力を試験する。

func usage() -> Never {
    print("""
    使い方:
      lccli sample <保存先ディレクトリ> [--name 名前] [--duration 秒] [--width px] [--height px]
      lccli export-video <project.lecturecapture> [--out 出力.mp4]
      lccli export-guide <project.lecturecapture> [--out 出力ディレクトリ]
      lccli set-caption <project.lecturecapture> <event-id> <字幕>
      lccli set-enabled <project.lecturecapture> <event-id> on|off
      lccli set-zoom <project.lecturecapture> <event-id> <倍率>
      lccli set-trim <project.lecturecapture> <開始秒|-> <終了秒|->  |  lccli set-trim <project> auto
      lccli add-caption <project.lecturecapture> <開始秒> <表示秒> <字幕> [--top] [--no-guide]
      lccli remove-caption <project.lecturecapture> <caption-id>
      lccli info <project.lecturecapture | 動画ファイル>
      lccli frame <動画ファイル> <秒> <出力.png>
      lccli record <保存先ディレクトリ> [--seconds 秒] [--window アプリ名/タイトルの一部]   ※ターミナルに画面収録の権限が必要
    """)
    exit(2)
}

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func loadProject(_ path: String) throws -> (ProjectBundle, EventLog, ProjectEdits) {
    let bundle = ProjectBundle(url: URL(fileURLWithPath: path))
    try bundle.validate()
    let log = try bundle.loadEvents()
    let edits = try bundle.loadEdits(events: log)
    return (bundle, log, edits)
}

func editStep(_ path: String, _ id: String, _ body: (inout StepEdit) -> Void) throws {
    let (bundle, _, edits0) = try loadProject(path)
    var edits = edits0
    guard let i = edits.steps.firstIndex(where: { $0.eventID == id }) else {
        throw LectureError.invalidProject("イベント \(id) がありません")
    }
    body(&edits.steps[i])
    try bundle.saveEdits(edits)
    print("更新しました: \(id) → \(edits.steps[i])")
}

func describeVideo(_ url: URL) async throws {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration).seconds
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LectureError.noVideoTrack }
    let size = try await track.load(.naturalSize)
    let fps = try await track.load(.nominalFrameRate)
    let formats = try await track.load(.formatDescriptions)
    let codec = formats.first.map { CMFormatDescriptionGetMediaSubType($0) }.map { fourCC($0) } ?? "?"
    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    print("動画: \(url.path)")
    print(String(format: "  長さ %.3f 秒 / %d×%d / %.2f fps / codec %@ / %d bytes", duration, Int(size.width), Int(size.height), fps, codec, bytes))
}

func fourCC(_ v: FourCharCode) -> String {
    let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    return String(bytes: bytes, encoding: .ascii) ?? "?"
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }

/// 実録画の試験（ターミナルに画面収録の権限が必要）。NSApplicationのランループ上で実行する。
func runRecord(_ args: [String]) -> Never {
    guard args.count >= 2 else { usage() }
    let dir = URL(fileURLWithPath: args[1])
    let seconds = Double(option("--seconds", in: args) ?? "") ?? 5
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            print("画面収録: \(Permissions.isGranted(.screenRecording) ? "許可" : "未許可") / アクセシビリティ: \(Permissions.isGranted(.accessibility) ? "許可" : "未許可")")
            let displays = try await DisplayCatalog.load()
            guard let display = displays.first(where: { $0.id == CGMainDisplayID() }) ?? displays.first else {
                throw LectureError.invalidProject("ディスプレイがありません")
            }
            var target = CaptureTarget.display(display)
            if let query = option("--window", in: args) {
                // アプリ名またはタイトルに query を含む最初のウィンドウ
                let windows = try await DisplayCatalog.loadWindows()
                guard let w = windows.first(where: { $0.appName.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) }) else {
                    print("ウィンドウ一覧:"); windows.forEach { print("  \($0.label)") }
                    throw LectureError.invalidProject("「\(query)」に一致するウィンドウがありません")
                }
                target = .window(w)
                print("録画対象: ウィンドウ \(w.label)")
            } else {
                print("録画対象: \(display.label) → \(display.pixelSize.width)×\(display.pixelSize.height) px")
            }
            var opts = RecordingOptions()
            opts.excludeOwnApp = false
            let session = try await RecordingSession(target: target, displays: displays, saveDirectory: dir, options: opts)
            print("録画範囲: \(session.region.pixelSize.width)×\(session.region.pixelSize.height) px")
            try await session.start()
            print("\(seconds) 秒録画します。この間にクリックするとイベントとして記録されます…")
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            let bundle = try await session.stop()
            session.notes.forEach { print("注記: \($0)") }
            let log = try bundle.loadEvents()
            print("保存: \(bundle.url.path)")
            print(String(format: "  長さ %.2f 秒 / クリック %d 件 / カーソルサンプル %d 件", log.durationSeconds, log.events.count, log.cursorSamples.count))
            try await describeVideo(bundle.sourceVideoURL)
            exit(0)
        } catch {
            FileHandle.standardError.write("エラー: \(error.localizedDescription)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    app.run()
    exit(0)
}

if command == "record" { runRecord(args) }

do {
    switch command {
    case "sample":
        guard args.count >= 2 else { usage() }
        let dir = URL(fileURLWithPath: args[1])
        let duration = Double(option("--duration", in: args) ?? "") ?? 12
        let w = Int(option("--width", in: args) ?? "") ?? 1440
        let h = Int(option("--height", in: args) ?? "") ?? 900
        let bundle = try await SampleProjectGenerator.makeProject(in: dir, name: option("--name", in: args) ?? "SampleTutorial",
                                                                  size: PixelSize(width: w, height: h), duration: duration)
        print("サンプルプロジェクトを作成: \(bundle.url.path)")

    case "export-video":
        guard args.count >= 2 else { usage() }
        let (bundle, log, edits) = try loadProject(args[1])
        let out = option("--out", in: args).map { URL(fileURLWithPath: $0) } ?? bundle.defaultVideoExportURL
        let start = Date()
        let r = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits, to: out) { p in
            FileHandle.standardError.write("\r進捗 \(Int(p * 100))%   ".data(using: .utf8)!)
        }
        FileHandle.standardError.write("\n".data(using: .utf8)!)
        print(String(format: "MP4を書き出しました: %@ (%d×%d, %d フレーム, %.1f 秒で処理)",
                     r.url.path, r.outputSize.width, r.outputSize.height, r.frameCount, Date().timeIntervalSince(start)))
        try await describeVideo(r.url)

    case "export-guide":
        guard args.count >= 2 else { usage() }
        let (bundle, log, edits) = try loadProject(args[1])
        let out = option("--out", in: args).map { URL(fileURLWithPath: $0) } ?? bundle.defaultGuideURL
        let r = try await GuideExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits, to: out)
        print("手順書を書き出しました: \(r.markdownURL.path)（画像 \(r.imageURLs.count) 枚）")

    case "set-caption":
        guard args.count >= 4 else { usage() }
        try editStep(args[1], args[2]) { $0.caption = args[3] }

    case "set-enabled":
        guard args.count >= 4 else { usage() }
        try editStep(args[1], args[2]) { $0.enabled = (args[3] == "on") }

    case "set-zoom":
        guard args.count >= 4, let z = Double(args[3]) else { usage() }
        try editStep(args[1], args[2]) { $0.zoom = min(max(z, ZoomRange.min), ZoomRange.max) }

    case "set-trim":
        // lccli set-trim <project> <開始秒|-> <終了秒|->   （- は先頭/末尾、auto で操作の前後に合わせる）
        guard args.count >= 3 else { usage() }
        let (bundle, log, edits0) = try loadProject(args[1])
        var edits = edits0
        if args[2] == "auto" {
            let r = edits.suggestedTrim(events: log.events, duration: log.durationSeconds)
            edits.trimStart = r.lowerBound; edits.trimEnd = r.upperBound
        } else {
            guard args.count >= 4 else { usage() }
            edits.trimStart = args[2] == "-" ? nil : Double(args[2])
            edits.trimEnd = args[3] == "-" ? nil : Double(args[3])
        }
        try bundle.saveEdits(edits)
        let r = edits.trimRange(duration: log.durationSeconds)
        print(String(format: "トリミング: %.2f 〜 %.2f 秒（長さ %.2f 秒）", r.lowerBound, r.upperBound, r.upperBound - r.lowerBound))

    case "add-caption":
        // lccli add-caption <project> <開始秒> <表示秒> <字幕> [--top] [--no-guide]
        guard args.count >= 5, let start = Double(args[2]), let dur = Double(args[3]) else { usage() }
        let (bundle, _, edits0) = try loadProject(args[1])
        var edits = edits0
        let c = ManualCaption(start: start, duration: dur, text: args[4],
                              placement: args.contains("--top") ? .top : .bottom,
                              includeInGuide: !args.contains("--no-guide"))
        edits.manualCaptions.append(c)
        try bundle.saveEdits(edits)
        print("字幕を追加しました: \(c.id) \(start)〜\(c.end) 秒「\(c.text)」")

    case "remove-caption":
        guard args.count >= 3 else { usage() }
        let (bundle, _, edits0) = try loadProject(args[1])
        var edits = edits0
        edits.manualCaptions.removeAll { $0.id == args[2] }
        try bundle.saveEdits(edits)
        print("削除しました: \(args[2])")

    case "info":
        guard args.count >= 2 else { usage() }
        let url = URL(fileURLWithPath: args[1])
        if url.pathExtension == ProjectBundle.fileExtension {
            let (bundle, log, edits) = try loadProject(args[1])
            print("プロジェクト: \(bundle.url.path)")
            print("  タイトル: \(edits.title) / 収録 \(log.captureSize.width)×\(log.captureSize.height) / \(String(format: "%.2f", log.durationSeconds)) 秒")
            print("  カーソルサンプル: \(log.cursorSamples.count)")
            for c in edits.sortedManualCaptions {
                print(String(format: "  %@ %6.2f〜%.2fs 字幕(%@)%@ 「%@」", c.id, c.start, c.end, c.placement.displayName,
                             c.enabled ? "" : " OFF", c.text))
            }
            let tr = edits.trimRange(duration: log.durationSeconds)
            print(String(format: "  トリミング: %.2f 〜 %.2f 秒%@", tr.lowerBound, tr.upperBound, edits.isTrimmed(duration: log.durationSeconds) ? "" : "（なし）"))
            for s in edits.resolvedSteps(events: log.events, onlyEnabled: false) {
                print(String(format: "  %@ %6.2fs %-11@ (%.3f, %.3f) zoom %.1f %@ 「%@」 role=%@ title=%@",
                             s.event.id, s.time, s.event.type.rawValue, s.x, s.y, s.edit.zoom,
                             s.edit.enabled ? "ON " : "OFF", s.edit.caption,
                             s.event.uiRole ?? "-", s.event.uiTitle ?? "-"))
            }
            try await describeVideo(bundle.sourceVideoURL)
        } else {
            try await describeVideo(url)
        }

    case "frame":
        // 動画から指定時刻のフレームをPNGで取り出す（焼き込み確認用）
        guard args.count >= 4, let t = Double(args[2]) else { usage() }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: args[1])))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let img = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        try GuideExporter.writePNG(img, to: URL(fileURLWithPath: args[3]))
        print("フレームを保存: \(args[3])")

    default:
        usage()
    }
} catch {
    FileHandle.standardError.write("エラー: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(1)
}
