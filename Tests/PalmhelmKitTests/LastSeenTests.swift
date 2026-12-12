import Foundation
import Testing
@testable import PalmhelmKit

@Suite struct LastSeenTests {
    private func t(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }
    private typealias F = (name: String, bytes: Int, modified: Date)

    // MARK: LRU 淘汰（表驱动）

    @Test func evictionTable() {
        struct Row { let files: [F]; let maxCount: Int; let maxBytes: Int; let want: [String]; let note: String }
        let rows: [Row] = [
            Row(files: [], maxCount: 2, maxBytes: 100, want: [], note: "空目录"),
            Row(files: [("a", 10, t(1)), ("b", 10, t(2))], maxCount: 2, maxBytes: 20, want: [], note: "恰好等于两条上限"),
            Row(files: [("a", 1, t(1)), ("b", 1, t(2)), ("c", 1, t(3))], maxCount: 2, maxBytes: 100, want: ["a"], note: "超数：删最旧"),
            Row(files: [("c", 1, t(3)), ("a", 1, t(1)), ("b", 1, t(2)), ("d", 1, t(4))], maxCount: 2, maxBytes: 100, want: ["a", "b"], note: "超数且输入乱序"),
            Row(files: [("a", 60, t(1)), ("b", 30, t(2)), ("c", 30, t(3))], maxCount: 10, maxBytes: 100, want: ["a"], note: "超量：删到不超"),
            Row(files: [("a", 10, t(1)), ("b", 50, t(2)), ("c", 50, t(3))], maxCount: 10, maxBytes: 60, want: ["a", "b"], note: "超量要连删多个"),
            Row(files: [("a", 10, t(1)), ("b", 10, t(2)), ("c", 90, t(3))], maxCount: 2, maxBytes: 100, want: ["a"], note: "数量与字节都超：先满足数量，字节恰好也满足"),
            Row(files: [("a", 500, t(1))], maxCount: 5, maxBytes: 100, want: ["a"], note: "单个文件就超量：也淘汰"),
            Row(files: [("b", 1, t(5)), ("a", 1, t(5)), ("c", 1, t(5))], maxCount: 1, maxBytes: 100, want: ["a", "b"], note: "同时间戳：按文件名稳定"),
            Row(files: [("a", 1, t(5)), ("c", 1, t(5)), ("b", 1, t(5))], maxCount: 1, maxBytes: 100, want: ["a", "b"], note: "同时间戳：与输入顺序无关"),
        ]
        for r in rows {
            #expect(LastSeenEviction.plan(files: r.files, maxCount: r.maxCount, maxBytes: r.maxBytes) == r.want, "\(r.note)")
        }
    }

    @Test func defaultLimitsAreTwentyFilesAndEightMegabytes() {
        #expect(LastSeenEviction.maxCount == 20 && LastSeenEviction.maxBytes == 8 << 20)
        let files: [F] = (0..<25).map { ("f\($0)", 1000, t($0)) }
        #expect(LastSeenEviction.plan(files: files) == (0..<5).map { "f\($0)" }, "25 个会话只剩最新 20 个")
        let big: [F] = (0..<10).map { ("g\($0)", 1 << 20, t($0)) }        // 10 个各 1MB = 10MB > 8MB
        #expect(LastSeenEviction.plan(files: big) == ["g0", "g1"], "总量降到 8MB 以内")
    }

    // MARK: DTO

    private func sample() -> LastSeenList {
        LastSeenList(bridgeId: "bridge-1", savedAt: t(1_700_000_000),
                     sections: [LastSeenSection(key: "recent", rowIds: ["a", "b"])],
                     rows: [LastSeenListRow(id: "a", title: "标题", preview: "预览", lastT: 12, pinned: true, badgeRole: "dev", badgeKind: "claude", identityLine: "Claude · dev", location: "~/x", branch: "main", modelShort: "S5"),
                            LastSeenListRow(id: "b", title: "B")],
                     historical: [LastSeenTitle(id: "h", title: "旧")], archived: [LastSeenTitle(id: "z", title: "归档")])
    }

