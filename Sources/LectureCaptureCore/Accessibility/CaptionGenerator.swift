import Foundation

/// UIメタデータから規則ベースで日本語の操作説明を生成する。
/// 名称が取れない場合は推測せず一般的な文言にフォールバックする。
public enum CaptionGenerator {

    public static let fallbackClick = "ここをクリック"
    public static let fallbackRightClick = "ここを右クリック"
    public static let fallbackDoubleClick = "ここをダブルクリック"

    public static func caption(for event: ClickEvent) -> String {
        caption(type: event.type, info: event.uiMetadata)
    }

    public static func caption(type: InputEventType, info: UIElementInfo?) -> String {
        let role = info?.role ?? ""
        let subrole = info?.subrole ?? ""
        let name = displayName(from: info)

        if type == .typing {
            // 入力した内容は記録しないため、場所だけを示す
            if let name {
                return isTextInput(role: role) ? "「\(name)」入力欄に入力" : "「\(name)」に入力"
            }
            return isTextInput(role: role) ? "入力欄に入力" : "ここに入力"
        }

        guard let name else {
            // 名前がない場合：入力欄だけはロールが確実なので種類を明示する
            if isTextInput(role: role) {
                switch type {
                case .leftClick: return "入力欄をクリック"
                case .rightClick: return "入力欄を右クリック"
                case .doubleClick: return "入力欄をダブルクリック"
                case .typing: return "入力欄に入力"
                }
            }
            switch type {
            case .leftClick: return fallbackClick
            case .rightClick: return fallbackRightClick
            case .doubleClick: return fallbackDoubleClick
            case .typing: return "ここに入力"
            }
        }

        let quoted = "「\(name)」"
        let noun = roleNoun(role: role, subrole: subrole)
        let target = quoted + noun

        switch type {
        case .rightClick:
            return "\(target)を右クリック"
        case .doubleClick:
            return "\(target)をダブルクリック"
        case .typing:
            return "\(target)に入力"
        case .leftClick:
            let selectRoles = ["AXMenuItem", "AXMenuBarItem"]
            if selectRoles.contains(role) || (role == "AXRadioButton" && subrole != "AXTabButton") {
                return "\(target)を選択"
            }
            return "\(target)をクリック"
        }
    }

    /// 表示名の候補（title → description → help）から最初に有効なものを選ぶ。
    public static func displayName(from info: UIElementInfo?) -> String? {
        guard let info else { return nil }
        // パスワード欄は名前も出さない（入力欄であることのみ）
        if info.subrole == "AXSecureTextField" { return nil }
        for candidate in [info.title, info.description, info.help] {
            if let s = sanitize(candidate) { return s }
        }
        return nil
    }

    static func roleNoun(role: String, subrole: String) -> String {
        if subrole == "AXTabButton" { return "タブ" }
        switch role {
        case "AXButton": return "ボタン"
        case "AXLink": return "リンク"
        case "AXMenuItem": return "メニュー項目"
        case "AXMenuBarItem", "AXMenuButton": return "メニュー"
        case "AXCheckBox": return "チェックボックス"
        case "AXRadioButton": return ""
        case "AXPopUpButton", "AXComboBox": return "ポップアップメニュー"
        case "AXTextField", "AXTextArea", "AXSearchField": return "入力欄"
        case "AXTab": return "タブ"
        default: return ""
        }
    }

    static func isTextInput(role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role)
    }

    /// 表示名の正規化：改行・連続空白を詰め、極端に長い文字列を切る。
    /// 空・意味のない文字列は nil。
    public static func sanitize(_ s: String?, maxLength: Int = 60) -> String? {
        guard let s else { return nil }
        let collapsed = s
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: "「", with: "『")
            .replacingOccurrences(of: "」", with: "』")
        // 制御文字を除去
        let cleaned = String(collapsed.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxLength {
            return String(cleaned.prefix(maxLength)) + "…"
        }
        return cleaned
    }

    /// 字幕文（体言止め）から手順書の本文（です・ます調）を作る。
    /// 字幕と本文が同じ `caption` に由来するため、文言はずれない。
    public static func sentence(fromCaption caption: String) -> String {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let verbEndings = ["クリック", "選択", "入力", "実行", "保存", "確認", "表示", "移動", "開始", "終了", "設定", "削除", "追加", "変更", "コピー", "貼り付け"]
        if verbEndings.contains(where: { trimmed.hasSuffix($0) }) {
            return trimmed + "します。"
        }
        if let last = trimmed.last, "。．.！!？?".contains(last) {
            return trimmed
        }
        return trimmed + "。"
    }
}
