#if canImport(SwiftUI)
import Foundation
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import PalmhelmKit

// #238 纸感加强：代码块描边。codeBorder 为 nil 时输出必须与改动前逐像素一致；非 nil 时确实在代码块边缘画出描边。
// #35：按有效像素比较而不是 PNG 字节（编码差异不算回归），失败时给出差异数、首个坐标、包围框，并把两张图与裁切写到临时目录。
@MainActor
@Suite struct MarkdownCodeBorderTests {
    private static let source = "正文\n\n```swift\nlet x = 1\n```\n"

    private struct Shot {
        let width: Int, height: Int
        let rgba: [UInt8]   // sRGB premultipliedLast，行优先
        let png: Data
        let image: CGImage
    }

    private struct Diff {
        let count: Int          // 任意通道不同的像素数
        let first: (x: Int, y: Int)
        let box: (minX: Int, minY: Int, maxX: Int, maxY: Int)
        let maxDelta: Int       // 单通道最大差
        let ones: Int           // 最大通道差恰为 1 的像素数（文字抗锯齿噪声）
        let bigs: Int           // 最大通道差 ≥ 2 的像素数（真实渲染差异）
        let bigBox: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
    }

    private func shot<V: View>(_ view: V) throws -> Shot {
        let framed = view.frame(width: 320, alignment: .leading).padding(8).background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw RenderError.render }
        return try Self.shot(of: image)
    }

    private static func shot(of image: CGImage) throws -> Shot {
        let w = image.width, h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw RenderError.render }
        return Shot(width: w, height: h, rgba: rgba, png: try encode(image), image: image)
    }

    private static func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { throw RenderError.write }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.write }
        return data as Data
    }

    /// 尺寸不同时由调用方先报；这里只比较同尺寸图。
    /// #35：Text 栅格化在并行负载下偶发单通道 ±1 的抗锯齿差异（实测 23 个像素，全在字形边缘），所以按差值分档：
    /// ±1 只计数，|Δ| ≥ 2 才是真实渲染差异。
    private func diff(_ a: Shot, _ b: Shot) -> Diff? {
        var count = 0, ones = 0, bigs = 0, maxDelta = 0, first = (x: 0, y: 0)
        var box = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1)
        var bigBox = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1)
        for y in 0..<a.height { for x in 0..<a.width {
            let o = (y * a.width + x) * 4
            if a.rgba[o..<o + 4] == b.rgba[o..<o + 4] { continue }
            let delta = (0..<4).map { abs(Int(a.rgba[o + $0]) - Int(b.rgba[o + $0])) }.max()!
            if count == 0 { first = (x, y) }
            count += 1
            maxDelta = max(maxDelta, delta)
            box = (min(box.minX, x), min(box.minY, y), max(box.maxX, x), max(box.maxY, y))
            if delta >= 2 {
                bigs += 1
                bigBox = (min(bigBox.minX, x), min(bigBox.minY, y), max(bigBox.maxX, x), max(bigBox.maxY, y))
            } else { ones += 1 }
        } }
        return count == 0 ? nil : Diff(count: count, first: first, box: box, maxDelta: maxDelta, ones: ones, bigs: bigs, bigBox: bigs > 0 ? bigBox : nil)
    }

    /// 失败时把两张原图和包围框裁切写到临时目录，返回路径说明。
    private func dump(_ a: Shot, _ b: Shot, _ d: Diff?, tag: String) -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("palmhelm-border-\(tag)-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? a.png.write(to: dir.appendingPathComponent("a.png"))
        try? b.png.write(to: dir.appendingPathComponent("b.png"))
        if let d, let ca = a.image.cropping(to: CGRect(x: d.box.minX, y: d.box.minY, width: d.box.maxX - d.box.minX + 1, height: d.box.maxY - d.box.minY + 1)),
           let cb = b.image.cropping(to: CGRect(x: d.box.minX, y: d.box.minY, width: d.box.maxX - d.box.minX + 1, height: d.box.maxY - d.box.minY + 1)) {
            try? Self.encode(ca).write(to: dir.appendingPathComponent("a-crop.png"))
            try? Self.encode(cb).write(to: dir.appendingPathComponent("b-crop.png"))
        }
        return dir.path
    }

    @Test func nilBorderRendersDeterministically() throws {
        let a = try shot(PalmhelmMarkdownText(text: Self.source, codeBorder: nil))
        let b = try shot(PalmhelmMarkdownText(text: Self.source))
        guard a.width == b.width, a.height == b.height else {
            Issue.record("尺寸不同：显式 nil \(a.width)x\(a.height)，默认 \(b.width)x\(b.height)；图：\(dump(a, b, nil, tag: "size"))")
            return
        }
        let d = diff(a, b)
        let bigs = d?.bigs ?? 0
        #expect(bigs == 0, "|Δ|≥2 的像素 \(bigs) 个，包围框 \(d?.bigBox.map { "\($0)" } ?? "-")；maxΔ \(d?.maxDelta ?? 0)，|Δ|=1 的像素 \(d?.ones ?? 0) 个，首个差异 \(d?.first ?? (0, 0))，总包围框 \(d?.box ?? (0, 0, 0, 0))；图：\(dump(a, b, d, tag: "nil"))")
        if let d, bigs == 0 { print("MarkdownCodeBorderTests: 抗锯齿 ±1 噪声 \(d.ones) 像素（不算回归）") }
        if d == nil, a.png != b.png { print("MarkdownCodeBorderTests: 像素相同但 PNG 字节不同（编码差异，不算回归）") }
    }

    @Test func settingBorderChangesTheCodeBlockEdge() throws {
        let plain = try shot(PalmhelmMarkdownText(text: Self.source))
        let bordered = try shot(PalmhelmMarkdownText(text: Self.source, codeBorder: .red))
        #expect(plain.width == bordered.width && plain.height == bordered.height)
        guard let d = diff(plain, bordered) else { Issue.record("红色描边没有改变任何像素"); return }
        // 描边是红色细线，沿代码块边缘：差异像素里要有明显的红色，且横向跨过大半个代码块，不是正文或别处的零星变化。
        var red = 0
        for y in d.box.minY...d.box.maxY { for x in d.box.minX...d.box.maxX {
            let o = (y * bordered.width + x) * 4
            let (r, g, b) = (bordered.rgba[o], bordered.rgba[o + 1], bordered.rgba[o + 2])
            if r > 180, g < 90, b < 90 { red += 1 }
        } }
        #expect(red > 0, "差异区域里没有红色像素：包围框 \(d.box)")
        #expect(d.box.maxX - d.box.minX >= bordered.width / 2, "差异没有横跨代码块：包围框 \(d.box)，图宽 \(bordered.width)")
        #expect(d.box.minY > 0 && d.box.maxY < bordered.height - 1, "差异贴到了图边缘，应在代码块内部：包围框 \(d.box)")
    }

    enum RenderError: Error { case render, write }
}
#endif
