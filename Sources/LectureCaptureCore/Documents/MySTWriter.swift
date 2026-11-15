import Foundation

/// MyST Markdown の生成とエスケープ。
public enum MySTWriter {

    public struct Step: Sendable, Equatable {
        public var number: Int
        public var caption: String
        public var imageRelativePath: String

        public init(number: Int, caption: String, imageRelativePath: String) {
            self.number = number
            self.caption = caption
            self.imageRelativePath = imageRelativePath
        }
    }

    /// 手順書の要素：操作ステップ、または手動字幕から作る補足
    public enum Item: Sendable, Equatable {
        case step(Step)
        case note(String)
    }

    public static func document(title: String, steps: [Step]) -> String {
        document(title: title, items: steps.map { .step($0) })
    }

    public static func document(title: String, items: [Item]) -> String {
        let slug = labelSlug(title)
        var out = "# \(escapeInline(title))\n\n"
        out += "<!-- LectureCapture で生成。説明文は project.json の字幕と共通です。 -->\n\n"
        for item in items {
            guard case .step(let s) = item else {
                if case .note(let text) = item {
                    let body = text.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .map { escapeInline($0) }
                        .joined(separator: "\n")
                    if !body.isEmpty {
                        out += "```{note}\n\(body)\n```\n\n"
                    }
                }
                continue
            }
            let nn = String(format: "%02d", s.number)
            let caption = singleLine(s.caption)
            out += "## \(s.number). \(escapeInline(caption))\n\n"
            out += escapeInline(CaptionGenerator.sentence(fromCaption: caption)) + "\n\n"
            out += "```{figure} \(s.imageRelativePath)\n"
            out += ":width: 90%\n"
            out += ":align: center\n"
            out += ":name: fig-\(slug)-step-\(nn)\n"
            out += ":alt: \(escapeOptionValue(caption))\n"
            out += "\n"
            out += escapeFigureCaption(caption) + "\n"
            out += "```\n\n"
        }
        return out
    }

    static func singleLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Markdownインライン用のエスケープ（CommonMarkのバックスラッシュエスケープ）。
    /// 日本語や全角記号はそのまま。
    public static func escapeInline(_ s: String) -> String {
        let special: Set<Character> = ["\\", "`", "*", "_", "{", "}", "[", "]", "<", ">", "#", "|", "~", "$", "!", "^"]
        var out = ""
        for ch in singleLine(s) {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        // 行頭の「1.」「-」「+」「=」がリスト・見出しと解釈されないように
        if let first = out.first, ["-", "+", "=", ":"].contains(first) {
            out = "\\" + out
        }
        if let r = out.range(of: #"^(\d+)([.)])"#, options: .regularExpression) {
            let matched = String(out[r])
            let digits = matched.dropLast()
            out.replaceSubrange(r, with: "\(digits)\\\(matched.last!)")
        }
        return out
    }

    /// figure の本文（キャプション）。行頭が ":" だとオプション扱いになるため escapeInline で処理済み。
    static func escapeFigureCaption(_ s: String) -> String {
        escapeInline(s)
    }

    /// ディレクティブのオプション値：改行を除き、バッククォートを置換
    static func escapeOptionValue(_ s: String) -> String {
        singleLine(s).replacingOccurrences(of: "`", with: "'")
    }

    /// ラベル用のASCIIスラッグ（日本語のみの場合は "lecture"）
    public static func labelSlug(_ s: String) -> String {
        let lower = s.lowercased()
        var out = ""
        var lastDash = false
        for u in lower.unicodeScalars {
            if (u >= "a" && u <= "z") || (u >= "0" && u <= "9") {
                out.unicodeScalars.append(u)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "lecture" : String(out.prefix(40))
    }
}
