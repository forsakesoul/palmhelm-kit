#if canImport(SwiftUI)
import SwiftUI
import CoreGraphics
import ImageIO
import Testing
#if canImport(AppKit)
import AppKit
#endif
@testable import PalmhelmKit

// #249 第 1 步：纸感组件的度量与绘制。像素断言证明深浅两套颜色真的被解析，而不是只查度量值。
@MainActor
@Suite struct ComponentStyleTests {
    @Test func metricsMatchTheMockup() {
        let m = PalmhelmComponentMetrics.standard
        #expect(m.cardRadius == 7)
        #expect(m.controlRadius == 5)
        #expect(m.borderWidth == 1)
        #expect(m.borderWidthIncreased == 1.5)
        #expect(m.shadowOffset == 2)
        #expect(m.badgeRadius == 4)
    }

    @Test func componentsExistOnlyForThePaperFamily() {
        #expect(PalmhelmThemeTokens.tokens(.paper).components == .standard)
        for family in PalmhelmThemeFamily.allCases where family != .paper {
            #expect(PalmhelmThemeTokens.tokens(family).components == nil, "\(family) 不得拿到纸感度量")
        }
    }

    /// 把视图渲染成 RGBA 位图，返回指定点的 (r, g, b)。
    private func render<V: View>(_ view: V, width: Int, height: Int, dark: Bool) throws -> [UInt8] {
        let framed = view.frame(width: CGFloat(width), height: CGFloat(height))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 1
        var image: CGImage?
        #if canImport(AppKit)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
        #else
        image = renderer.cgImage
        #endif
        let cg = try #require(image)
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buf
    }

    private func pixel(_ buf: [UInt8], width: Int, x: Int, y: Int) -> (Int, Int, Int) {
        // 位图从底部开始写入；取中心点时上下对称影响不大，这里按 CoreGraphics 原点换算。
        let i = (y * width + x) * 4
        return (Int(buf[i]), Int(buf[i + 1]), Int(buf[i + 2]))
    }

    private func near(_ c: (Int, Int, Int), _ hex: UInt32, tolerance: Int = 2) -> Bool {
        let r = Int((hex >> 16) & 0xFF), g = Int((hex >> 8) & 0xFF), b = Int(hex & 0xFF)
        return abs(c.0 - r) <= tolerance && abs(c.1 - g) <= tolerance && abs(c.2 - b) <= tolerance
    }

    @Test func paperCardResolvesLightAndDarkCardColors() throws {
        let tokens = PalmhelmThemeTokens.tokens(.paper)
        let card = Color.clear.palmhelmPaperCard(tokens: tokens)
        let size = 120
        for dark in [false, true] {
            let buf = try render(card, width: size, height: size, dark: dark)
            let c = pixel(buf, width: size, x: size / 2, y: size / 2)
            let want = dark ? tokens.dark.card : tokens.light.card
            #expect(near(c, want), "纸感卡片 \(dark ? "深色" : "浅色") 中心应为 \(String(want, radix: 16))，得到 \(c)")
        }
    }

    @Test func smallControlsAreShorterThanRegular() throws {
        let tokens = PalmhelmThemeTokens.tokens(.paper)
        func height(_ size: ControlSize) throws -> Int {
            let view = Button("按钮") {}
                .buttonStyle(PalmhelmPaperButtonStyle(role: .primary, tokens: tokens))
                .controlSize(size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage).height
        }
        let small = try height(.small)
        let regular = try height(.regular)
        #expect(small < regular, "small 的垂直内边距应小于 regular（small \(small)，regular \(regular)）")
    }

    @Test func paperButtonsRenderInBothAppearances() throws {
        let tokens = PalmhelmThemeTokens.tokens(.paper)
        let size = 160
        for dark in [false, true] {
            let primary = try render(Button("主") {}.buttonStyle(PalmhelmPaperButtonStyle(role: .primary, tokens: tokens)), width: size, height: 60, dark: dark)
            let secondary = try render(Button("次") {}.buttonStyle(PalmhelmPaperButtonStyle(role: .secondary, tokens: tokens)), width: size, height: 60, dark: dark)
            #expect(Set(stride(from: 0, to: primary.count, by: 4).map { primary[$0] }).count > 1, "主按钮必须有可见内容")
            #expect(Set(stride(from: 0, to: secondary.count, by: 4).map { secondary[$0] }).count > 1, "次按钮必须有可见内容")
        }
    }

    /// 样张（不入库）：仅当 PALMHELM_SAMPLES_DIR 存在时写出，供人工核对。
    @Test func writesPaperSamplesWhenRequested() throws {
        guard let dir = ProcessInfo.processInfo.environment["PALMHELM_SAMPLES_DIR"] else { return }
        let tokens = PalmhelmThemeTokens.tokens(.paper)
        for dark in [false, true] {
            let sample = VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button("主按钮") {}.buttonStyle(PalmhelmPaperButtonStyle(role: .primary, tokens: tokens))
                    Button("次按钮") {}.buttonStyle(PalmhelmPaperButtonStyle(role: .secondary, tokens: tokens))
                    Button("禁用") {}.buttonStyle(PalmhelmPaperButtonStyle(role: .primary, tokens: tokens)).disabled(true)
                }
                .fixedSize()
                Text("纸感卡片正文").foregroundStyle(tokens.primaryText)
            }
            .padding(16)
            .palmhelmPaperCard(tokens: tokens)
            .padding(16)
            .background(tokens.pageBackground)
            .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: sample)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw SampleError.render }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("249-paper-\(dark ? "dark" : "light").png")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw SampleError.write }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw SampleError.write }
        }
    }

    enum SampleError: Error { case render, write }
}
#endif