    @Test func roundTripKeepsEveryDisplayField() throws {
        let l = sample()
        #expect(LastSeenList.decode(try l.encoded()) == l)
        #expect(l.schema == LastSeenList.currentSchema)
    }

    @Test func higherSchemaCorruptAndEmptyDataAreMisses() throws {
        var json = try #require(JSONSerialization.jsonObject(with: try sample().encoded()) as? [String: Any])
        json["schema"] = LastSeenList.currentSchema + 1
        #expect(LastSeenList.decode(try JSONSerialization.data(withJSONObject: json)) == nil, "更高 schema 当未命中")
        #expect(LastSeenList.decode(Data("not json".utf8)) == nil)
        #expect(LastSeenList.decode(Data()) == nil)
        #expect(LastSeenList.decode(Data("{\"schema\":1}".utf8)) == nil, "缺字段当未命中")
    }

    @Test func carriesNoActionOrScopeFields() throws {
        let json = String(decoding: try sample().encoded(), as: UTF8.self).lowercased()
        for banned in ["canarchive", "selected", "iscurrent", "current\"", "scope", "approval", "request", "capabilit", "terminalid", "workspaceid", "token"] {
            #expect(!json.contains(banned), "落盘内容不得含 \(banned)")
        }
    }

    // MARK: #344 K1 正文文件

    @Test func transcriptRoundTripAndGuards() throws {
        let item = TranscriptItem(id: "i1", role: "user", text: "你好")
        let file = LastSeenTranscript(targetId: "t1", bridgeId: "B1", savedAt: t(100), items: [item])
        let data = try file.encoded()
        #expect(LastSeenTranscript.decode(data, expectTargetId: "t1") == file)
        #expect(LastSeenTranscript.decode(data, expectTargetId: "t2") == nil, "targetId 不符")
        #expect(LastSeenTranscript.decode(Data("garbage".utf8), expectTargetId: "t1") == nil, "损坏")
        let newer = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2")
        #expect(LastSeenTranscript.decode(Data(newer.utf8), expectTargetId: "t1") == nil, "schema 更高")
        #expect(LastSeenTranscript.currentSchema == 1)
    }

    /// 两端现有文件的样例（字段顺序不同、bridgeId 可缺）：必须仍可读。
    @Test func existingFilesOfBothPlatformsStayReadable() {
        let mac = #"{"schema":1,"targetId":"t1","bridgeId":"B1","savedAt":1000,"items":[{"id":"i1","role":"user","text":"a","truncated":false}]}"#
        let mobile = #"{"items":[{"id":"i1","role":"user","text":"a","truncated":false}],"targetId":"t1","savedAt":1000,"schema":1}"#
        #expect(LastSeenTranscript.decode(Data(mac.utf8), expectTargetId: "t1")?.bridgeId == "B1")
        let m = LastSeenTranscript.decode(Data(mobile.utf8), expectTargetId: "t1")
        #expect(m?.bridgeId == nil && m?.items.count == 1 && m?.savedAt == t(1000))
    }

    @Test func transcriptFileNameIsSha256PrefixHex() {
        let n = LastSeenPaths.transcriptName("abc")
        #expect(n == "ba7816bf8f01cfea414140de5dae2223.json", "sha256(abc) 前 16 字节")
        #expect(n != LastSeenPaths.transcriptName("abd"))
    }

    // MARK: K5 落盘的那一页

    private func thread(items: [TranscriptItem], ok: Bool = true) -> TranscriptThread {
        var th = TranscriptThread()
        if ok { _ = th.applyLatest(TranscriptPage(status: "ok", sessionEpoch: "e", revision: "r", items: items, nextBefore: nil, hasMore: false, partial: false)) }
        return th
    }

