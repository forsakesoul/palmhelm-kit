import Foundation
import Testing
@testable import PalmhelmKit

// #168：块复制文本（显示文块范围 → 原文切片）、整条消息文本与未收全判定。
@Suite struct MarkdownCopyTests {
    private func msg(item: TranscriptItem, expansion: TranscriptExpansion?) -> (text: String, partial: Bool) {
        let s = MarkdownCopySource.whole(item, expansion: expansion)
        return (s.message, s.partial)
    }

    private func elig(isRule: Bool, range: Range<Int>?, source: MarkdownCopySource, displayed: String) -> Bool {
        MarkdownCopy.blockEligible(isRule: isRule, range: range, source: source, displayed: displayed, utf8Count: displayed.utf8.count)
    }

    private func source(_ raw: String, pieces: [DisplayOffsetMap.Piece] = [], partial: Bool = false) -> MarkdownCopySource {
        MarkdownCopySource(raw: raw, map: DisplayOffsetMap(pieces: pieces), partial: partial, dropsWireEllipsis: false, blocks: true)
    }

    private func blockTexts(_ shown: String, _ src: MarkdownCopySource) -> [String?] {
        MarkdownBlock.parseRanged(shown).map { b in
            let isCode: Bool = { if case .code = b.block { return true } else { return false } }()
            return MarkdownCopy.blockText(displayed: shown, range: b.utf8Range, source: src, isCode: isCode)
        }
    }

    @Test func paragraphsCopyTheirOwnSourceWithoutTrailingNewline() {
        let md = "第一段 **粗**\n\n第二段"
        #expect(blockTexts(md, source(md)) == ["第一段 **粗**", "第二段"])
    }

    @Test func headingListAndQuoteKeepTheirMarkdownMarkers() {
        let md = "# 标题\n\n- 甲\n- 乙\n\n> 引用"
        #expect(blockTexts(md, source(md)) == ["# 标题", "- 甲\n- 乙", "> 引用"])
    }

    @Test func codeBlockReturnsOnlyCodeKeepingIndentAndNoFence() {
        let md = "```swift\n  let x = 1\n    y()\n```"
        #expect(blockTexts(md, source(md)) == ["  let x = 1\n    y()"])
    }

    @Test func crlfSingleTrailingBreakIsRemoved() {
        let md = "段一\r\n\r\n段二"
        #expect(blockTexts(md, source(md)) == ["段一", "段二"])
    }

    @Test func tableSourceIsKept() {
        let md = "| a | b |\n| --- | --- |\n| 中文 | 🙂 |"
        #expect(blockTexts(md, source(md)) == ["| a | b |\n| --- | --- |\n| 中文 | 🙂 |"])
    }

    @Test func utf8RangeIsConvertedNotUsedAsUTF16() {
        // 前缀含多字节字符：UTF-8 偏移与 UTF-16 偏移不同，直接当 UTF-16 用会切错。
        let md = "🙂🙂\n\n尾段"
        #expect(blockTexts(md, source(md)) == ["🙂🙂", "尾段"])
    }

    @Test func endpointInsideAtomReturnsNil() {
        // raw "甲abc乙" 中 abc 被替换为显示 "XY"；显示区间 0..<2 切在 XY 中间。
        let raw = "甲abc乙"
        let pieces = [DisplayOffsetMap.Piece(raw: 1..<4, shown: 1..<3)]
        let src = source(raw, pieces: pieces)
        #expect(MarkdownCopy.blockText(displayed: "甲XY乙", range: 0..<4, source: src, isCode: false) == nil)
    }

    @Test func blockAroundWholeAtomMapsBackToRawWithAtom() {
        let raw = "甲abc乙"
        let pieces = [DisplayOffsetMap.Piece(raw: 1..<4, shown: 1..<3)]
        let src = source(raw, pieces: pieces)
        #expect(MarkdownCopy.blockText(displayed: "甲XY乙", range: 0..<8, source: src, isCode: false) == "甲abc乙")
        #expect(MarkdownCopy.blockText(displayed: "甲XY乙", range: 0..<5, source: src, isCode: false) == "甲abc")
    }

