import Foundation

/// 一行消息的复制源。视图构建时只读这里的布尔与映射；整条文本与块文本在动作执行时才算。
public struct MarkdownCopySource: Sendable, Equatable {
    /// 原文（整条复制与块映射都以它为准）。
    public let raw: String
    /// 显示→原文映射；只整条的入口传 `.identity`。
    public let map: DisplayOffsetMap
    public let partial: Bool
    /// 整条复制时去掉 Bridge 截断省略号（只在无展开时为真）。
    public let dropsWireEllipsis: Bool
    public let blocks: Bool

    public init(raw: String, map: DisplayOffsetMap, partial: Bool, dropsWireEllipsis: Bool, blocks: Bool) {
        self.raw = raw; self.map = map; self.partial = partial; self.dropsWireEllipsis = dropsWireEllipsis; self.blocks = blocks
    }

    /// 整条复制文本：有展开时是累计正文；无展开且截断时恰好去掉一个 wire 省略号。
    public var message: String {
        guard dropsWireEllipsis, raw.hasSuffix("…") else { return raw }
        return String(raw.dropLast())
    }

    /// 只整条的入口（不求显示文、不做映射）。
    public static func whole(_ text: String, partial: Bool = false) -> MarkdownCopySource {
        MarkdownCopySource(raw: text, map: .identity, partial: partial, dropsWireEllipsis: false, blocks: false)
    }

    /// 只整条的消息行（折叠、用户行、用户纯文本）：不求显示文、不做映射。
    public static func whole(_ item: TranscriptItem, expansion: TranscriptExpansion?) -> MarkdownCopySource {
        let f = MarkdownCopy.flags(item, expansion)
        return MarkdownCopySource(raw: expansion?.text ?? item.text, map: .identity, partial: f.partial, dropsWireEllipsis: f.dropsWireEllipsis, blocks: false)
    }

    /// 消息行的复制源：调用方传入它已取到的那一份显示文，只做字段搬运。
    public static func item(_ item: TranscriptItem, expansion: TranscriptExpansion?, shown: DisplayedText, blocks: Bool) -> MarkdownCopySource {
        let flags = MarkdownCopy.flags(item, expansion)
        return MarkdownCopySource(raw: expansion?.text ?? item.text, map: shown.map, partial: flags.partial, dropsWireEllipsis: flags.dropsWireEllipsis, blocks: blocks)
    }
}

public enum MarkdownCopy {
    public static var blockTitle: String { KitL10n.string("复制此块") }
    public static func messageTitle(partial: Bool) -> String { KitL10n.string(partial ? "复制已加载内容" : "复制整条消息") }

    static func flags(_ item: TranscriptItem, _ expansion: TranscriptExpansion?) -> (partial: Bool, dropsWireEllipsis: Bool) {
        let partial = item.truncated && !(item.continuation != nil && (expansion?.isComplete ?? false))
        return (partial, expansion == nil && item.truncated)
    }

    /// 块菜单资格（构建期调用）。恒等映射（绝大多数消息）时只做 O(1) 判断，`utf8Count` 由调用方在块循环外算一次；
    /// 映射含生成原子时才对块端点做换算与原子判定（h2 允许的例外）。
    static func blockEligible(isRule: Bool, range: Range<Int>?, source: MarkdownCopySource, displayed: String, utf8Count: Int) -> Bool {
        guard source.blocks, !source.partial, !isRule, let range else { return false }
        guard range.lowerBound >= 0, range.lowerBound < range.upperBound, range.upperBound <= utf8Count else { return false }
        if source.map.pieces.isEmpty { return true }
        guard let lo = utf16Offset(displayed, utf8: range.lowerBound), let hi = utf16Offset(displayed, utf8: range.upperBound) else { return false }
        return !splitsAtom(lo: lo, hi: hi, in: source.map)
    }

    /// 块复制文本（动作执行时调用）：显示文的 UTF-8 范围映射回原文切片，去掉一个结尾换行；代码块只取代码内容。
    /// 无法无损映射时返回 nil。
    static func blockText(displayed: String, range: Range<Int>, source: MarkdownCopySource, isCode: Bool) -> String? {
        guard range.lowerBound >= 0, range.lowerBound < range.upperBound, range.upperBound <= displayed.utf8.count else { return nil }
        guard let lo = utf16Offset(displayed, utf8: range.lowerBound), let hi = utf16Offset(displayed, utf8: range.upperBound), lo < hi else { return nil }
        guard !splitsAtom(lo: lo, hi: hi, in: source.map) else { return nil }
        let rawLo = source.map.raw(forShown: lo, edge: .start)
        let rawHi = source.map.raw(forShown: hi, edge: .end)
        let raw = source.raw
        guard rawLo >= 0, rawLo < rawHi, rawHi <= raw.utf16.count else { return nil }
        let a = raw.utf16.index(raw.utf16.startIndex, offsetBy: rawLo)
        let b = raw.utf16.index(raw.utf16.startIndex, offsetBy: rawHi)
        var bytes = Array(String(raw[a..<b]).utf8)
        if bytes.count >= 2, bytes[bytes.count - 2] == 13, bytes[bytes.count - 1] == 10 { bytes.removeLast(2) }
        else if bytes.last == 10 { bytes.removeLast() }
        let slice = String(decoding: bytes, as: UTF8.self)
        guard isCode else { return slice }
        for block in MarkdownBlock.parse(slice) { if case .code(let code, _) = block { return code } }
        return nil
    }

    /// 显示端区间的某一端严格落在生成原子内部（边界与原子外为合法）。
    private static func splitsAtom(lo: Int, hi: Int, in map: DisplayOffsetMap) -> Bool {
        map.pieces.contains { p in (lo > p.shown.lowerBound && lo < p.shown.upperBound) || (hi > p.shown.lowerBound && hi < p.shown.upperBound) }
    }

    /// 调用方须已保证 `0 <= n <= utf8 字节数`。
    private static func utf16Offset(_ s: String, utf8 n: Int) -> Int? {
        guard let i = s.utf8.index(s.utf8.startIndex, offsetBy: n).samePosition(in: s.utf16) else { return nil }
        return s.utf16.distance(from: s.utf16.startIndex, to: i)
    }
}
