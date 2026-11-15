import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

/// macOSの正規の権限確認・要求APIのみを使う。
public enum Permissions {
    public enum Kind: String, CaseIterable, Sendable {
        case screenRecording
        case accessibility

        public var title: String {
            switch self {
            case .screenRecording: return "画面収録"
            case .accessibility: return "アクセシビリティ"
            }
        }

        public var purpose: String {
            switch self {
            case .screenRecording:
                return "選択したディスプレイの映像を録画するために必要です。映像はこのMac内のプロジェクトフォルダにのみ保存されます。"
            case .accessibility:
                return "クリックした位置のボタン名・ロール（例：「実行」ボタン）を取得し、字幕を自動生成するために使います。入力値・パスワード・キー入力は取得しません。未許可でも録画とクリック位置の記録は継続でき、字幕は「ここをクリック」になります。"
            }
        }

        /// tccutil のサービス名
        var tccService: String {
            switch self {
            case .screenRecording: return "ScreenCapture"
            case .accessibility: return "Accessibility"
            }
        }

        var settingsURL: URL {
            switch self {
            case .screenRecording:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            case .accessibility:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            }
        }
    }

    public static func isGranted(_ kind: Kind) -> Bool {
        switch kind {
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .accessibility: return AXIsProcessTrusted()
        }
    }

    /// OSの許可ダイアログを表示する（初回のみ表示される）。
    @discardableResult
    public static func request(_ kind: Kind) -> Bool {
        switch kind {
        case .screenRecording:
            return CGRequestScreenCaptureAccess()
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
    }

    /// このアプリの許可情報だけをリセットする（`tccutil reset <service> <bundle id>`）。
    /// ad-hoc 署名のアプリを再ビルドすると、設定ではオンに見えても古い署名の許可が残って効かなくなる。
    /// その古い項目を消して、正規の許可フローをやり直すために使う。
    @discardableResult
    public static func resetAuthorization(_ kind: Kind) -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", kind.tccService, bundleID]
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    @MainActor
    public static func openSettings(_ kind: Kind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }
}
