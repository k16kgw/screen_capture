import Foundation
import AppKit

/// マウスクリック（左・右・ダブル）、文字入力の区間、カーソル位置を、ホスト時刻付きで記録する。
///
/// - クリック：NSEvent のグローバルモニタ
/// - 文字入力：keyDown のグローバルモニタ。**押された時刻だけ** を使い、キーコード・文字は一切参照しない。
///   入力位置はアクセシビリティのキャレット矩形から求める。パスワード欄での入力は記録しない。
/// - カーソル：60Hz で NSEvent.mouseLocation をサンプリング
/// - 自アプリ（LectureCapture）上のクリックは記録しない（グローバルモニタの仕様）
@MainActor
public final class InputMonitor {

    public struct RawClick: Sendable {
        public var hostTime: Double
        public var type: InputEventType
        /// 収録ディスプレイの正規化座標
        public var normalized: CGPoint
        public var info: UIElementInfo?
        public var appName: String?
        /// 文字入力区間の終了時刻（typing のみ）
        public var endHostTime: Double?
        /// 文字入力中のキャレット位置（typing のみ）
        public var follow: [RawCursor] = []
        /// パスワード欄などで記録しないことにした区間
        public var discarded = false
        /// 文字入力の位置の求め方
        public var positionSource: CaretSource?

        public init(hostTime: Double, type: InputEventType, normalized: CGPoint, info: UIElementInfo? = nil,
                    appName: String? = nil, endHostTime: Double? = nil, follow: [RawCursor] = [], discarded: Bool = false) {
            self.hostTime = hostTime
            self.type = type
            self.normalized = normalized
            self.info = info
            self.appName = appName
            self.endHostTime = endHostTime
            self.follow = follow
            self.discarded = discarded
        }
    }

    public struct RawCursor: Sendable {
        public var hostTime: Double
        public var normalized: CGPoint
        public init(hostTime: Double, normalized: CGPoint) {
            self.hostTime = hostTime
            self.normalized = normalized
        }
    }

    /// これより間が空いたら別の入力区間とする
    public static let typingGap = 1.5
    /// 入力中にキャレット位置を問い合わせる最短間隔
    static let caretSampleInterval = 0.4

    private let mapper: CoordinateMapper
    private let collectUIMetadata: Bool
    private let collectTyping: Bool
    private var monitor: Any?
    private var keyMonitor: Any?
    /// 進行中の入力区間（store 内のインデックス、最後のキー時刻、最後にキャレットを調べた時刻）
    private var typing: (index: Int, last: Double, lastCaret: Double)?
    /// 直近のクリック位置（CGグローバル座標）。キャレットが取れないときの入力位置に使う
    private var lastClickCG: CGPoint?
    private var timer: Timer?
    private let store = Store()
    private let axQueue = DispatchQueue(label: "InputMonitor.ax", qos: .userInitiated)
    /// NSEvent.timestamp（起動からの秒）→ ホスト時刻 への補正
    private var uptimeToHost: Double = 0
    private var lastCursor: CGPoint?

    public private(set) var isMonitoringClicks = false
    public private(set) var isMonitoringTyping = false

    public init(mapper: CoordinateMapper, collectUIMetadata: Bool, collectTyping: Bool = false) {
        self.mapper = mapper
        self.collectUIMetadata = collectUIMetadata
        self.collectTyping = collectTyping
    }

