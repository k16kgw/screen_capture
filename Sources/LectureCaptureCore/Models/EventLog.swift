import Foundation

/// 収録されたマウスイベントの種類。キー入力は扱わない。
public enum InputEventType: String, Codable, Sendable, CaseIterable {
    case leftClick
    case rightClick
    case doubleClick
    /// 文字入力の区間（キーの内容は記録せず、時刻と入力位置のみ）
    case typing

    public var displayName: String {
        switch self {
        case .leftClick: return "クリック"
        case .rightClick: return "右クリック"
        case .doubleClick: return "ダブルクリック"
        case .typing: return "文字入力"
        }
    }

    public var isClick: Bool { self != .typing }
}

/// 正規化矩形（左上原点、[0,1]）。
public struct NormalizedRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

/// クリックイベント。UIメタデータは操作説明に必要な最小限の表示用文字列のみ。
/// AXValue（入力値）・キー入力・クリップボードは保持しない。
public struct ClickEvent: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    /// 動画の先頭フレームを0とする秒数
    public var timeSeconds: Double
    public var type: InputEventType
    /// 収録ディスプレイ内の左上原点の正規化座標
    public var xNormalized: Double
    public var yNormalized: Double
    public var uiRole: String?
    public var uiSubrole: String?
    public var uiRoleDescription: String?
    public var uiTitle: String?
    public var uiDescription: String?
    public var uiHelp: String?
    /// クリックしたUI要素の範囲（取得できた場合）
    public var uiFrameNormalized: NormalizedRect?
    /// 最前面アプリ名（例: Google Chrome）
    public var appName: String?
    /// 文字入力区間の長さ（typing のみ）
    public var durationSeconds: Double?
    /// 文字入力中の入力位置（キャレット）の推移（typing のみ。座標と時刻だけ）
    public var followPoints: [CursorSample]?
    /// 文字入力の位置をどう求めたか（typing のみ）
    public var positionSource: CaretSource?

    public init(id: String, timeSeconds: Double, type: InputEventType,
                xNormalized: Double, yNormalized: Double,
                uiRole: String? = nil, uiSubrole: String? = nil, uiRoleDescription: String? = nil,
                uiTitle: String? = nil, uiDescription: String? = nil, uiHelp: String? = nil,
                uiFrameNormalized: NormalizedRect? = nil, appName: String? = nil,
                durationSeconds: Double? = nil, followPoints: [CursorSample]? = nil) {
        self.id = id
        self.timeSeconds = timeSeconds
        self.type = type
        self.xNormalized = xNormalized
        self.yNormalized = yNormalized
        self.uiRole = uiRole
        self.uiSubrole = uiSubrole
        self.uiRoleDescription = uiRoleDescription
        self.uiTitle = uiTitle
        self.uiDescription = uiDescription
        self.uiHelp = uiHelp
        self.uiFrameNormalized = uiFrameNormalized
        self.appName = appName
        self.durationSeconds = durationSeconds
        self.followPoints = followPoints
    }

    /// 操作の終了時刻（クリックは時刻そのもの、文字入力は区間の終わり）
    public var endTimeSeconds: Double { timeSeconds + (durationSeconds ?? 0) }

    public var uiMetadata: UIElementInfo {
        UIElementInfo(role: uiRole, subrole: uiSubrole, roleDescription: uiRoleDescription,
                      title: uiTitle, description: uiDescription, help: uiHelp,
                      frameNormalized: uiFrameNormalized)
    }

    public mutating func apply(_ info: UIElementInfo?) {
        uiRole = info?.role
        uiSubrole = info?.subrole
        uiRoleDescription = info?.roleDescription
        uiTitle = info?.title
        uiDescription = info?.description
        uiHelp = info?.help
        uiFrameNormalized = info?.frameNormalized
    }
}

/// Accessibility APIから取得した表示用メタデータ。
public struct UIElementInfo: Codable, Sendable, Equatable {
    public var role: String?
    public var subrole: String?
    public var roleDescription: String?
    public var title: String?
    public var description: String?
    public var help: String?
    public var frameNormalized: NormalizedRect?

    public init(role: String? = nil, subrole: String? = nil, roleDescription: String? = nil,
                title: String? = nil, description: String? = nil, help: String? = nil,
                frameNormalized: NormalizedRect? = nil) {
        self.role = role
        self.subrole = subrole
        self.roleDescription = roleDescription
        self.title = title
        self.description = description
        self.help = help
        self.frameNormalized = frameNormalized
    }
}

/// カーソル位置のサンプル（後描画用）。
public struct CursorSample: Codable, Sendable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double

    public init(t: Double, x: Double, y: Double) {
        self.t = t; self.x = x; self.y = y
    }
}

public struct PixelSize: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width; self.height = height
    }
}

/// 収録ディスプレイの情報（座標変換の根拠）。
public struct DisplayInfo: Codable, Sendable, Equatable {
    public var displayID: UInt32
    /// グローバル座標（Cocoa: 左下原点、point）でのディスプレイ枠
    public var frameX: Double
    public var frameY: Double
    public var widthPoints: Double
    public var heightPoints: Double
    /// point→pixel の倍率（Retinaで2.0など）
    public var scale: Double

    public init(displayID: UInt32, frameX: Double, frameY: Double,
                widthPoints: Double, heightPoints: Double, scale: Double) {
        self.displayID = displayID
        self.frameX = frameX
        self.frameY = frameY
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.scale = scale
    }
}

/// 収録時の権限状態（取得できなかった機能を後から確認できるように）。
public struct CapturePermissions: Codable, Sendable, Equatable {
    public var screenRecording: Bool
    public var accessibility: Bool
    public var clickMonitoring: Bool
    public init(screenRecording: Bool, accessibility: Bool, clickMonitoring: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.clickMonitoring = clickMonitoring
    }
}

/// events.json
public struct EventLog: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var captureSize: PixelSize
    /// 録画範囲（ディスプレイ全体、またはウィンドウの範囲。座標変換の基準）
    public var display: DisplayInfo?
    /// 録画対象の種類
    public var captureTarget: CaptureTargetInfo?
    /// 時刻の基準の説明。0秒 = 動画の最初の実フレーム。
    public var timeBase: String
    public var durationSeconds: Double
    public var permissions: CapturePermissions?
    public var events: [ClickEvent]
    public var cursorSamples: [CursorSample]

    public init(captureSize: PixelSize, display: DisplayInfo? = nil,
                durationSeconds: Double, permissions: CapturePermissions? = nil,
                events: [ClickEvent], cursorSamples: [CursorSample]) {
        self.version = Self.currentVersion
        self.captureSize = captureSize
        self.display = display
        self.timeBase = "firstVideoFrame"
        self.durationSeconds = durationSeconds
        self.permissions = permissions
        self.events = events
        self.cursorSamples = cursorSamples
    }
}
