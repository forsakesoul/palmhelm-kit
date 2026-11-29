#if canImport(SwiftUI)
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// 复制到系统剪贴板；iOS 同时发读屏播报（与阅读页「已复制全文」一致）。
public enum MarkdownClipboard {
    public static func write(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        UIAccessibility.post(notification: .announcement, argument: KitL10n.string("已复制"))
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
#endif