    public func start() {
        uptimeToHost = ScreenRecorder.hostTimeNow() - ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        isMonitoringClicks = monitor != nil
        // キーイベントのグローバル監視にはアクセシビリティの許可が必要
        if collectTyping && AXIsProcessTrusted() {
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                // event.keyCode / characters は参照しない。時刻と修飾キーの有無だけを渡す
                let isShortcut = !event.modifierFlags.intersection([.command, .control]).isEmpty
                let ts = event.timestamp
                MainActor.assumeIsolated { self?.handleKey(timestamp: ts, isShortcut: isShortcut) }
            }
        }
        isMonitoringTyping = keyMonitor != nil
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleCursor() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        sampleCursor()
    }

    public func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        typing = nil
        timer?.invalidate()
        timer = nil
    }

    /// AX問い合わせの完了を待ってから結果を返す
    public func collected() async -> (clicks: [RawClick], cursor: [RawCursor]) {
        await withCheckedContinuation { cont in
            axQueue.async { cont.resume(returning: ()) }
        }
        return store.snapshot()
    }

    private func sampleCursor() {
        let p = NSEvent.mouseLocation
        if let last = lastCursor, abs(last.x - p.x) < 0.5, abs(last.y - p.y) < 0.5 {
            // 動いていない場合は間引く（ただし時刻の連続性のため1秒に1回は記録）
            if let lastT = store.lastCursorTime, ScreenRecorder.hostTimeNow() - lastT < 1.0 { return }
        }
        lastCursor = p
        // 画面外（他ディスプレイ）にあるときも記録しておき、描画時に範囲外なら表示しない
        let n = CGPoint(x: (Double(p.x) - mapper.display.frameX) / mapper.display.widthPoints,
                        y: (mapper.display.frameY + mapper.display.heightPoints - Double(p.y)) / mapper.display.heightPoints)
        store.appendCursor(RawCursor(hostTime: ScreenRecorder.hostTimeNow(), normalized: n))
    }

    /// キーが押された（内容は不明・不要）。入力区間を開始または延長する。
    private func handleKey(timestamp: Double, isShortcut: Bool) {
        // ⌘/⌃ を伴うショートカットは文字入力とみなさない
        guard !isShortcut else { return }
        let host = timestamp + uptimeToHost
        let mapper = self.mapper
        let store = self.store
        let ownPID = ProcessInfo.processInfo.processIdentifier

        if let cur = typing, host - cur.last <= Self.typingGap {
            store.extendTyping(index: cur.index, to: host)
            typing = (cur.index, host, cur.lastCaret)
            if host - cur.lastCaret >= Self.caretSampleInterval {
                typing = (cur.index, host, host)
                let index = cur.index
                axQueue.async {
                    let caret = AXInspector.focusedCaret(mapper: mapper, lastClick: nil, pointer: nil)
                    // 追従は実際のキャレット位置が取れたときだけ
                    if caret.source?.isCaret == true, let p = caret.point, let n = mapper.normalized(fromCocoa: mapper.cocoa(fromCGGlobal: p)) {
                        store.appendFollow(index: index, RawCursor(hostTime: host, normalized: n))
                    }
                }
            }
            return
        }

        // 新しい入力区間。位置は暫定でカーソル位置、キャレットが取れたら置き換える
        let mouse = NSEvent.mouseLocation
        let fallback = mapper.normalized(fromCocoa: mouse) ?? CGPoint(x: 0.5, y: 0.5)
        let index = store.appendClick(RawClick(hostTime: host, type: .typing, normalized: fallback, endHostTime: host))
        typing = (index, host, host)
        let collectUI = collectUIMetadata
        let lastClick = lastClickCG
        let pointer = mapper.cgGlobal(fromCocoa: mouse)
        axQueue.async {
            let caret = AXInspector.focusedCaret(mapper: mapper, lastClick: lastClick, pointer: pointer)
            if caret.isSecure || caret.pid == ownPID {
                store.discard(index: index)
                return
            }
            var target: CGPoint?
            if let p = caret.point {
                guard let n = mapper.normalized(fromCocoa: mapper.cocoa(fromCGGlobal: p)) else {
                    // 収録ディスプレイ外での入力
                    store.discard(index: index)
                    return
                }
                target = n
            }
            store.setTypingTarget(index: index, point: target, source: target == nil ? nil : caret.source,
                                  info: collectUI ? caret.info : nil, appName: caret.appName)
        }
    }

    private func handle(_ event: NSEvent) {
        // グローバルイベントの locationInWindow はスクリーン座標（Cocoa、左下原点）
        let p = event.window == nil ? event.locationInWindow : NSEvent.mouseLocation
        let host = event.timestamp + uptimeToHost
        // クリックすると入力位置が変わり得るので、入力区間を区切る
        typing = nil
        // 収録ディスプレイ外のクリックは無視
        guard let n = mapper.normalized(fromCocoa: p) else { return }
        lastClickCG = mapper.cgGlobal(fromCocoa: p)
        let type: InputEventType
        switch event.type {
        case .rightMouseDown: type = .rightClick
        default: type = event.clickCount >= 2 ? .doubleClick : .leftClick
        }
        if event.type == .leftMouseDown && event.clickCount >= 2 {
            // ダブルクリック：直前のシングルクリックを置き換える（3回目以降は無視）
            if event.clickCount == 2 { store.promoteLastToDoubleClick(near: n, before: host) }
            return
        }
        let index = store.appendClick(RawClick(hostTime: host, type: type, normalized: n))
        store.appendCursor(RawCursor(hostTime: host, normalized: n))

        guard collectUIMetadata else { return }
        let cg = mapper.cgGlobal(fromCocoa: p)
        let mapper = self.mapper
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let store = self.store
        axQueue.async {
            let hit = AXInspector.inspect(cgPoint: cg, mapper: mapper)
            if hit.pid == ownPID { return }
            store.setInfo(index: index, info: hit.info, appName: hit.appName)
        }
    }

    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var clicks: [RawClick] = []
        private var cursor: [RawCursor] = []

        var lastCursorTime: Double? {
            lock.lock(); defer { lock.unlock() }
            return cursor.last?.hostTime
        }

        func appendClick(_ c: RawClick) -> Int {
            lock.lock(); defer { lock.unlock() }
            clicks.append(c)
            return clicks.count - 1
        }

        func appendCursor(_ c: RawCursor) {
            lock.lock(); defer { lock.unlock() }
            cursor.append(c)
        }

        func setInfo(index: Int, info: UIElementInfo?, appName: String?) {
            lock.lock(); defer { lock.unlock() }
            guard clicks.indices.contains(index) else { return }
            clicks[index].info = info
            clicks[index].appName = appName
        }

        func extendTyping(index: Int, to t: Double) {
            lock.lock(); defer { lock.unlock() }
            guard clicks.indices.contains(index) else { return }
            clicks[index].endHostTime = t
        }

        func appendFollow(index: Int, _ c: RawCursor) {
            lock.lock(); defer { lock.unlock() }
            guard clicks.indices.contains(index) else { return }
            clicks[index].follow.append(c)
        }

        func discard(index: Int) {
            lock.lock(); defer { lock.unlock() }
            guard clicks.indices.contains(index) else { return }
            clicks[index].discarded = true
        }

        func setTypingTarget(index: Int, point: CGPoint?, source: CaretSource?, info: UIElementInfo?, appName: String?) {
            lock.lock(); defer { lock.unlock() }
            guard clicks.indices.contains(index) else { return }
            if let point { clicks[index].normalized = point }
            clicks[index].positionSource = source
            clicks[index].info = info
            clicks[index].appName = appName
        }

        func promoteLastToDoubleClick(near p: CGPoint, before t: Double) {
            lock.lock(); defer { lock.unlock() }
            guard let i = clicks.lastIndex(where: { $0.type != .typing }), clicks[i].type == .leftClick,
                  t - clicks[i].hostTime < 1.0,
                  abs(clicks[i].normalized.x - p.x) < 0.02, abs(clicks[i].normalized.y - p.y) < 0.02 else { return }
            clicks[i].type = .doubleClick
        }

        func snapshot() -> ([RawClick], [RawCursor]) {
            lock.lock(); defer { lock.unlock() }
            return (clicks, cursor)
        }
    }
}