    @Test func pageStripsReceiptAndContinuationAndKeepsTheTail() {
        let r = TranscriptReceipt(commandKey: "ck", origin: "api", receiptState: "sent", eventKey: "ek")
        let items = (0..<5).map { TranscriptItem(id: "i\($0)", role: "user", text: "x", receipt: r, continuation: "c") }
        let page = LastSeenTranscript.page(from: thread(items: items), limit: 3)
        #expect(page?.map(\.id) == ["i2", "i3", "i4"])
        #expect(page?.allSatisfy { $0.receipt == nil && $0.continuation == nil } == true)
    }

    @Test func pageIsNilUnlessReadableLatestAndNonEmpty() {
        #expect(LastSeenTranscript.page(from: thread(items: [], ok: false), limit: 3) == nil, "未读到")
        #expect(LastSeenTranscript.page(from: thread(items: []), limit: 3) == nil, "空")
        var located = TranscriptThread()
        _ = located.applyLocated(TranscriptPage(status: "ok", sessionEpoch: "e", revision: "r", items: [TranscriptItem(id: "i", role: "user", text: "x")], nextBefore: nil, hasMore: false, partial: false), itemId: "i")
        #expect(LastSeenTranscript.page(from: located, limit: 3) == nil, "定位到中段")
        // 内存裁剪过：窗口在中段、较新的行被裁掉（hasNewer），当前内容不是最新页。
        var trimmed = thread(items: (0..<100).map { TranscriptItem(id: "i\($0)", role: "user", text: "x") })
        trimmed.showOlderRows()
        _ = trimmed.trimNewest()
        #expect(trimmed.hasNewer && trimmed.pinnedHit == nil && !trimmed.items.isEmpty)
        #expect(LastSeenTranscript.page(from: trimmed, limit: 3) == nil, "有更新的页")
        // 有内容但不是可读状态。
        var notOk = thread(items: [TranscriptItem(id: "i", role: "user", text: "x")])
        notOk.status = .loading
        #expect(LastSeenTranscript.page(from: notOk, limit: 3) == nil, "status 不是 .ok")
    }

    // MARK: K2 恢复判定

