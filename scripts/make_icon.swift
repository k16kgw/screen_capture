// 白背景のアイコン画像から外側の白を透明にし、macOS標準の余白（1024中824）に配置したPNGを作る
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let src = URL(fileURLWithPath: args[1]), dst = URL(fileURLWithPath: args[2])
guard let isrc = CGImageSourceCreateWithURL(src as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(isrc, 0, nil) else { fatalError("read") }
let W = img.width, H = img.height
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
var px = [UInt8](repeating: 0, count: W * H * 4)
let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))

// 元画像がすでに透過している場合は、白の除去は行わず不透明部分の範囲だけを使う
var transparentCount = 0
for i in stride(from: 0, to: W * H, by: 7) where px[i*4+3] < 8 { transparentCount += 1 }
let alreadyTransparent = transparentCount > (W * H / 7) / 50
func isWhite(_ i: Int) -> Bool {
    if alreadyTransparent { return px[i*4+3] < 8 }
    return px[i*4] > 225 && px[i*4+1] > 225 && px[i*4+2] > 225
}
// 画像の外周から連結する白を背景とみなす（内側の白は残す）
var bg = [Bool](repeating: false, count: W * H)
var stack: [Int] = []
for x in 0..<W { stack.append(x); stack.append((H-1)*W + x) }
for y in 0..<H { stack.append(y*W); stack.append(y*W + W-1) }
while let i = stack.popLast() {
    if bg[i] || !isWhite(i) { continue }
    bg[i] = true
    let x = i % W, y = i / W
    if x > 0 { stack.append(i-1) }; if x < W-1 { stack.append(i+1) }
    if y > 0 { stack.append(i-W) }; if y < H-1 { stack.append(i+W) }
}
// 背景に接する縁（アンチエイリアス部分）は、白との混ざり具合から不透明度を求める
var minX = W, minY = H, maxX = 0, maxY = 0
for y in 0..<H { for x in 0..<W {
    let i = y*W + x
    if bg[i] { px[i*4] = 0; px[i*4+1] = 0; px[i*4+2] = 0; px[i*4+3] = 0; continue }
    if alreadyTransparent {
        if px[i*4+3] > 24 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
        continue
    }
    var nearBG = false
    for dy in -2...2 { for dx in -2...2 {
        let xx = x+dx, yy = y+dy
        if xx >= 0, xx < W, yy >= 0, yy < H, bg[yy*W+xx] { nearBG = true }
    } }
    if nearBG {
        // 外縁の青（およそ R=0）と白(255)の混合：alpha = 1 - R/255
        let r = Double(px[i*4])
        let a = max(0, min(1, (255 - r) / 250))
        let blue: (Double, Double, Double) = (3, 101, 186)
        px[i*4] = UInt8(blue.0 * a); px[i*4+1] = UInt8(blue.1 * a); px[i*4+2] = UInt8(blue.2 * a)
        px[i*4+3] = UInt8(a * 255)
        if a < 0.05 { continue }
    }
    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
} }
let cut = ctx.makeImage()!.cropping(to: CGRect(x: minX, y: minY, width: maxX-minX+1, height: maxY-minY+1))!
print("本体の範囲: x \(minX)-\(maxX), y \(minY)-\(maxY)（\(alreadyTransparent ? "透過済みの画像" : "白背景を透明化")）")

// 1024×1024 のキャンバスの中央に 824×824 で配置（macOS アイコンの標準グリッド）
let N = 1024, body = 824.0
let out = CGContext(data: nil, width: N, height: N, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
out.interpolationQuality = .high
let s = body / Double(max(cut.width, cut.height))
let w = Double(cut.width) * s, h = Double(cut.height) * s
// 少し下にずらす（標準グリッドは上 100 / 下 100 だが影の分を考慮し中央でよい）
out.draw(cut, in: CGRect(x: (Double(N) - w) / 2, y: (Double(N) - h) / 2, width: w, height: h))
let d = CGImageDestinationCreateWithURL(dst as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, out.makeImage()!, nil)
CGImageDestinationFinalize(d)
print("書き出し: \(dst.path)")
