import Testing
import Foundation
import AVFoundation
import CoreGraphics
@testable import LectureCaptureCore

/// 録画権限なしで、合成動画＋合成イベントから実際にMP4/PNGを生成して検証する。
@Suite("レンダリング統合試験", .serialized)
struct RenderingIntegrationTests {

    static let size = PixelSize(width: 480, height: 300)
    static let duration = 12.0

    final class Fixture {
        let dir: URL
        let bundle: ProjectBundle
        let log: EventLog
        let edits: ProjectEdits
        init() async throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-it-\(UUID().uuidString)")
            bundle = try await SampleProjectGenerator.makeProject(in: dir, size: RenderingIntegrationTests.size,
                                                                  duration: RenderingIntegrationTests.duration)
            log = try bundle.loadEvents()
            edits = try bundle.loadEdits(events: log)
        }
        deinit { try? FileManager.default.removeItem(at: dir) }

        func export(_ edits: ProjectEdits, name: String) async throws -> URL {
            let url = dir.appendingPathComponent("\(name).mp4")
            _ = try await VideoExporter.export(source: bundle.sourceVideoURL, eventLog: log, edits: edits, to: url)
            return url
        }
    }

    // MARK: helpers

    static func frame(_ url: URL, at t: Double) async throws -> RGBAImage {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let cg = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
        return RGBAImage(cg)
    }

    struct RGBAImage {
        let width: Int, height: Int
        var data: [UInt8]
        init(_ cg: CGImage) {
            width = cg.width; height = cg.height
            data = [UInt8](repeating: 0, count: width * height * 4)
            let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        /// (x, y) は左上原点
        func px(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * width + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        /// 正規化領域（左上原点）の平均絶対差
        func meanDiff(_ o: RGBAImage, x0: Double = 0, y0: Double = 0, x1: Double = 1, y1: Double = 1) -> Double {
            var sum = 0, n = 0
            for y in Int(y0 * Double(height))..<Int(y1 * Double(height)) {
                for x in Int(x0 * Double(width))..<Int(x1 * Double(width)) {
                    let a = px(x, y), b = o.px(x, y)
                    sum += abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
                    n += 3
                }
            }
            return Double(sum) / Double(max(1, n))
        }
    }

    static func allOff(_ e: ProjectEdits) -> ProjectEdits {
        var e = e
        e.settings.zoomEnabled = false
        e.settings.rippleEnabled = false
        e.settings.captionsEnabled = false
        return e
    }

    // MARK: tests

    @Test func exportsPlayableNonEmptyMP4WithSameDuration() async throws {
        let f = try await Fixture()
        let r = try await VideoExporter.export(source: f.bundle.sourceVideoURL, eventLog: f.log, edits: f.edits,
                                               to: f.bundle.defaultVideoExportURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: r.url.path)
        #expect((attrs[.size] as? Int ?? 0) > 10_000)
        let asset = AVURLAsset(url: r.url)
        let d = try await asset.load(.duration).seconds
        #expect(abs(d - Self.duration) < 0.05, "duration \(d)")
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let sz = try await track.load(.naturalSize)
        #expect(Int(sz.width) == Self.size.width && Int(sz.height) == Self.size.height)
        let codec = try await track.load(.formatDescriptions).first.map { CMFormatDescriptionGetMediaSubType($0) }
        #expect(codec == kCMVideoCodecType_H264)
        #expect(r.frameCount == Int(Self.duration * 30))
        // 一時ファイルが残っていない
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.bundle.exportsURL.path).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty)
    }

    @Test func outputFrameTimesMatchSourceTimes() async throws {
        // 合成動画の緑バーは長さ = (t mod 10)/10 × 幅。演出OFFで書き出し、出力の各時刻でバー長から元の時刻を逆算する
        let f = try await Fixture()
        let url = try await f.export(Self.allOff(f.edits), name: "off")
        for t in [0.5, 3.0, 5.0, 7.5, 9.0] {
            let img = try await Self.frame(url, at: t)
            let y = Int(Double(img.height) * (1 - 0.30 - 0.0075))
            var len = 0
            for x in 0..<img.width {
                let (r, g, b) = img.px(x, y)
                if g > 140 && r < 120 && b < 140 { len = x + 1 }
            }
            let measured = Double(len) / Double(img.width) * 10
            #expect(abs(measured - t) < 2.5 / 30, "t=\(t) measured=\(measured)")
        }
    }

    @Test func effectsAreBurnedIntoMP4() async throws {
        let f = try await Fixture()
        let on = try await f.export(f.edits, name: "on")
        let off = try await f.export(Self.allOff(f.edits), name: "off")
        let t = f.log.events[0].timeSeconds + 0.2
        let a = try await Self.frame(on, at: t), b = try await Self.frame(off, at: t)
        // ズーム・字幕で画面全体が大きく異なる
        #expect(a.meanDiff(b) > 5)
        // 字幕帯（下部中央）に暗い帯がある（文字の白を避けるため行内の最小輝度で判定）
        let row = Int(Double(a.height) * 0.9)
        let darkest = (a.width * 2 / 5..<a.width * 3 / 5).map { x -> Int in let p = a.px(x, row); return p.0 + p.1 + p.2 }.min() ?? 999
        #expect(darkest < 300, "caption band darkest \(darkest)")
        // ズームなしの出力では同じ場所は明るい背景
        let (r2, g2, b2) = b.px(b.width / 2, Int(Double(b.height) * 0.9))
        #expect(r2 + g2 + b2 > 500)
    }

    @Test func editedCaptionChangesReExportedVideo() async throws {
        let f = try await Fixture()
        let before = try await f.export(f.edits, name: "before")
        var edits = f.edits
        edits.steps[0].caption = "セルを実行して結果を確認"
        try f.bundle.saveEdits(edits)
        let reloaded = try f.bundle.loadEdits(events: f.log)
        #expect(reloaded.steps[0].caption == "セルを実行して結果を確認")
        let after = try await f.export(reloaded, name: "after")
        let t = f.log.events[0].timeSeconds + 0.3
        let a = try await Self.frame(before, at: t), b = try await Self.frame(after, at: t)
        // 字幕の領域だけが変わる
        #expect(a.meanDiff(b, y0: 0.8, y1: 1.0) > 3)
        #expect(a.meanDiff(b, y0: 0.0, y1: 0.7) < 1.5)
    }

    @Test func disabledEventHasNoZoomRippleOrCaption() async throws {
        let f = try await Fixture()
        var edits = f.edits
        edits.steps[0].enabled = false
        let disabled = try await f.export(edits, name: "disabled")
        let off = try await f.export(Self.allOff(f.edits), name: "off")
        // event-001(1.0s)のみが影響する時刻（event-002の移動開始は1.8s）
        let t = f.log.events[0].timeSeconds + 0.15
        let a = try await Self.frame(disabled, at: t), b = try await Self.frame(off, at: t)
        #expect(a.meanDiff(b) < 1.5, "diff \(a.meanDiff(b))")
    }

    @Test func cornerClicksHaveNoBlackGaps() async throws {
        let f = try await Fixture()
        var edits = f.edits
        for i in edits.steps.indices { edits.steps[i].zoom = 2.5 }
        edits.settings.captionsEnabled = false
        let url = try await f.export(edits, name: "corners")
        // event-005..008 は四隅
        for e in f.log.events[4...7] {
            let img = try await Self.frame(url, at: e.timeSeconds)
            for (x, y) in [(0, 0), (img.width - 1, 0), (0, img.height - 1), (img.width - 1, img.height - 1),
                           (img.width / 2, 0), (0, img.height / 2)] {
                let (r, g, b) = img.px(x, y)
                #expect(r + g + b > 150, "\(e.id) (\(x),\(y)) = \(r),\(g),\(b)")
            }
        }
    }

    @Test func guideMarkdownAndImagesAreConsistent() async throws {
        let f = try await Fixture()
        var edits = f.edits
        edits.steps[1].includeInGuide = false
        edits.steps[2].enabled = false
        edits.steps[0].caption = "「実行」ボタン（▶）を *クリック*"
        let out = f.bundle.defaultGuideURL
        let r = try await GuideExporter.export(source: f.bundle.sourceVideoURL, eventLog: f.log, edits: edits, to: out)
        #expect(r.imageURLs.count == f.log.events.count - 2)
        let md = try String(contentsOf: r.markdownURL, encoding: .utf8)
        // guide.md から参照される画像がすべて相対パスで存在する
        let refs = md.components(separatedBy: "\n").filter { $0.hasPrefix("```{figure} ") }.map { String($0.dropFirst("```{figure} ".count)) }
        #expect(refs.count == r.imageURLs.count)
        for ref in refs {
            #expect(!ref.hasPrefix("/"))
            #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent(ref).path), "\(ref)")
            let data = try Data(contentsOf: out.appendingPathComponent(ref))
            #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))   // PNGシグネチャ
        }
        #expect(md.contains("## 1. 「実行」ボタン（▶）を \\*クリック\\*"))
        // 再出力で番号が詰められ、古い画像が残らない
        edits.steps[3].includeInGuide = false
        let r2 = try await GuideExporter.export(source: f.bundle.sourceVideoURL, eventLog: f.log, edits: edits, to: out)
        let pngs = try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("images").path).filter { $0.hasSuffix(".png") }
        #expect(pngs.count == r2.imageURLs.count)
    }

    @Test func cancellationLeavesNoPartialFile() async throws {
        let f = try await Fixture()
        let url = f.dir.appendingPathComponent("cancel.mp4")
        let task = Task {
            try await VideoExporter.export(source: f.bundle.sourceVideoURL, eventLog: f.log, edits: f.edits, to: url)
        }
        task.cancel()
        let result = await task.result
        if case .failure(let e) = result {
            #expect((e as? LectureError) == .cancelled)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        // 即座に終わってしまった場合（成功）も許容するが、ファイルは完全であること
        if case .success(let r) = result {
            #expect(r.frameCount == Int(Self.duration * 30))
        }
    }
}
