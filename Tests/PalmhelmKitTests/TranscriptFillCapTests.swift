import Testing
import Foundation
@testable import PalmhelmKit

// #239 v2：上翻到顶 → trimNewest → resumeLatest → 字节受限的 1 条最新页整页替换后，补齐（#111）按页数封顶，
// 遇到连续空页或近空页会停在 items < fillTarget 且 hasMore 仍为真。症状级不变量写成期望形式：补齐停止时，要么已够 fillTarget 条，要么已到头。
@Suite struct TranscriptFillCapTests {
    private let n = TranscriptThread.renderLimit
    private func page(_ ids: [String], before: String?, hasMore: Bool = true) -> TranscriptPage {
        TranscriptPage(status: "ok", sessionEpoch: "e1", revision: "r", items: ids.map { TranscriptItem(id: $0, role: "assistant", text: $0) }, nextBefore: before, hasMore: hasMore)
    }
    private func numbered(_ range: Range<Int>) -> [String] { range.map { "m\($0)" } }

    /// 上翻到顶、裁剪、回到最新，并以 1 条最新页整页替换；返回此时的线程。
    private func collapsedThread() -> TranscriptThread {
        var t = TranscriptThread()
        t.applyLatest(page(numbered(80..<100), before: "c1"))
        for (i, lo) in [60, 40, 20, 0].enumerated() {
            t.applyOlder(page(numbered(lo..<(lo + 20)), before: "c\(i + 2)"), snapshot: t.snapshot, cursor: "c\(i + 1)")
        }
        #expect(t.windowRange.lowerBound == 0 && t.visibleItems.count == n, "上翻到顶")
        t.trimNewest()
        #expect(t.hasNewer)
        #expect(LatestWindowRules.actionAtWindowBottom(stuck: true, userScrolling: false, pinned: false, hasRowsBelowWindow: t.hasRowsBelowWindow, hasNewer: t.hasNewer) == .resumeLatest)
        t.resumeFromLatest()
        t.applyLatest(page(["m99"], before: "c0"))
        #expect(t.items.count == 1 && t.wantsInitialFill, "整页替换后补齐重新开启")
        return t
    }

    /// 驱动补齐直到停止（Mac 的 continueInitialFill 循环）；`rows` 给出第 k 页的行数。
    private func driveFill(_ t: inout TranscriptThread, rows: (Int) -> Int) -> Int {
        var k = 0, next = 1000
        while t.wantsInitialFill && k < 50 {
            k += 1
            let ids = (0..<rows(k)).map { _ in next += 1; return "old\(next)" }
            t.applyOlder(page(ids, before: "d\(k)"), snapshot: t.snapshot, cursor: "d\(k - 1)")
        }
        return k
    }

    private func expectFillEndedHealthy(_ t: TranscriptThread, pages: Int) {
        #expect(pages < 50, "补齐必须停止")
        #expect(!t.wantsInitialFill)
        #expect(t.items.count >= TranscriptThread.fillTarget || !t.hasMore,
                "补齐停止后 items=\(t.items.count)（< \(TranscriptThread.fillTarget)）而 hasMore=\(t.hasMore)、nextBefore=\(t.nextBefore ?? "nil")：停在 \(pages) 页")
    }

    /// 前 6 页为空、之后每页 10 条：补齐在 8 次请求后凑够 fillTarget。
    @Test func sixEmptyPagesThenTenItemPagesStillReachTheFillTarget() {
        var t = collapsedThread()
        let pages = driveFill(&t) { $0 <= 6 ? 0 : 10 }
        #expect(pages == 8)
        expectFillEndedHealthy(t, pages: pages)
    }

    /// 无限的 1 条页：补齐有上限，请求次数写字面量 12（引用常量的话，旧值 4 也会通过）。
    @Test func sparsePagesAreBoundedByTheFillCap() {
        var t = collapsedThread()
        let pages = driveFill(&t) { _ in 1 }
        #expect(pages == 12)
        #expect(t.items.count == 13 && !t.wantsInitialFill && t.hasMore)
    }

    /// 封顶后用户手动加载：重新开启补齐，一次点击连续取到够数。
    @Test func manualLoadReopensAStalledFill() {
        var t = collapsedThread()
        _ = driveFill(&t) { _ in 0 }
        #expect(!t.wantsInitialFill)
        t.applyOlder(page([], before: "m0"), snapshot: t.snapshot, cursor: t.nextBefore)
        #expect(t.wantsInitialFill, "手动加载重新开启补齐")
        let pages = driveFill(&t) { _ in 10 }
        #expect(pages == 2 && t.items.count >= TranscriptThread.fillTarget)
    }

    /// 在中间阅读（窗口上移、不在最新处）时手动加载不触发补齐。
    @Test func manualLoadDoesNotReopenWhileReadingAboveLatest() {
        var t = TranscriptThread()
        t.applyLatest(page(numbered(80..<100), before: "c1"))
        for (i, lo) in [60, 40].enumerated() {
            t.applyOlder(page(numbered(lo..<(lo + 20)), before: "c\(i + 2)"), snapshot: t.snapshot, cursor: "c\(i + 1)")
        }
        #expect(t.items.count >= TranscriptThread.fillTarget)
        t.showOlderRows()
        #expect(t.hasRowsBelowWindow && !t.wantsInitialFill)
        t.applyOlder(page(numbered(20..<40), before: "c4"), snapshot: t.snapshot, cursor: "c3")
        #expect(!t.wantsInitialFill)
    }

    /// 对照组：每页 10 条，两页内够 fillTarget，补齐正常停止。证明上面的断言不会误报。
    @Test func tenItemPagesReachTheFillTarget() {
        var t = collapsedThread()
        let pages = driveFill(&t) { _ in 10 }
        #expect(pages == 2)
        expectFillEndedHealthy(t, pages: pages)
        #expect(t.items.count >= TranscriptThread.fillTarget)
    }

    /// H2 排除组：窗口短于 renderLimit 时留下的下限，不能让之后追加的最新行把可见区塌成更少。
    @Test func windowFloorDoesNotShrinkVisibleRowsWhenLatestRowsAppend() {
        var t = TranscriptThread()
        t.applyLatest(page(numbered(90..<100), before: "c1"))
        t.applyOlder(page(numbered(70..<90), before: "c2"), snapshot: t.snapshot, cursor: "c1", keeping: KeepReading(anchorId: nil, lastVisibleId: nil))
        #expect(t.windowFloor != nil)
        let before = t.visibleItems.count
        #expect(before == 10)
        t.applyLatest(page(numbered(95..<103), before: "c1"))
        #expect(t.visibleItems.count >= before, "追加最新行后可见行数 \(t.visibleItems.count) 不应少于 \(before)")
    }
}
