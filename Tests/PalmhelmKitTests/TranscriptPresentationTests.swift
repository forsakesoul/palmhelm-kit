import Testing
@testable import PalmhelmKit

/// 骨架显示规则（A2-000 候选 1）：iOS / Mac 共用的唯一矩阵，经 `TranscriptPresentation.showsSkeleton`。
@Suite struct TranscriptPresentationTests {
    private func skeleton(_ id: String, connected: Bool = true, _ a: TranscriptActivation, confirmed: TranscriptActivation.Token?, status: TranscriptThread.Status?) -> Bool {
        TranscriptPresentation.showsSkeleton(targetId: id, link: connected ? .connected : .disconnected, current: a.current, confirmed: confirmed, status: status)
    }

    @Test func firstOpenShowsSkeletonUntilTheCurrentTokenIsConfirmed() {
        var a = TranscriptActivation(); let t = a.activate("A")
        #expect(skeleton("A", a, confirmed: nil, status: nil))
        #expect(skeleton("A", a, confirmed: nil, status: .loading))
        #expect(!skeleton("A", a, confirmed: t, status: .ok))
    }

    @Test func blurKeepsConfirmedContentAndRefocusDoesNotFlashTheSkeleton() {
        var a = TranscriptActivation(); let t = a.activate("A")
        a.deactivate()                                   // 失焦：current = nil，最近确认仍是 A
        #expect(!skeleton("A", a, confirmed: t, status: .ok))
        _ = a.activate("A")                              // 重新聚焦：新 Token 尚未确认
        #expect(!skeleton("A", a, confirmed: t, status: .ok))
    }

    @Test func switchingTargetsShowsTheSkeletonUntilTheNewTargetConfirms() {
        var a = TranscriptActivation(); let ta = a.activate("A")
        let tb = a.activate("B")
        #expect(skeleton("B", a, confirmed: ta, status: nil))           // A→B，最近确认 A，B 未确认
        #expect(!skeleton("B", a, confirmed: ta, status: .ok))          // B 有 .ok 缓存且未确认：先显示缓存，不出骨架
        #expect(!skeleton("B", a, confirmed: tb, status: .ok))          // B 确认后
        _ = a.activate("A")                                              // B→A：最近确认是 B
        #expect(!skeleton("A", a, confirmed: tb, status: .ok))          // A→B→A：A 有 .ok 缓存，切回不出骨架
        #expect(skeleton("A", a, confirmed: tb, status: .loading))      // 被淘汰（.loading）的线程仍先骨架
    }

    @Test func settledComparesTheWholeTokenNotJustTheTarget() {
        var a = TranscriptActivation(); let old = a.activate("A")
        a.deactivate(); _ = a.activate("A")                              // 同一目标的新代次
        #expect(!TranscriptPresentation.isSettled(targetId: "A", current: a.current, confirmed: old))
        #expect(TranscriptPresentation.isSettled(targetId: "A", current: a.current, confirmed: a.current))
        #expect(!TranscriptPresentation.isSettled(targetId: "B", current: a.current, confirmed: a.current))
        #expect(!TranscriptPresentation.isSettled(targetId: "A", current: nil, confirmed: old))
    }