    @Test func messageDropsOnlyWireEllipsisWhenNoExpansion() {
        let cut = TranscriptItem(id: "a", role: "assistant", text: "正文…", truncated: true, continuation: "t1")
        #expect(msg(item: cut, expansion: nil) == ("正文", true))
        let own = TranscriptItem(id: "b", role: "assistant", text: "正文……", truncated: true, continuation: "t1")
        #expect(msg(item: own, expansion: nil) == ("正文…", true))
        let plain = TranscriptItem(id: "c", role: "assistant", text: "结尾有省略号…")
        #expect(msg(item: plain, expansion: nil) == ("结尾有省略号…", false))
    }

    @Test func expansionTextIsUsedAsIsAndPartialFollowsCompletion() {
        let item = TranscriptItem(id: "a", role: "assistant", text: "前…", truncated: true, continuation: "t1")
        let loaded = TranscriptExpansion(itemId: "a", sessionEpoch: "e", text: "前半", continuation: "t2", seq: 1, displaySpans: nil)
        #expect(msg(item: item, expansion: loaded) == ("前半", true))
        let done = TranscriptExpansion(itemId: "a", sessionEpoch: "e", text: "前半…", continuation: nil, seq: 1, displaySpans: nil)
        #expect(msg(item: item, expansion: done) == ("前半…", false))
    }

    @Test func oldBridgeWithoutTokenIsAlwaysPartialWhenTruncated() {
        let item = TranscriptItem(id: "a", role: "assistant", text: "旧…", truncated: true)
        let done = TranscriptExpansion(itemId: "a", sessionEpoch: "e", text: "旧全文", continuation: nil, seq: 1, displaySpans: nil)
        #expect(msg(item: item, expansion: nil).partial)
        #expect(msg(item: item, expansion: done).partial)
    }

    @Test func ruleIsNeverEligible() {
        let md = "---"
        let src = source(md)
        #expect(!elig(isRule: true, range: 0..<3, source: src, displayed: md))
        #expect(elig(isRule: false, range: 0..<3, source: src, displayed: md))
    }

    @Test func partialBlocksEligibilityAndBlocksFalseDisablesIt() {
        let md = "段落"
        #expect(!elig(isRule: false, range: 0..<6, source: source(md, partial: true), displayed: md))
        let off = MarkdownCopySource(raw: md, map: .identity, partial: false, dropsWireEllipsis: false, blocks: false)
        #expect(!elig(isRule: false, range: 0..<6, source: off, displayed: md))
    }

    @Test func nilRangeOrOutOfBoundsIsNotEligible() {
        let md = "段落"
        let src = source(md)
        #expect(!elig(isRule: false, range: nil, source: src, displayed: md))
        #expect(!elig(isRule: false, range: 0..<99, source: src, displayed: md))
        #expect(!elig(isRule: false, range: -1..<3, source: src, displayed: md))
    }

    @Test func atomInteriorEndpointIsNotEligibleButAtomEdgeIs() {
        let raw = "甲abc乙"
        let pieces = [DisplayOffsetMap.Piece(raw: 1..<4, shown: 1..<3)]
        let src = source(raw, pieces: pieces)
        #expect(!elig(isRule: false, range: 0..<4, source: src, displayed: "甲XY乙"))
        #expect(elig(isRule: false, range: 0..<5, source: src, displayed: "甲XY乙"))
    }

    @Test func identityMapIsEligibleWithoutDisplayedWork() {
        let md = "一段话"
        #expect(elig(isRule: false, range: 0..<md.utf8.count, source: source(md), displayed: md))
    }

    @Test func messageSourceDropsOnlyWhenNotExpanded() {
        let item = TranscriptItem(id: "a", role: "assistant", text: "正文…", truncated: true, continuation: "t1")
        let shown = DisplayedText(text: "正文…", map: .identity)
        #expect(MarkdownCopySource.item(item, expansion: nil, shown: shown, blocks: false).message == "正文")
        let loaded = TranscriptExpansion(itemId: "a", sessionEpoch: "e", text: "前半…", continuation: nil, seq: 1, displaySpans: nil)
        #expect(MarkdownCopySource.item(item, expansion: loaded, shown: shown, blocks: true).message == "前半…")
    }
}
