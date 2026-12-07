#if canImport(SwiftUI)
import Foundation
import SwiftUI
import CoreGraphics
import ImageIO
import Testing
@testable import PalmhelmKit

// #238 纸感加强：代码块描边。codeBorder 为 nil 时输出必须与改动前逐像素一致；非 nil 时确实画出描边。
@MainActor
@Suite struct MarkdownCodeBorderTests {
    private static let source = "正文\n\n```swift\nlet x = 1\n```\n"

    private func png<V: View>(_ view: V) throws -> Data {
        let framed = view.frame(width: 320, alignment: .leading).padding(8).background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw RenderError.render }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { throw RenderError.write }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.write }
        return data as Data
    }

    @Test func nilBorderRendersDeterministically() throws {
        let a = try png(PalmhelmMarkdownText(text: Self.source, codeBorder: nil))
        let b = try png(PalmhelmMarkdownText(text: Self.source))
        #expect(a == b)
    }

    @Test func settingBorderChangesThePixels() throws {
        let plain = try png(PalmhelmMarkdownText(text: Self.source))
        let bordered = try png(PalmhelmMarkdownText(text: Self.source, codeBorder: .red))
        #expect(plain != bordered)
    }

    enum RenderError: Error { case render, write }
}
#endif
