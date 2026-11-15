import Foundation
import ApplicationServices
import AppKit

/// クリック地点のUI要素から、操作説明に必要な最小限の表示用メタデータだけを取得する。
///
/// 取得するのはロール・サブロール・ロール説明・タイトル・説明・ヘルプ・位置/サイズのみ。
/// AXValue（入力欄の値・選択テキストなど）は取得しない。パスワード欄では名前も取得しない。
public enum AXInspector {

    public struct Hit: Sendable {
        public var info: UIElementInfo?
        public var appName: String?
        public var pid: pid_t?
    }

    /// 名前がない場合に親をたどる対象（文字や画像だけの要素）
    static let passThroughRoles: Set<String> = ["AXStaticText", "AXImage", "AXGroup", "AXUnknown", "AXGenericElement"]
    /// 操作対象として意味のあるロール
    static let actionableRoles: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton",
                                                "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXTab",
                                                "AXTextField", "AXTextArea", "AXSearchField", "AXDisclosureTriangle",
                                                "AXCell", "AXRow"]

    /// - Parameters:
    ///   - cgPoint: CGグローバル座標（左上原点、point）
    ///   - mapper: AXPosition/AXSize を正規化矩形に変換するため
    public static func inspect(cgPoint: CGPoint, mapper: CoordinateMapper?, timeout: Float = 0.3) -> Hit {
        guard AXIsProcessTrusted() else { return Hit(info: nil, appName: nil, pid: nil) }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeout)
        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(cgPoint.x), Float(cgPoint.y), &elementRef)
        guard err == .success, let element = elementRef else { return Hit(info: nil, appName: nil, pid: nil) }
        AXUIElementSetMessagingTimeout(element, timeout)

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let appName = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.localizedName : nil

        var info = read(element, mapper: mapper)
        // 名前のない文字・画像要素なら、操作可能な祖先（ボタン・リンク等）を最大4階層たどる
        if CaptionGenerator.displayName(from: info) == nil || passThroughRoles.contains(info.role ?? "") {
            var current = element
            for _ in 0..<4 {
                guard let parent: AXUIElement = copy(current, kAXParentAttribute) else { break }
                AXUIElementSetMessagingTimeout(parent, timeout)
                let pinfo = read(parent, mapper: mapper)
                if actionableRoles.contains(pinfo.role ?? "") {
                    if CaptionGenerator.displayName(from: pinfo) != nil || CaptionGenerator.displayName(from: info) == nil {
                        info = pinfo
                    }
                    break
                }
                current = parent
            }
        }
        return Hit(info: info, appName: CaptionGenerator.sanitize(appName), pid: pid > 0 ? pid : nil)
    }

    static func read(_ el: AXUIElement, mapper: CoordinateMapper?) -> UIElementInfo {
        let role: String? = copy(el, kAXRoleAttribute)
        let subrole: String? = copy(el, kAXSubroleAttribute)
        var info = UIElementInfo(role: role, subrole: subrole,
                                 roleDescription: CaptionGenerator.sanitize(copy(el, kAXRoleDescriptionAttribute)))
        // パスワード欄は名前・説明を保存しない
        if subrole != "AXSecureTextField" {
            info.title = CaptionGenerator.sanitize(copy(el, kAXTitleAttribute))
            info.description = CaptionGenerator.sanitize(copy(el, kAXDescriptionAttribute))
            info.help = CaptionGenerator.sanitize(copy(el, kAXHelpAttribute))
        }
        if let mapper, let frame = frame(of: el) {
            info.frameNormalized = mapper.normalizedRect(fromCGGlobal: frame)
        }
        return info
    }

    static func copy<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value else { return nil }
        return value as? T
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    // MARK: Chromium / Electron

    /// Chromium系ブラウザ・Electronアプリは、支援技術が接続していないとWeb内容のアクセシビリティツリーを公開しない。
    /// Chromiumが公式にサポートする `AXManualAccessibility` 属性で、そのアプリのツリー公開を有効化する。
    public static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.microsoft.edgemac", "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi",
        "com.microsoft.VSCode", "com.microsoft.teams2", "com.microsoft.teams",
    ]

    @discardableResult
    public static func enableManualAccessibilityForRunningChromiumApps() -> [String] {
        guard AXIsProcessTrusted() else { return [] }
        var enabled: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, chromiumBundleIDs.contains(id) else { continue }
            let el = AXUIElementCreateApplication(app.processIdentifier)
            if AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
                enabled.append(app.localizedName ?? id)
            }
        }
        return enabled
    }
}

// MARK: - 文字入力位置（キャレット）

/// 文字入力位置をどの方法で求めたか（events.json に保存し、編集画面に表示する）
public enum CaretSource: String, Codable, Sendable {
    /// AXSelectedTextRange + AXBoundsForRange（ネイティブの入力欄）
    case caret
    /// AXSelectedTextMarkerRange + AXBoundsForTextMarkerRange（Chrome・Safari等のWeb内容）
    case textMarker
    /// 入力欄をクリックした位置
    case click
    /// マウスポインタの位置
    case pointer

    public var displayName: String {
        switch self {
        case .caret: return "入力カーソル"
        case .textMarker: return "入力カーソル（Web）"
        case .click: return "クリック位置"
        case .pointer: return "マウス位置"
        }
    }

    public var isCaret: Bool { self == .caret || self == .textMarker }
}