    @Test func onlyOkCountsAsReusableContent() {
        var a = TranscriptActivation(); let t = a.activate("A"); a.deactivate(); _ = a.activate("A")
        let nonOk: [TranscriptThread.Status?] = [nil, .loading, .unavailable, .failed("x")]
        for s in nonOk { #expect(skeleton("A", a, confirmed: t, status: s), "\(String(describing: s))") }
    }

    @Test func connectingShowsTheSkeletonLikeConnected() {
        var a = TranscriptActivation(); _ = a.activate("A")
        #expect(TranscriptPresentation.showsSkeleton(targetId: "A", link: .connecting, current: a.current, confirmed: nil, status: nil))
        #expect(!TranscriptPresentation.showsSkeleton(targetId: "A", link: .connecting, current: a.current, confirmed: nil, status: .ok))
    }

    @Test func disconnectedNeverShowsTheSkeleton() {
        var a = TranscriptActivation(); let ta = a.activate("A"); let tb = a.activate("B")
        #expect(!skeleton("B", connected: false, a, confirmed: ta, status: nil))
        #expect(!skeleton("A", connected: false, a, confirmed: tb, status: .loading))
    }

    @Test func blurDoesNotAuthorizeNetworkReads() {
        // 视觉上保留内容不等于允许读取：无激活时读取门禁仍 deferred（显示规则不触碰准入）。
        var a = TranscriptActivation(); let t = a.activate("A"); a.deactivate()
        #expect(!skeleton("A", a, confirmed: t, status: .ok))
        #expect(a.current == nil)
    }

    // MARK: content(...) 状态全覆盖（表驱动）

    private typealias S = TranscriptThread.Status
    private struct Row { let link: TranscriptLink; let settled: Bool; let status: S?; let hasContent: Bool; let expired: Bool; var stale = false; let want: TranscriptPresentation.ContentState }

    @Test func contentStateTable() {
        let fail: S = .failed("x")
        let rows: [Row] = [
            // 断线：有内容 → staleCached；无内容 → disconnected（不看 settled / expired）
            Row(link: .disconnected, settled: false, status: .ok, hasContent: true, expired: false, want: .staleCached),
            Row(link: .disconnected, settled: true, status: fail, hasContent: true, expired: true, want: .staleCached),
            Row(link: .disconnected, settled: false, status: nil, hasContent: false, expired: true, want: .disconnected),
            Row(link: .disconnected, settled: true, status: .ok, hasContent: false, expired: false, want: .disconnected),
            // 有缓存：未确认 → updating；确认 → content；读取失败/不可用 → staleCached
            Row(link: .connected, settled: false, status: .ok, hasContent: true, expired: false, want: .updating),
            Row(link: .connected, settled: false, status: .ok, hasContent: true, expired: true, want: .updating),
            Row(link: .connected, settled: true, status: .ok, hasContent: true, expired: false, want: .content),
            Row(link: .connected, settled: true, status: fail, hasContent: true, expired: false, want: .staleCached),
            Row(link: .connected, settled: true, status: .unavailable, hasContent: true, expired: false, want: .staleCached),
            Row(link: .connected, settled: false, status: fail, hasContent: true, expired: false, want: .staleCached),
            // 有内容的临时失败：status 仍是 .ok，stale 为真 → staleCached
            Row(link: .connected, settled: true, status: .ok, hasContent: true, expired: false, stale: true, want: .staleCached),
            Row(link: .connected, settled: false, status: .ok, hasContent: true, expired: false, stale: true, want: .staleCached),
            // 无缓存：未确认 → 骨架；首读截止 → noContentRetry；确认为失败/不可用 → noContentRetry
            Row(link: .connected, settled: false, status: nil, hasContent: false, expired: false, want: .skeleton),
            Row(link: .connected, settled: false, status: .loading, hasContent: false, expired: false, want: .skeleton),
            Row(link: .connected, settled: false, status: .loading, hasContent: false, expired: true, want: .noContentRetry),
            Row(link: .connected, settled: false, status: nil, hasContent: false, expired: true, want: .noContentRetry),
            Row(link: .connected, settled: true, status: fail, hasContent: false, expired: false, want: .noContentRetry),
            Row(link: .connected, settled: true, status: .unavailable, hasContent: false, expired: false, want: .noContentRetry),
            Row(link: .connected, settled: false, status: fail, hasContent: false, expired: false, want: .skeleton),   // 旧失败 + 新激活未确认：等首个应答或截止
            Row(link: .connected, settled: false, status: fail, hasContent: false, expired: true, want: .noContentRetry),
            // 连接中（冷启动 / 重连，含磁盘恢复的内容）：有内容 → updating（不是无法更新）；无内容 → 骨架，首读截止后仍可重试
            Row(link: .connecting, settled: false, status: .ok, hasContent: true, expired: false, want: .updating),
            Row(link: .connecting, settled: false, status: .ok, hasContent: true, expired: true, want: .updating),
            Row(link: .connecting, settled: false, status: .ok, hasContent: true, expired: false, stale: true, want: .updating),
            Row(link: .connecting, settled: false, status: fail, hasContent: true, expired: false, want: .updating),
            Row(link: .connecting, settled: false, status: nil, hasContent: false, expired: false, want: .skeleton),
            Row(link: .connecting, settled: false, status: .loading, hasContent: false, expired: false, want: .skeleton),
            Row(link: .connecting, settled: false, status: nil, hasContent: false, expired: true, want: .noContentRetry),
            Row(link: .connecting, settled: false, status: .ok, hasContent: false, expired: false, want: .updating),
            // 空会话（.ok、没有条目）：不盖骨架
            Row(link: .connected, settled: false, status: .ok, hasContent: false, expired: false, want: .updating),
            Row(link: .connected, settled: true, status: .ok, hasContent: false, expired: false, want: .content),
            // 已确认但状态还是 loading（不应发生）：不卡骨架
            Row(link: .connected, settled: true, status: .loading, hasContent: false, expired: false, want: .content),
        ]
        for r in rows {
            let got = TranscriptPresentation.contentState(link: r.link, settled: r.settled, status: r.status, hasContent: r.hasContent, stale: r.stale, firstReadExpired: r.expired)
            #expect(got == r.want, "link=\(r.link) settled=\(r.settled) status=\(String(describing: r.status)) hasContent=\(r.hasContent) expired=\(r.expired) → \(got)")
        }
    }

    @Test func contentWithFailureAndUnconfirmedDiffersFromShowsSkeleton() {
        // 有内容 + failed/unavailable + 未确认：contentState 是 staleCached（保留内容），而 showsSkeleton 只看 status（!= .ok → true）。
        // 视图以 contentState 为准；Mac 的真实失败路径里有内容时 status 仍是 .ok（stale=true），不会出现这个组合。
        var a = TranscriptActivation(); _ = a.activate("A")
        for st in [S.unavailable, .failed("x")] {
            #expect(TranscriptPresentation.contentState(link: .connected, settled: false, status: st, hasContent: true, stale: false, firstReadExpired: false) == .staleCached)
            #expect(TranscriptPresentation.showsSkeleton(targetId: "A", link: .connected, current: a.current, confirmed: nil, status: st))
        }
    }

    @Test func contentSkeletonImpliesShowsSkeletonRule() {
        // content == .skeleton 时 showsSkeleton 一定为 true（骨架只在已连接、未确认、没有 .ok 缓存时出现）；反向不要求：
        // showsSkeleton 看不到 hasContent / 首读截止，两端视图以 contentState(...) 为准。
        var a = TranscriptActivation(); _ = a.activate("A")
        let statuses: [S?] = [nil, .loading, .ok, .unavailable, .failed("x")]
        for st in statuses { for hasContent in [false, true] { for expired in [false, true] {
            let c = TranscriptPresentation.contentState(link: .connected, settled: false, status: st, hasContent: hasContent, stale: false, firstReadExpired: expired)
            let s = TranscriptPresentation.showsSkeleton(targetId: "A", link: .connected, current: a.current, confirmed: nil, status: st)
            if c == .skeleton { #expect(s) }
        } } }
    }
}
