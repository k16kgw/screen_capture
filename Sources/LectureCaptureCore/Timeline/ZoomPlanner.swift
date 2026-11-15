import Foundation

/// 仮想カメラ。scale倍で、正規化座標 (cx, cy) を中心に表示する。
public struct Camera: Sendable, Equatable {
    public var scale: Double
    public var cx: Double
    public var cy: Double

    public init(scale: Double, cx: Double, cy: Double) {
        self.scale = scale; self.cx = cx; self.cy = cy
    }

    public static let identity = Camera(scale: 1, cx: 0.5, cy: 0.5)

    /// 表示領域が [0,1] からはみ出さないように中心を制約する。
    public func clamped() -> Camera {
        let s = max(1.0, scale)
        let half = 0.5 / s
        return Camera(scale: s,
                      cx: min(max(cx, half), 1 - half),
                      cy: min(max(cy, half), 1 - half))
    }

    /// 表示領域（正規化、左上原点）
    public var viewport: NormalizedRect {
        let c = clamped()
        let w = 1 / c.scale
        return NormalizedRect(x: c.cx - w / 2, y: c.cy - w / 2, width: w, height: w)
    }

    /// 正規化座標の点が表示領域の内側（marginは表示領域幅に対する比率）にあるか
    public func contains(x: Double, y: Double, margin: Double) -> Bool {
        let v = viewport
        let mx = v.width * margin, my = v.height * margin
        return x >= v.x + mx && x <= v.x + v.width - mx && y >= v.y + my && y <= v.y + v.height - my
    }

    /// ソースの正規化座標 → 出力フレーム内の正規化座標
    public func project(x: Double, y: Double) -> (x: Double, y: Double) {
        let v = viewport
        return ((x - v.x) / v.width, (y - v.y) / v.height)
    }
}

public struct ZoomPlannerParameters: Sendable, Equatable {
    /// ズーム／パン移動にかける時間
    public var moveDuration: Double = 0.8
    /// クリックの何秒前に移動を完了させるか
    public var arriveBefore: Double = 0.15
    /// 最後のクリック後に拡大を保つ時間
    public var hold: Double = 2.0
    /// ズームアウトにかける時間
    public var zoomOutDuration: Double = 0.9
    /// 連続クリック時、表示領域のこの余白内ならカメラを動かさない
    public var stayMargin: Double = 0.15
    /// 移動の最短時間（連続クリック時）
    public var minMoveDuration: Double = 0.3

    public init() {}
}

/// クリック時刻・位置からズームのキーフレームを計画する。
public struct ZoomPlan: Sendable, Equatable {
    public struct Keyframe: Sendable, Equatable {
        public var time: Double
        public var camera: Camera
    }

    public private(set) var keyframes: [Keyframe]

    public init(keyframes: [Keyframe]) {
        self.keyframes = keyframes
    }

    public static let none = ZoomPlan(keyframes: [Keyframe(time: 0, camera: .identity)])

    /// カメラが向かう目標点。クリック1回、または文字入力中のキャレット位置1つに対応する。
    struct Target {
        var time: Double
        var x: Double
        var y: Double
        var zoom: Double
        /// この時刻までは拡大を保つ
        var holdUntil: Double
    }

