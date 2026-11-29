import Foundation
import XCTest
@testable import PalmhelmKit

// 派发共享规则（Kit-C）：候选对账、回跳匹配、来源代次、重开、门禁票据与 Options 排空。
// 由 Mac M1–M3 迁入：测试驱动的是 Kit 中同一份实现，Mac 只保留视图组合相关的用例。

@MainActor
final class M2Flag {
    var started = false
}

/// 可控的挂起点：未释放前 wait() 不返回。
actor AcceptanceGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        open = true
        for w in waiters { w.resume() }
        waiters = []
    }
}

@MainActor
final class AcceptanceBox<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

private enum DispatchStage: Hashable { case source, target, review, accepted }

@MainActor
final class IssueTaskDispatchRulesTests: XCTestCase {
    private func options(_ sources: String) throws -> IssueTaskOptions {
        try JSONDecoder().decode(IssueTaskOptions.self, from: Data(
            "{\"createSupported\":true,\"dispatchEnabled\":true,\"github\":{\"available\":true,\"createSupported\":true},\"sources\":[\(sources)],\"targets\":[],\"maxPromptUnits\":8000}".utf8))
    }

    private func optionsWithTargets(_ targets: String) throws -> IssueTaskOptions {
        try JSONDecoder().decode(IssueTaskOptions.self, from: Data(
            "{\"createSupported\":true,\"dispatchEnabled\":true,\"github\":{\"available\":true,\"createSupported\":true},\"sources\":[],\"targets\":\(targets),\"maxPromptUnits\":8000}".utf8))
    }

    private var snapshot: IssueTaskOptions {
        get throws {
            try optionsWithTargets(#"[{"targetId":"t1","label":"A","destinationVersion":"v1"},{"targetId":"t2","label":"B","destinationVersion":null,"reason":"busy"}]"#)
        }
    }

    // P1（Kit 侧）：首读经门禁登记代次后 GitHub 预览门禁开放；广播后关闭。
    func testFirstOptionsReadMarksRevisionAndAllowsGitHubPreview() async throws {
        let revision = AcceptanceBox(4)
        let loader = IssueTaskOptionsLoader()
        loader.revision = { revision.value }
        let opts = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/a"}"#)
        loader.read = { _ in opts }
        let gate = IssueTaskSourceGate()
        gate.revision = { revision.value }
        XCTAssertFalse(gate.gitHubReady(base: nil, targeted: nil, sourceId: nil, hasIssue: false), "未首读：GitHub 门禁关闭")
        let fetchedOptional = try await gate.fetchOptions(loader, recheck: false, stillCurrent: { true })
        let fetched = try XCTUnwrap(fetchedOptional)
        XCTAssertEqual(gate.appliedRevision, 4, "首读经门禁登记代次")
        XCTAssertTrue(gate.gitHubReady(base: fetched.options, targeted: opts, sourceId: "0123456789abcdef", hasIssue: true),
                      "首读后 GitHub 预览门禁开放")
        revision.value = 5
        XCTAssertFalse(gate.gitHubReady(base: fetched.options, targeted: opts, sourceId: "0123456789abcdef", hasIssue: true), "广播后关闭")
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { await Task.yield() }
    }

    /// 公开面冒烟：模块外部可直接使用迁入的规则与门禁（不依赖 @testable 的内部符号）。
    func testPublicSurfaceIsUsableFromOutsideModule() {
        XCTAssertTrue(PalmhelmKit.IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: "s", pastSourceStep: true, canControl: true))
        XCTAssertEqual(PalmhelmKit.IssueTaskSourceRevisionRule.optionsCurrent(applied: 1, current: 1), true)
    }