/// 生の記録（ホスト時刻）を events.json 用のイベントログ（動画時刻）に変換する。
/// 純粋関数なので、人工的なイベントを注入して試験できる。
public enum EventLogBuilder {
    public static func build(clicks: [InputMonitor.RawClick], cursor: [InputMonitor.RawCursor],
                             timeSync: TimeSync, duration: Double, captureSize: PixelSize,
                             display: DisplayInfo?, permissions: CapturePermissions?) -> EventLog {
        var events: [ClickEvent] = []
        for c in clicks.sorted(by: { $0.hostTime < $1.hostTime }) where !c.discarded {
            let t = timeSync.videoTime(fromHostTime: c.hostTime)
            guard t >= 0, t <= duration else { continue }
            var e = ClickEvent(id: String(format: "event-%03d", events.count + 1), timeSeconds: t, type: c.type,
                               xNormalized: Double(c.normalized.x), yNormalized: Double(c.normalized.y),
                               appName: c.appName)
            e.apply(c.info)
            if c.type == .typing {
                let end = min(duration, timeSync.videoTime(fromHostTime: c.endHostTime ?? c.hostTime))
                e.durationSeconds = max(0, end - t)
                let follow = c.follow
                    .map { CursorSample(t: timeSync.videoTime(fromHostTime: $0.hostTime), x: Double($0.normalized.x), y: Double($0.normalized.y)) }
                    .filter { $0.t >= t && $0.t <= end }
                    .sorted { $0.t < $1.t }
                e.followPoints = follow.isEmpty ? nil : follow
                e.positionSource = c.positionSource
            }
            events.append(e)
        }
        let samples = cursor
            .map { CursorSample(t: timeSync.videoTime(fromHostTime: $0.hostTime), x: Double($0.normalized.x), y: Double($0.normalized.y)) }
            .filter { $0.t >= -0.5 && $0.t <= duration + 0.5 }
            .sorted { $0.t < $1.t }
        return EventLog(captureSize: captureSize, display: display, durationSeconds: duration,
                        permissions: permissions, events: events, cursorSamples: samples)
    }
}