public extension AXInspector {
    struct Caret: Sendable {
        /// 入力位置（CGグローバル座標）。取得できなければ nil
        public var point: CGPoint?
        public var source: CaretSource?
        public var info: UIElementInfo?
        public var appName: String?
        public var pid: pid_t?
        /// パスワード欄に入力中（この入力区間は記録しない）
        public var isSecure: Bool

        static let none = Caret(point: nil, source: nil, info: nil, appName: nil, pid: nil, isSecure: false)
    }

    /// フォーカス中の要素の入力カーソル（キャレット）の位置を求める。
    ///
    /// 1. AXSelectedTextRange → AXBoundsForRange（長さ0で矩形が返らなければ直前/直後の1文字の矩形の端）
    /// 2. AXSelectedTextMarkerRange → AXBoundsForTextMarkerRange（Web内容。祖先要素もたどる）
    /// 3. 取れなければ、入力欄をクリックした位置 → マウスポインタの位置（入力欄の中心は使わない）
    ///
    /// 入力された文字列（AXValue / AXSelectedText 等）は読まない。使うのは範囲の数値・不透明なマーカーと画面上の矩形だけ。
    /// - Parameters:
    ///   - lastClick: 直近のクリック位置（CGグローバル座標）
    ///   - pointer: 現在のマウス位置（CGグローバル座標）
    static func focusedCaret(mapper: CoordinateMapper?, lastClick: CGPoint?, pointer: CGPoint?, timeout: Float = 0.3) -> Caret {
        guard AXIsProcessTrusted() else { return .none }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeout)
        guard let focused: AXUIElement = copy(systemWide, kAXFocusedUIElementAttribute) else {
            return .none
        }
        AXUIElementSetMessagingTimeout(focused, timeout)
        var pid: pid_t = 0
        AXUIElementGetPid(focused, &pid)
        let appName = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.localizedName : nil
        let info = read(focused, mapper: mapper)
        if info.subrole == "AXSecureTextField" {
            return Caret(point: nil, source: nil, info: nil, appName: nil, pid: pid, isSecure: true)
        }
        let fieldFrame = frame(of: focused)

        var point: CGPoint?
        var source: CaretSource?
        if let r = caretRectByRange(focused), plausible(r, in: fieldFrame) {
            point = CGPoint(x: r.minX, y: r.midY); source = .caret
        } else if let r = caretRectByTextMarker(focused, timeout: timeout), plausible(r, in: fieldFrame) {
            point = CGPoint(x: r.minX, y: r.midY); source = .textMarker
        } else if let c = lastClick, fieldFrame.map({ $0.insetBy(dx: -8, dy: -8).contains(c) }) ?? true {
            point = c; source = .click
        } else if let m = pointer, fieldFrame.map({ $0.insetBy(dx: -8, dy: -8).contains(m) }) ?? true {
            point = m; source = .pointer
        } else if let c = lastClick {
            point = c; source = .click
        } else if let m = pointer {
            point = m; source = .pointer
        }
        return Caret(point: point, source: source, info: info, appName: CaptionGenerator.sanitize(appName),
                     pid: pid > 0 ? pid : nil, isSecure: false)
    }

    /// キャレット矩形として妥当か（ゼロ矩形・巨大な矩形・入力欄から大きく外れた矩形を除く）
    internal static func plausible(_ r: CGRect, in field: CGRect?) -> Bool {
        guard r.height > 1, r.height < 300, r.width < 2000, !(r.origin == .zero && r.width == 0) else { return false }
        if let f = field, f.width > 0, f.height > 0 {
            return f.insetBy(dx: -40, dy: -40).contains(CGPoint(x: r.minX, y: r.midY))
        }
        return true
    }

    private static func bounds(_ el: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let rangeValue = AXValueCreate(.cfRange, &r) else { return nil }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         rangeValue, &boundsRef) == .success,
              let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect), rect.height > 1 else { return nil }
        return rect
    }

    private static func caretRectByRange(_ el: AXUIElement) -> CGRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return nil }
        var sel = CFRange(location: 0, length: 0)
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &sel), sel.location >= 0 else { return nil }
        // 選択範囲の終端をキャレットとみなす
        let caret = sel.location + max(0, sel.length)
        if sel.length == 0, let r = bounds(el, sel), r.height > 1 {
            return r
        }
        // 直前の1文字の右端
        if caret > 0, let r = bounds(el, CFRange(location: caret - 1, length: 1)) {
            return CGRect(x: r.maxX, y: r.minY, width: 1, height: r.height)
        }
        // 直後の1文字の左端（行頭・空の欄）
        if let r = bounds(el, CFRange(location: caret, length: 1)) {
            return CGRect(x: r.minX, y: r.minY, width: 1, height: r.height)
        }
        return nil
    }

    private static func caretRectByTextMarker(_ el: AXUIElement, timeout: Float) -> CGRect? {
        // Web内容では、フォーカス要素自身または祖先（AXWebArea）がテキストマーカーに対応している
        var current: AXUIElement? = el
        for _ in 0..<12 {
            guard let node = current else { break }
            AXUIElementSetMessagingTimeout(node, timeout)
            var markerRange: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
               let markerRange {
                var boundsRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(node, "AXBoundsForTextMarkerRange" as CFString,
                                                              markerRange, &boundsRef) == .success,
                   let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() {
                    var rect = CGRect.zero
                    // swiftlint:disable:next force_cast
                    if AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect), rect.height > 1 {
                        return rect
                    }
                }
            }
            current = copy(node, kAXParentAttribute)
        }
        return nil
    }
}