    // §2.2 对账：保留、缺失/不可用、版本变化、仅锁定自动进入、无选择无锁。
    func testReconcileKeepsUnavailableVersionChangedAndAutoLocks() throws {
        let snap = try snapshot
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: "t1", selectedVersion: "v1", lockedId: nil, snapshot: snap), .keep)
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: "t1", selectedVersion: "v0", lockedId: nil, snapshot: snap), .versionChanged, "同 ID 新版本不悄悄填回")
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: "t2", selectedVersion: nil, lockedId: nil, snapshot: snap), .unavailable)
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: "gone", selectedVersion: "v1", lockedId: nil, snapshot: snap), .unavailable)
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: nil, selectedVersion: nil, lockedId: "t1", snapshot: snap), .autoLock(destinationVersion: "v1"))
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: nil, selectedVersion: nil, lockedId: "t2", snapshot: snap), .none, "锁定不可用时不自动选")
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: nil, selectedVersion: nil, lockedId: nil, snapshot: snap), .none)
    }

    func testLockUnavailableWhenMissingOrNotUsable() throws {
        let snap = try snapshot
        XCTAssertFalse(IssueTaskTargetReconcile.lockIsUnavailable(lockedId: "t1", snapshot: snap))
        XCTAssertTrue(IssueTaskTargetReconcile.lockIsUnavailable(lockedId: "t2", snapshot: snap))
        XCTAssertTrue(IssueTaskTargetReconcile.lockIsUnavailable(lockedId: "gone", snapshot: snap))
        XCTAssertFalse(IssueTaskTargetReconcile.lockIsUnavailable(lockedId: nil, snapshot: snap))
    }

    // §6 候选竞态：后发起的来源查询取代旧查询；旧查询即使后返回也不得落地。
    func testSupersededTargetQueryIsDropped() async throws {
        let ticket = IssueTaskPreviewTicket()
        let gate = AcceptanceGate()
        let flag = M2Flag()
        let old = Task { @MainActor in
            await ticket.perform(canControl: { true }) {
                flag.started = true
                await gate.wait()
                return "old-source"
            }
        }
        for _ in 0..<2000 where !flag.started { await Task.yield() }
        XCTAssertTrue(flag.started)
        let newest = await ticket.perform(canControl: { true }) { "new-source" }
        await gate.release()
        let oldResult = await old.value
        XCTAssertNil(oldResult, "被取代的候选查询不落地")
        XCTAssertEqual(try XCTUnwrap(newest).get(), "new-source")
    }

    // §5 精确回跳：只认同一 eventKey 的唯一可见记录；0 条或重复都不定位。
    func testRevealMatchesOnlyUniqueVisibleReceipt() {
        func item(_ id: String, _ key: String?) -> TranscriptItem {
            TranscriptItem(id: id, role: "user", text: "x",
                           receipt: key.map { TranscriptReceipt(commandKey: "c", origin: "palmhelm", receiptState: "ok", eventKey: $0) })
        }
        let items = [item("a", "k1"), item("b", "k2"), item("c", nil)]
        XCTAssertEqual(IssueTaskRevealRules.matchingItemId(items, eventKey: "k1"), "a")
        XCTAssertNil(IssueTaskRevealRules.matchingItemId(items, eventKey: "k3"), "未同步的记录只降级")
        XCTAssertNil(IssueTaskRevealRules.matchingItemId(items + [item("d", "k1")], eventKey: "k1"), "重复命中不定位")
    }

    // M3：候选查询在来源被撤销（作废）后返回，不得落地。
    func testCandidateQueryInvalidatedByRevocationIsDropped() async throws {
        let ticket = IssueTaskPreviewTicket()
        let gate = AcceptanceGate()
        let flag = M2Flag()
        let query = Task { @MainActor in
            await ticket.perform(canControl: { true }) {
                flag.started = true
                await gate.wait()
                return "candidates"
            }
        }
        for _ in 0..<2000 where !flag.started { await Task.yield() }
        ticket.invalidate()
        await gate.release()
        let late = await query.value
        XCTAssertNil(late, "撤源后的候选不得落地")
    }

    // M4：锁定只自动进入一次；版本变化或不可用之后，锁定只作为提示，不再自动选中。
    func testLockAutoEntersOnlyOnce() throws {
        let snap = try snapshot
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: nil, selectedVersion: nil, lockedId: "t1", snapshot: snap, autoLockUsed: false),
                       .autoLock(destinationVersion: "v1"))
        XCTAssertEqual(IssueTaskTargetReconcile.decide(selectedId: nil, selectedVersion: nil, lockedId: "t1", snapshot: snap, autoLockUsed: true),
                       .none, "已自动进入过，不再自动")
    }

    // N1：候选被作废（如 destination_changed 之后）时，只要来源仍有效就立即重查；否则不查。
    func testCandidateRequeryRuleAppliesOnlyToLiveGitHubSource() {
        XCTAssertTrue(IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: "s", pastSourceStep: true, canControl: true))
        XCTAssertFalse(IssueTaskCandidateRule.shouldQuery(isGitHub: false, sourceId: "s", pastSourceStep: true, canControl: true), "手工来源没有候选查询")
        XCTAssertFalse(IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: nil, pastSourceStep: true, canControl: true))
        XCTAssertFalse(IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: "s", pastSourceStep: false, canControl: true), "来源步骤不查候选")
        XCTAssertFalse(IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: "s", pastSourceStep: true, canControl: false), "只读不查")
    }

    // N1 端到端（候选层）：作废之后重新查询能交回候选，目标步骤不会停在加载中。
    func testCandidatesReturnAfterInvalidationAndRequery() async throws {
        let ticket = IssueTaskPreviewTicket()
        let first = await ticket.perform(canControl: { true }) { "candidates-1" }
        XCTAssertEqual(try XCTUnwrap(first).get(), "candidates-1")
        ticket.invalidate()
        let again = await ticket.perform(canControl: { true }) { "candidates-2" }
        XCTAssertEqual(try XCTUnwrap(again).get(), "candidates-2", "重查后候选可用")
    }

    // N2：gh 暂态不可用不是撤源；只有清单里没有该来源才收敛。
    func testGitHubUnavailableIsNotTreatedAsRevocation() {
        XCTAssertTrue(IssueTaskCandidateRule.sourceStillAllowed("s", optionsSources: ["s"], queriedSources: ["s"]))
        XCTAssertFalse(IssueTaskCandidateRule.sourceStillAllowed("s", optionsSources: [], queriedSources: ["s"]), "基础清单已撤源")
        XCTAssertFalse(IssueTaskCandidateRule.sourceStillAllowed("s", optionsSources: ["s"], queriedSources: []), "查询清单已撤源")
    }

    // M1–M3 §2：来源广播代次门禁与已选来源的代次比较（纯规则）。
    func testSourceRevisionGateRequiresAppliedCurrentRevision() {
        XCTAssertTrue(IssueTaskSourceRevisionRule.optionsCurrent(applied: 3, current: 3))
        XCTAssertFalse(IssueTaskSourceRevisionRule.optionsCurrent(applied: 2, current: 3), "广播后旧 Options 不可用")
        XCTAssertFalse(IssueTaskSourceRevisionRule.optionsCurrent(applied: nil, current: 1))
        XCTAssertTrue(IssueTaskSourceRevisionRule.shouldReread(startRevision: 1, currentRevision: 2), "读取期间广播要重读")
        XCTAssertFalse(IssueTaskSourceRevisionRule.shouldReread(startRevision: 2, currentRevision: 2))
    }

    // M1–M3 §2：行被删除、同 ID 新代次、或旧 Bridge 不给代次，都视为所选来源已变化。
    func testRemovedOrReaddedSourceClearsReviewSelection() throws {
        let previous = try JSONDecoder().decode(IssueTaskSource.self, from: Data(#"{"sourceId":"0123456789abcdef","repo":"octo/a","generation":"7"}"#.utf8))
        let readded = try JSONDecoder().decode(IssueTaskSource.self, from: Data(#"{"sourceId":"0123456789abcdef","repo":"octo/a","generation":"9"}"#.utf8))
        let noGeneration = try JSONDecoder().decode(IssueTaskSource.self, from: Data(#"{"sourceId":"0123456789abcdef","repo":"octo/a"}"#.utf8))
        XCTAssertTrue(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: previous, fresh: [previous]))
        XCTAssertFalse(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: previous, fresh: []), "行已删除")
        XCTAssertFalse(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: previous, fresh: [readded]), "同 ID 新代次")
        XCTAssertFalse(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: noGeneration, fresh: [noGeneration]), "无代次不可证明同一代")
        // P2：普通刷新（非严格）缺代次时不清空所选 Issue；行消失仍清空。
        XCTAssertTrue(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: noGeneration, fresh: [noGeneration], requireGeneration: false), "普通刷新缺代次保留所选 Issue")
        XCTAssertFalse(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: noGeneration, fresh: [], requireGeneration: false), "行已删除仍清空")
        XCTAssertFalse(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: previous, fresh: [readded], requireGeneration: false), "普通刷新代次不等仍清空")
    }

    // M1–M3 §3：允许后只重开原 Issue。纯规则覆盖：换连接、用户另点详情、输入改动、来源未到新代次都不得重开。
    func testAllowLinkReopensOnlyOriginalIssueAfterFreshOptions() {
        let link = IssueTaskLocator.link(repo: "octo/b", number: 17)
        func ok(epoch: Int = 1, nav: Int = 3, parsed: IssueTaskLocator? = link, current: Bool = true, applied: Int? = 5) -> Bool {
            IssueTaskReopenRule.shouldReopen(intentEpoch: 1, currentEpoch: epoch, intentNavigation: 3, currentNavigation: nav,
                                             parsed: parsed, intentRepo: "octo/b", intentNumber: 17,
                                             sourceOptionsCurrent: current, applied: applied, intentRevision: 5)
        }
        XCTAssertTrue(ok(), "同连接、导航未变、输入未变、新代次已应用：重开原 Issue")
        XCTAssertFalse(ok(epoch: 2), "换连接不重开")
        XCTAssertFalse(ok(nav: 4), "用户另点详情不重开")
        XCTAssertFalse(ok(parsed: .link(repo: "octo/c", number: 99)), "输入已变为 C#99 不劫持导航")
        XCTAssertFalse(ok(parsed: nil), "输入清空不重开")
        XCTAssertFalse(ok(current: false), "旧 Options 不重开")
        XCTAssertFalse(ok(applied: 4), "未到确认时的代次不重开")
        XCTAssertFalse(ok(applied: nil), "无已应用代次不重开")
    }

    // M1–M3 §6：定向 Options 报 gh 暂态时，只挡预览与确认，不撤销来源；恢复后同一来源与目标可继续。
    func testTargetedGhFailureDoesNotRevokeSourceOrPermitConfirm() {
        XCTAssertTrue(IssueTaskTargetedGitHubRule.ready(baseAvailable: true, baseSources: ["s1"], targetedAvailable: true, targetedSources: ["s1"], sourceId: "s1"))
        XCTAssertFalse(IssueTaskTargetedGitHubRule.ready(baseAvailable: true, baseSources: ["s1"], targetedAvailable: false, targetedSources: ["s1"], sourceId: "s1"),
                       "定向 gh 暂态：不得确认")
        XCTAssertFalse(IssueTaskTargetedGitHubRule.ready(baseAvailable: true, baseSources: ["s1"], targetedAvailable: nil, targetedSources: [], sourceId: "s1"),
                       "定向结果未到：不得确认")
        XCTAssertFalse(IssueTaskTargetedGitHubRule.ready(baseAvailable: false, baseSources: ["s1"], targetedAvailable: true, targetedSources: ["s1"], sourceId: "s1"))
        XCTAssertFalse(IssueTaskTargetedGitHubRule.ready(baseAvailable: true, baseSources: ["s1"], targetedAvailable: true, targetedSources: [], sourceId: "s1"),
                       "定向清单不含来源：撤源路径由别处处理")
        // 来源仍在两边清单里，只是定向暂态：撤源判断（sourceStillAllowed）不因 gh 暂态而改变。
        XCTAssertTrue(IssueTaskCandidateRule.sourceStillAllowed("s1", optionsSources: ["s1"], queriedSources: ["s1"]))
        // 恢复后同一来源与目标可继续。
        XCTAssertTrue(IssueTaskTargetedGitHubRule.ready(baseAvailable: true, baseSources: ["s1"], targetedAvailable: true, targetedSources: ["s1"], sourceId: "s1"))
    }

    // M1–M3 §5：迟到的焦点请求不得移动到前一阶段，换连接或页面已关闭也不移动。
    func testLateReadDoesNotRequestFocusForPreviousStage() {
        XCTAssertTrue(IssueTaskStageFocusRule.shouldMove(requested: DispatchStage.target, current: .target, requestedEpoch: 1, currentEpoch: 1, alive: true))
        XCTAssertFalse(IssueTaskStageFocusRule.shouldMove(requested: DispatchStage.target, current: .review, requestedEpoch: 1, currentEpoch: 1, alive: true), "阶段已变")
        XCTAssertFalse(IssueTaskStageFocusRule.shouldMove(requested: DispatchStage.target, current: .target, requestedEpoch: 1, currentEpoch: 2, alive: true), "换连接")
        XCTAssertFalse(IssueTaskStageFocusRule.shouldMove(requested: DispatchStage.target, current: .target, requestedEpoch: 1, currentEpoch: 1, alive: false), "页面已关闭")
    }

    // §2（用例 1）：Options 读取挂起期间连发两次广播：首个结果被丢弃，只再读一次，最终代次为最新。
    func testSourceRevisionDuringOptionsReadDrainsLatestRevision() async throws {
        let revision = AcceptanceBox(1)
        let gate = AcceptanceGate()
        let reads = AcceptanceBox(0)
        let loader = IssueTaskOptionsLoader()
        loader.revision = { revision.value }
        let stale = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/old"}"#)
        let fresh = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/new"}"#)
        loader.read = { _ in
            reads.value += 1
            if reads.value == 1 {
                await gate.wait()   // 第一次读取挂起
                return stale
            }
            return fresh
        }
        let task = Task { @MainActor in try await loader.fetch(recheck: false) }
        await waitUntil { reads.value == 1 }
        revision.value = 2          // 挂起期间连发两次广播
        revision.value = 3
        await gate.release()
        let result = try await task.value
        XCTAssertEqual(reads.value, 2, "只再读一次最新代次")
        XCTAssertEqual(result.revision, 3, "应用的代次等于最新广播代次")
        XCTAssertEqual(result.options.sources.map(\.repo), ["octo/new"], "旧结果被丢弃")
    }

    // §2（用例 2）：挂起期间旧预览与旧候选回包被丢弃。驱动生产门禁 IssueTaskSourceGate（sheet 同一入口）。
    func testOldPreviewAndCandidateResponsesDroppedWhileOptionsReadSuspended() async throws {
        let gate = IssueTaskSourceGate()
        let flags = AcceptanceBox((preview: false, candidate: false))
        let barrier = AcceptanceGate()
        let preview = Task { @MainActor in
            await gate.previewGate.perform(canControl: { true }) {
                flags.value.preview = true
                await barrier.wait()
                return "old-preview"
            }
        }
        let candidates = Task { @MainActor in
            await gate.targetGate.perform(canControl: { true }) {
                flags.value.candidate = true
                await barrier.wait()
                return "old-candidates"
            }
        }
        await waitUntil { flags.value.preview && flags.value.candidate }
        gate.sourceListDidChange()   // 来源广播：经门禁同一入口作废两张票据
        await barrier.release()
        let previewResult = await preview.value
        let candidateResult = await candidates.value
        XCTAssertNil(previewResult, "旧预览回包不得落地")
        XCTAssertNil(candidateResult, "旧候选回包不得落地")
    }

    // §2（用例 3）：广播后重读失败：已应用的代次不前进，GitHub 来源门禁保持关闭。经门禁的 fetchOptions 驱动。
    func testSourceRefreshFailureKeepsGitHubDispatchBlocked() async throws {
        let revision = AcceptanceBox(1)
        let reads = AcceptanceBox(0)
        let loader = IssueTaskOptionsLoader()
        loader.revision = { revision.value }
        let good = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/a"}"#)
        loader.read = { _ in
            reads.value += 1
            if reads.value == 1 { return good }
            throw URLError(.timedOut)   // 广播后的重读失败
        }
        let gate = IssueTaskSourceGate()
        gate.revision = { revision.value }
        let first = try await gate.fetchOptions(loader, recheck: false, stillCurrent: { true })
        XCTAssertNotNil(first)
        XCTAssertEqual(gate.appliedRevision, 1)
        XCTAssertTrue(gate.optionsCurrent)

        revision.value = 2          // 来源广播
        XCTAssertFalse(gate.optionsCurrent, "广播后旧代次不可用")
        do {
            _ = try await gate.fetchOptions(loader, recheck: false, stillCurrent: { true })
            XCTFail("重读应当失败")
        } catch {
            // 失败不登记新代次。
        }
        XCTAssertEqual(gate.appliedRevision, 1, "失败不前进已应用的代次")
        XCTAssertFalse(gate.optionsCurrent, "重读失败后 GitHub 草稿的预览与确认门禁保持关闭")
    }

    // A1-002：过时一轮即使失败也只丢弃并再读最新代次；首轮 recheck 挂起时代次 1→3，旧轮抛错不得抢先上抛。
    func testStaleFailureAfterBroadcastRereadsLatest() async throws {
        let revision = AcceptanceBox(1)
        let barrier = AcceptanceGate()
        let queries = AcceptanceBox<[Bool]>([])
        let loader = IssueTaskOptionsLoader()
        loader.revision = { revision.value }
        let fresh = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/new"}"#)
        loader.read = { q in
            queries.value.append(q.recheck)
            if queries.value.count == 1 {
                await barrier.wait()
                throw URLError(.timedOut)
            }
            return fresh
        }
        let gate = IssueTaskSourceGate()
        gate.revision = { revision.value }
        let task = Task { @MainActor in try await gate.fetchOptions(loader, recheck: true, stillCurrent: { true }) }
        await waitUntil { queries.value.count == 1 }
        revision.value = 3
        await barrier.release()
        let fetchedOptional = try await task.value
        let fetched = try XCTUnwrap(fetchedOptional)
        XCTAssertEqual(queries.value, [true, false], "只再读一轮，且不再强制重查")
        XCTAssertEqual(fetched.options.sources.map(\.repo), ["octo/new"], "返回最新代次的数据")
        XCTAssertEqual(gate.appliedRevision, 3, "登记最新代次")
    }

    // L3：广播触发的重读不再强制重查 gh，只有首轮带 recheck。
    func testOnlyFirstReadRoundForcesRecheck() async throws {
        let revision = AcceptanceBox(1)
        let gate = AcceptanceGate()
        let flags = AcceptanceBox<[Bool]>([])
        let loader = IssueTaskOptionsLoader()
        loader.revision = { revision.value }
        let stale = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/old"}"#)
        let fresh = try options(#"{"sourceId":"0123456789abcdef","repo":"octo/new"}"#)
        loader.read = { q in
            flags.value.append(q.recheck)
            if flags.value.count == 1 {
                await gate.wait()
                return stale
            }
            return fresh
        }
        let task = Task { @MainActor in try await loader.fetch(recheck: true) }
        await waitUntil { flags.value.count == 1 }
        revision.value = 2
        await gate.release()
        _ = try await task.value
        XCTAssertEqual(flags.value, [true, false], "只有首轮带 recheck")
    }

}