    /// クリックと文字入力区間を目標点の列に展開する。
    /// 文字入力は、開始位置への移動＋入力中のキャレット位置への追従（表示範囲外に出たときだけパン）になる。
    static func targets(from steps: [ResolvedStep], hold: Double, includeTyping: Bool) -> [Target] {
        var out: [Target] = []
        for s in steps {
            if s.event.type == .typing {
                guard includeTyping else { continue }
                let end = s.event.endTimeSeconds
                let holdUntil = end + hold * 0.6
                out.append(Target(time: s.time, x: s.x, y: s.y, zoom: s.edit.zoom, holdUntil: holdUntil))
                for f in s.event.followPoints ?? [] where f.t > s.time && f.t <= end {
                    out.append(Target(time: f.t, x: f.x, y: f.y, zoom: s.edit.zoom, holdUntil: holdUntil))
                }
            } else {
                out.append(Target(time: s.time, x: s.x, y: s.y, zoom: s.edit.zoom, holdUntil: s.time + hold))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    public static func make(steps: [ResolvedStep], duration: Double, enabled: Bool,
                            includeTyping: Bool = true,
                            parameters p: ZoomPlannerParameters = ZoomPlannerParameters()) -> ZoomPlan {
        guard enabled else { return .none }
        var kfs: [Keyframe] = [Keyframe(time: 0, camera: .identity)]
        var current = Camera.identity
        var lastKeyTime = 0.0
        var holdEnd = 0.0
        var zoomed = false

        func add(_ t: Double, _ c: Camera) {
            let tt = max(t, lastKeyTime)
            if let last = kfs.last, abs(last.time - tt) < 1e-6 {
                kfs[kfs.count - 1] = Keyframe(time: tt, camera: c)
            } else {
                kfs.append(Keyframe(time: tt, camera: c))
            }
            lastKeyTime = tt
        }

        for target in targets(from: steps, hold: p.hold, includeTyping: includeTyping) {
            let t = target.time
            let z = min(max(target.zoom, ZoomRange.min), ZoomRange.max)
            let cam = (z <= 1.001) ? Camera.identity : Camera(scale: z, cx: target.x, cy: target.y).clamped()

            let desiredStart = t - p.moveDuration
            if zoomed && desiredStart <= holdEnd + p.zoomOutDuration {
                // 拡大中に次の目標：ズームアウトせずに続ける
                if abs(cam.scale - current.scale) < 0.05 && current.contains(x: target.x, y: target.y, margin: p.stayMargin) {
                    // 表示領域内なら揺らさない（近接イベントをまとめる）
                    holdEnd = max(holdEnd, target.holdUntil)
                    continue
                }
                let start = max(lastKeyTime, min(desiredStart, holdEnd))
                add(start, current)
                let arrive = max(start + p.minMoveDuration, t - p.arriveBefore)
                add(arrive, cam)
            } else {
                if zoomed {
                    // 前のまとまりを閉じる
                    add(holdEnd, current)
                    add(holdEnd + p.zoomOutDuration, .identity)
                    current = .identity
                }
                let start = max(lastKeyTime, desiredStart)
                add(start, current)
                let arrive = max(start + p.minMoveDuration, t - p.arriveBefore)
                add(arrive, cam)
            }
            current = cam
            zoomed = cam.scale > 1.001
            holdEnd = max(lastKeyTime, target.holdUntil)
        }
        if zoomed {
            let end = min(holdEnd, max(lastKeyTime, duration - p.zoomOutDuration))
            add(end, current)
            add(end + p.zoomOutDuration, .identity)
        }
        return ZoomPlan(keyframes: kfs)
    }

    /// 時刻tのカメラ（ease-in-out補間、常に画面内に制約）
    public func camera(at t: Double) -> Camera {
        guard let first = keyframes.first else { return .identity }
        if t <= first.time { return first.camera.clamped() }
        for i in 0..<(keyframes.count - 1) {
            let a = keyframes[i], b = keyframes[i + 1]
            if t >= a.time && t <= b.time {
                let span = b.time - a.time
                let u = span > 0 ? (t - a.time) / span : 1
                let e = Easing.easeInOut(u)
                let c = Camera(scale: a.camera.scale + (b.camera.scale - a.camera.scale) * e,
                               cx: a.camera.cx + (b.camera.cx - a.camera.cx) * e,
                               cy: a.camera.cy + (b.camera.cy - a.camera.cy) * e)
                return c.clamped()
            }
        }
        return keyframes[keyframes.count - 1].camera.clamped()
    }
}

public enum ZoomRange {
    public static let min = 1.0
    public static let max = 2.5
}

public enum Easing {
    /// 3次のease-in-out（smootherstepより穏やか）
    public static func easeInOut(_ u: Double) -> Double {
        let x = min(max(u, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    public static func easeOut(_ u: Double) -> Double {
        let x = min(max(u, 0), 1)
        return 1 - pow(1 - x, 3)
    }
}