    @Test func restoreExpectationTable() {
        struct Row { let sb: String?; let hasState: Bool; let lb: String?; let hasList: Bool; let want: LastSeenExpectation; let note: String }
        let rows: [Row] = [
            Row(sb: "S", hasState: true, lb: "L", hasList: true, want: .expect("S"), note: "有 state 以 state 为准"),
            Row(sb: nil, hasState: true, lb: "L", hasList: false, want: .expect(nil), note: "state 没有 id：期望 nil"),
            Row(sb: nil, hasState: false, lb: "L", hasList: true, want: .expect("L"), note: "无 state 以列表为准"),
            Row(sb: nil, hasState: false, lb: nil, hasList: true, want: .expect(nil), note: "列表没有 id：期望 nil"),
            Row(sb: nil, hasState: false, lb: "L", hasList: false, want: .skip, note: "无列表不恢复"),
        ]
        for r in rows { #expect(LastSeenRestore.expectation(stateBridgeId: r.sb, hasState: r.hasState, listBridgeId: r.lb, hasList: r.hasList) == r.want, "\(r.note)") }
        #expect(LastSeenRestore.accepts(fileBridgeId: "S", .expect("S")))
        #expect(LastSeenRestore.accepts(fileBridgeId: nil, .expect(nil)), "nil 与 nil 相等")
        #expect(!LastSeenRestore.accepts(fileBridgeId: "S", .expect(nil)))
        #expect(!LastSeenRestore.accepts(fileBridgeId: nil, .expect("S")))
        #expect(!LastSeenRestore.accepts(fileBridgeId: nil, .skip))
        #expect(!LastSeenRestore.accepts(fileBridgeId: "S", .skip), "同一账号换了 Bridge / 没有列表：不显示别人的正文")
    }

    @Test func firstStateKeepsOrDropsTheRestoredList() {
        #expect(LastSeenRestore.onFirstState(listBridgeId: "B", live: "B") == .keep)
        #expect(LastSeenRestore.onFirstState(listBridgeId: nil, live: nil) == .keep)
        #expect(LastSeenRestore.onFirstState(listBridgeId: "A", live: "B") == .dropAndWipe)
        #expect(LastSeenRestore.onFirstState(listBridgeId: nil, live: "B") == .dropAndWipe)
        #expect(LastSeenRestore.onFirstState(listBridgeId: "A", live: nil) == .dropAndWipe)
    }

    // MARK: K3 淡入（表驱动）

    /// ids 是完整 items 的顺序；返回每行是否淡入（按 fadingIds 的结果逐行查询）。
    private func fades(_ ids: [String], baseline: Set<String>?, settled: Bool = true) -> [Bool] {
        let set = LastSeenFade.fadingIds(ids: ids, baseline: baseline, settled: settled)
        return ids.map(set.contains)
    }

    @Test func fadeTable() {
        struct Row { let ids: [String]; let baseline: Set<String>?; let settled: Bool; let want: [Bool]; let note: String }
        let rows: [Row] = [
            Row(ids: ["a", "b"], baseline: ["a", "b"], settled: true, want: [false, false], note: "首个应答带来的行不淡入"),
            Row(ids: ["a", "b", "c"], baseline: ["a", "b"], settled: true, want: [false, false, true], note: "settle 后追加的行淡入（Kit 不带角色，助手行同样）"),
            Row(ids: ["a", "b", "c"], baseline: ["a", "b"], settled: false, want: [false, false, false], note: "未 settle 不淡入（失败后重试不淡入）"),
            Row(ids: ["a", "b"], baseline: [], settled: true, want: [false, false], note: "空基线：没有已知行，不整列淡入（#199）"),
            Row(ids: ["a", "b"], baseline: nil, settled: true, want: [false, false], note: "没有基线：全部算已知"),
            Row(ids: ["x", "a", "b"], baseline: ["a", "b"], settled: true, want: [false, false, false], note: "上翻更早页排在已知行之前，不淡入"),
            Row(ids: ["a", "c"], baseline: ["a", "b"], settled: true, want: [false, true], note: "末行被删除：退到前一个已知行，之后的新行淡入"),
            Row(ids: ["n1", "n2"], baseline: ["a", "b"], settled: true, want: [false, false], note: "整体换了 id：没有已知行，不淡入"),
            Row(ids: [], baseline: ["a"], settled: true, want: [], note: "空列"),
        ]
        for r in rows { #expect(fades(r.ids, baseline: r.baseline, settled: r.settled) == r.want, "\(r.note)") }
    }

    /// 窗口不从第 0 行开始：只渲染可见子集，新行仍按完整顺序判定为淡入（旧实现按可见偏移算下标会漏）。
    @Test func fadeIsDecidedOnTheFullOrderNotTheVisibleWindow() {
        let all = (0..<100).map { "r\($0)" } + ["new"]
        let baseline = Set(all.dropLast())
        let ids = LastSeenFade.fadingIds(ids: all, baseline: baseline, settled: true)
        #expect(ids == ["new"])
        let visible = all[60...]
        #expect(visible.filter(ids.contains) == ["new"])
    }

    @Test func firstMessageOfAnEmptyConversationDoesNotFade() {
        // 有意的变化：空会话的第一条消息没有已知行可参照，不淡入。
        #expect(fades(["first"], baseline: []) == [false])
    }

    // MARK: K4 提示

    @Test func bannerTable() {
        #expect(LastSeenBanner.text(restoredShown: true, link: .connecting) == .updating)
        #expect(LastSeenBanner.text(restoredShown: true, link: .disconnected) == .stale)
        #expect(LastSeenBanner.text(restoredShown: true, link: .connected) == nil)
        for l in [TranscriptLink.connecting, .connected, .disconnected] { #expect(LastSeenBanner.text(restoredShown: false, link: l) == nil) }
    }

    // MARK: K6 可选字段

    @Test func optionalFieldsRoundTripAndOldJsonDecodesToNil() throws {
        let list = LastSeenList(bridgeId: "B", savedAt: t(5), sections: [LastSeenSection(key: "k", rowIds: ["r"], title: "组")],
                                rows: [LastSeenListRow(id: "r", title: "T", conversationTitle: "对话")], lens: "spaces")
        let back = LastSeenList.decode(try list.encoded())
        #expect(back == list && back?.lens == "spaces" && back?.sections.first?.title == "组" && back?.rows.first?.conversationTitle == "对话")
        let old = #"{"schema":1,"savedAt":5,"sections":[{"key":"k","rowIds":["r"]}],"rows":[{"id":"r","title":"T","pinned":false}],"historical":[],"archived":[]}"#
        let o = LastSeenList.decode(Data(old.utf8))
        #expect(o != nil && o?.lens == nil && o?.sections.first?.title == nil && o?.rows.first?.conversationTitle == nil)
        #expect(LastSeenList.currentSchema == 1, "可选字段不升 schema")
    }

    // MARK: K7 连接中初值

    @Test func notPairedInitialTable() {
        struct Row { let hasState: Bool; let paired: Bool; let restored: Bool; let want: TranscriptLink }
        let rows: [Row] = [
            Row(hasState: false, paired: true, restored: false, want: .connecting),
            Row(hasState: false, paired: false, restored: true, want: .connecting),
            Row(hasState: false, paired: true, restored: true, want: .connecting),
            Row(hasState: false, paired: false, restored: false, want: .disconnected),
            Row(hasState: true, paired: true, restored: true, want: .disconnected),
        ]
        for r in rows { #expect(TranscriptLink.notPairedInitial(hasState: r.hasState, paired: r.paired, hasRestored: r.restored) == r.want) }
    }

    // MARK: K8 失焦时按已同步显示

    @Test func settledForDisplayTable() {
        var a = TranscriptActivation()
        let tA = a.activate("A")
        let confirmedA = tA
        #expect(TranscriptPresentation.isSettledForDisplay(targetId: "A", current: tA, confirmed: confirmedA), "激活且已确认")
        #expect(!TranscriptPresentation.isSettledForDisplay(targetId: "A", current: tA, confirmed: nil), "激活未确认")
        a.deactivate()
        #expect(TranscriptPresentation.isSettledForDisplay(targetId: "A", current: a.current, confirmed: confirmedA), "失焦：最近确认的线程仍算已同步")
        #expect(!TranscriptPresentation.isSettled(targetId: "A", current: a.current, confirmed: confirmedA), "isSettled 语义不变")
        #expect(!TranscriptPresentation.isSettledForDisplay(targetId: "B", current: a.current, confirmed: confirmedA), "失焦：别的线程不算")
        #expect(!TranscriptPresentation.isSettledForDisplay(targetId: "A", current: a.current, confirmed: nil), "从未确认过")
        let tB = a.activate("B")
        #expect(!TranscriptPresentation.isSettledForDisplay(targetId: "A", current: tB, confirmed: confirmedA), "已激活别的线程：A 不算")
        // 与 contentState 组合：失焦后已确认线程是 .content，connecting 仍是 .updating
        let settled = TranscriptPresentation.isSettledForDisplay(targetId: "A", current: nil, confirmed: confirmedA)
        #expect(TranscriptPresentation.contentState(link: .connected, settled: settled, status: .ok, hasContent: true, stale: false, firstReadExpired: false) == .content)
        #expect(TranscriptPresentation.contentState(link: .connecting, settled: settled, status: .ok, hasContent: true, stale: false, firstReadExpired: false) == .updating)
    }
}
