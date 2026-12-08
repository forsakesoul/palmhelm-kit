import Testing
import Foundation
@testable import PalmhelmKit

// #239 诊断：工作中的会话上翻到顶、内存超限裁掉窗口之后的行，再下滚回到最新时，消息区塌成 0–1 行。
// 这里只回放状态机，用来锁定症状（H1 预期在现有代码上失败），不改行为。
@Suite struct TranscriptCollapseDiagnosisTests {
    private let n = TranscriptThread.renderLimit
    private func page(_ ids: [String], before: String? = nil, hasMore: Bool = true) -> TranscriptPage {
        TranscriptPage(status: "ok", sessionEpoch: "e1", revision: "r", items: ids.map { TranscriptItem(id: $0, role: "assistant", text: $0) }, nextBefore: before, hasMore: hasMore)
    }
    private func numbered(_ range: Range<Int>) -> [String] { range.map { "m\($0)" } }

    /// H1：上翻到顶 → trimNewest → 窗口底 resumeLatest → resumeFromLatest → 字节受限、只带 1 条的最新页整页替换。
    @Test func resumingLatestAfterTrimDoesNotShrinkTheWindowToTheByteLimitedPage() {
        var t = TranscriptThread()
        t.applyLatest(page(numbered(80..<100), before: "c1"))
        for (i, lo) in [60, 40, 20, 0].enumerated() {
            t.applyOlder(page(numbered(lo..<(lo + 20)), before: "c\(i + 2)"), snapshot: t.snapshot, cursor: "c\(i + 1)")
        }
        #expect(t.windowRange.lowerBound == 0, "上翻到顶")
        let before = t.visibleItems.count
        #expect(before == n)

        t.trimNewest()  // 内存超限：窗口之后的较新行被裁掉
        #expect(t.hasNewer)
        #expect(LatestWindowRules.actionAtWindowBottom(stuck: true, userScrolling: false, pinned: false, hasRowsBelowWindow: t.hasRowsBelowWindow, hasNewer: t.hasNewer) == .resumeLatest)

        t.resumeFromLatest()
        t.applyLatest(page(["m99"], before: "cx"))  // 工作中的会话：字节预算被大段工具输出占满，最新页只剩 1 条

        #expect(t.visibleItems.count >= min(n, before), "恢复后可见行数 \(t.visibleItems.count) 不应少于替换前窗口 \(before)")
    }

    /// H2：窗口短于 renderLimit 时留下的下限，不能让之后追加的最新行把可见区塌成更少。
    @Test func windowFloorDoesNotShrinkVisibleRowsWhenLatestRowsAppend() {
        var t = TranscriptThread()
        t.applyLatest(page(numbered(90..<100), before: "c1"))
        // 没有有效锚点的保位并入：窗口原样保持（10 行），用下限挡住前插的 20 行。
        t.applyOlder(page(numbered(70..<90), before: "c2"), snapshot: t.snapshot, cursor: "c1", keeping: KeepReading(anchorId: nil, lastVisibleId: nil))
        #expect(t.windowFloor != nil)
        let before = t.visibleItems.count
        #expect(before == 10)

        t.applyLatest(page(numbered(95..<103), before: "c1"))  // 同代次重叠：追加 3 条新行
        #expect(t.visibleItems.count >= before, "追加最新行后可见行数 \(t.visibleItems.count) 不应少于 \(before)")
    }
}
