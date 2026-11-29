import Foundation
import Testing
@testable import PalmhelmKit

// #160 Kit K2b（A2-plan2b）：领取的解码、卡片与动作、分组置灰、结果分类、请求形状；以及历史的解码、分页、
// 派发状态映射与再派。B3/B4 尚未实现，契约以附录为准（见交接包的「不一致项」）。
@Suite(.serialized) struct IssueTaskClaimTests {
    static let sid = "0123456789abcdef"
    static let hex = "0123456789abcdef0123456789abcdef"

    final class ClaimStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var body = Data()
        nonisolated(unsafe) static var last: URLRequest?
        nonisolated(unsafe) static var lastBody: Data?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            ClaimStub.last = request
            ClaimStub.lastBody = request.httpBody ?? ClaimStub.readStream(request.httpBodyStream)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: ClaimStub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
        static func readStream(_ stream: InputStream?) -> Data? {
            guard let stream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            return data
        }
    }

    static func client() -> BridgeClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ClaimStub.self]
        return BridgeClient(endpoint: BridgeEndpoint(host: "127.0.0.1", port: 9), token: "tok", session: URLSession(configuration: cfg))
    }

    static func options(targets: String = #"[{"targetId":"t1","label":"A","destinationVersion":"v1"},{"targetId":"t2","label":"B","destinationVersion":"v2"},{"targetId":"t3","label":"C","destinationVersion":null,"reason":"busy"}]"#,
                        claims: Bool = true, history: Bool = true, templateVersion: Int = 1, intents: String = #"["implement","analyze","review"]"#,
                        canManage: Bool = false, recommendFor: String? = nil) throws -> IssueTaskOptions {
        let rec = recommendFor.map { ",\"recommendFor\":\"\($0)\"" } ?? ""
        let json = #"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true,"readV2Supported":true,"viewerKnown":true,"canManageSources":\#(canManage)},"sources":[{"sourceId":"\#(sid)","repo":"octo/handoff"}],"targets":\#(targets),"maxPromptUnits":8000,"issueDispatchV2":{"intents":\#(intents),"templateVersion":\#(templateVersion),"claims":\#(claims),"history":\#(history)}\#(rec)}"#
        return try JSONDecoder().decode(IssueTaskOptions.self, from: Data(json.utf8))
    }

    static func detail(known: String?, claim: String?) throws -> IssueTaskDetail {
        var fields = #""number":7,"title":"t","state":"closed","updatedAt":"2026-11-01T00:00:00Z","url":"https://github.com/octo/handoff/issues/7","body":"b","sourceVersion":"v""#
        if let known { fields += #","claimHistoryKnown":\#(known)"# }
        if let claim { fields += #","claim":\#(claim)"# }
        return try JSONDecoder().decode(IssueTaskDetail.self, from: Data("{\(fields)}".utf8))
    }

    static let holding = #"{"claimId":"\#(hex)","generation":"7","status":"holding","targetId":"t1","holderLabel":"A","lastCheckedAt":1700000000000}"#

    // 1. 解码：领取字段与未知状态
    @Test func detailDecodesClaimAndUnknownStatusFallsBack() throws {
        let d = try Self.detail(known: "true", claim: Self.holding)
        #expect(d.claimHistoryKnown == true)
        #expect(d.claim?.state == .holding && d.claim?.targetId == "t1")
        #expect(d.claim?.lastChecked != nil)
        let legacy = try Self.detail(known: nil, claim: nil)
        #expect(legacy.claimHistoryKnown == nil && legacy.claim == nil)
        let odd = try JSONDecoder().decode(IssueTaskClaim.self, from: Data(#"{"claimId":"\#(Self.hex)","generation":"1","status":"future"}"#.utf8))
        #expect(odd.state == .unknown)
    }

    // 2. 卡片：能力位与 claimHistoryKnown 缺失时只能是 unsupported，绝不显示「未领取」
    @Test func claimCardNeverShowsUnclaimedWithoutEvidence() throws {
        let v2 = try Self.options()
        let known = try Self.detail(known: "true", claim: nil)
        let unknownFlag = try Self.detail(known: "false", claim: nil)
        let absent = try Self.detail(known: nil, claim: nil)
        let noCap = try Self.options(claims: false)
        let oldOptions = try Self.options(templateVersion: 2)
        #expect(IssueTaskClaimCard.make(options: v2, detail: known) == .unclaimed)
        #expect(IssueTaskClaimCard.make(options: v2, detail: unknownFlag) == .historyUnknown)
        #expect(IssueTaskClaimCard.make(options: v2, detail: absent) == .unsupported)
        #expect(IssueTaskClaimCard.make(options: noCap, detail: known) == .unsupported)
        #expect(IssueTaskClaimCard.make(options: oldOptions, detail: known) == .unsupported)
        #expect(IssueTaskClaimCard.make(options: nil, detail: known) == .unsupported)
    }

    // 3. 动作：只读两项都假；无管理权限的 control 只能核对；暂停两项都假；会话失效时主按钮是释放
    @Test func claimActionsFollowDeviceAndState() throws {
        let card = IssueTaskClaimCard.claimed(try JSONDecoder().decode(IssueTaskClaim.self, from: Data(Self.holding.utf8)))
        let readOnly = IssueTaskClaimActions.make(card: card, issueClosed: true, macLocal: false, control: false, paused: false, canManageSources: true)
        #expect(!readOnly.canCheck && !readOnly.canRelease && readOnly.emphasize == nil)
        let plainControl = IssueTaskClaimActions.make(card: card, issueClosed: true, macLocal: false, control: true, paused: false, canManageSources: false)
        #expect(plainControl.canCheck && !plainControl.canRelease && plainControl.emphasize == .check)
        let paused = IssueTaskClaimActions.make(card: card, issueClosed: true, macLocal: false, control: true, paused: true, canManageSources: true)
        #expect(!paused.canCheck && !paused.canRelease)
        let mac = IssueTaskClaimActions.make(card: card, issueClosed: false, macLocal: true, control: false, paused: true, canManageSources: false)
        #expect(mac.canCheck && mac.canRelease)
        let invalid = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "target_invalid")
        let release = IssueTaskClaimActions.make(card: .claimed(invalid), issueClosed: false, macLocal: false, control: true, paused: false, canManageSources: true)
        #expect(release.emphasize == .release)
        let none = IssueTaskClaimActions.make(card: .unclaimed, issueClosed: true, macLocal: true, control: true, paused: false, canManageSources: true)
        #expect(!none.canCheck && !none.canRelease)
    }

    // 4. 分组：持有者留在原组并带「领取中」；其余可用目标置灰并排在原不可用目标之前；无 claim 与旧结果一致
    @Test func claimGroupingBlocksOtherUsableTargets() throws {
        let o = try Self.options()
        let base = IssueTaskTargets.group(o, requestedSourceId: nil)
        #expect(IssueTaskTargets.group(o, requestedSourceId: nil, claim: nil) == base)

        let claim = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding", targetId: "t1")
        let held = IssueTaskTargets.group(o, requestedSourceId: nil, claim: claim)
        #expect(held.others.map(\.id) == ["t1"] && held.others.first?.blockedReason == nil)
        #expect(held.unavailable.map(\.id) == ["t2", "t3"])
        #expect(held.unavailable.first?.blockedReason != nil)

        let noHolder = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding")
        let all = IssueTaskTargets.group(o, requestedSourceId: nil, claim: noHolder)
        #expect(all.others.isEmpty)
        #expect(all.unavailable.map(\.id) == ["t1", "t2", "t3"])
    }

    @Test func claimHolderInRecommendedGetsReason() throws {
        let o = try Self.options(targets: #"[{"targetId":"t1","label":"A","destinationVersion":"v1","repoMatch":true},{"targetId":"t2","label":"B","destinationVersion":"v2"}]"#, recommendFor: Self.sid)
        let claim = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding", targetId: "t1")
        let g = IssueTaskTargets.group(o, requestedSourceId: Self.sid, claim: claim)
        #expect(g.recommended.first?.id == "t1" && g.recommended.first?.reasons.first == .claimHolder)
    }

    // 5. 锁定会话与持有者名称
    @Test func lockedTargetAndHolderName() throws {
        let o = try Self.options()
        let claim = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding", targetId: "t1", holderLabel: "X")
        #expect(IssueTaskTargets.lockedTargetBlocked("t1", claim: claim, options: o) == nil)
        #expect(IssueTaskTargets.lockedTargetBlocked("t2", claim: claim, options: o) != nil)
        #expect(IssueTaskTargets.lockedTargetBlocked("t2", claim: nil, options: o) == nil)
        // 名称顺序：options 的显示名 → holderLabel → 无
        #expect(IssueTaskClaimCopy.holderName(claim: claim, options: o) == "A")
        let other = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding", targetId: "gone", holderLabel: "X")
        #expect(IssueTaskClaimCopy.holderName(claim: other, options: o) == "X")
        let none = IssueTaskClaim(claimId: Self.hex, generation: "7", status: "holding")
        #expect(IssueTaskClaimCopy.holderName(claim: none, options: o) == nil)
    }

    // 6. 结果分类与是否刷新
    @Test func claimOutcomesClassifyAndRefresh() {
        #expect(IssueTaskFlow.claimOutcome(.success(IssueTaskClaimResult(released: true, cancelledCount: 0, mayStillRun: false))) == .released(cancelled: 0, mayStillRun: false))
        let still = IssueTaskClaimResult(released: false, cancelledCount: 0, mayStillRun: false, lastCheckedAt: 5, status: "needs_check")
        #expect(IssueTaskFlow.claimOutcome(.success(still)) == .stillHeld(state: .needsCheck, lastCheckedAt: 5))
        let http = IssueTaskError.http(status: 409, code: "claim_changed", reason: nil, holderLabel: nil)
        #expect(IssueTaskFlow.claimOutcome(.failure(http)) == .refused(code: "claim_changed"))
        #expect(IssueTaskFlow.claimOutcome(.failure(URLError(.timedOut))) == .unknown)
        #expect(!IssueTaskFlow.claimRefreshesDetail(.refused(code: "busy")))
        #expect(!IssueTaskFlow.claimRefreshesDetail(.refused(code: "shutting_down")))
        #expect(IssueTaskFlow.claimRefreshesDetail(.refused(code: "source_changed")))
        #expect(IssueTaskFlow.claimRefreshesDetail(.unknown))
        #expect(IssueTaskClaimCopy.outcome(.released(cancelled: 2, mayStillRun: true)).contains("2"))
    }

    // 7. 请求体逐字与请求形状；非法 claimId 或 generation 不发请求
    @Test func claimBodiesAndRequestsAreExact() async throws {
        #expect(String(decoding: IssueTaskClaimBody.check(generation: "7"), as: UTF8.self) == #"{"generation":"7"}"#)
        #expect(String(decoding: IssueTaskClaimBody.release(generation: "7"), as: UTF8.self) == #"{"confirmed":true,"generation":"7"}"#)

        ClaimStub.body = Data(#"{"released":true,"cancelledCount":0,"mayStillRun":false}"#.utf8)
        ClaimStub.last = nil
        let c = Self.client()
        _ = try await c.issueTaskClaimRelease(claimId: Self.hex, generation: "7")
        #expect(ClaimStub.last?.httpMethod == "POST")
        #expect(ClaimStub.last?.url?.path == "/v1/issue-tasks/claims/\(Self.hex)/release")
        #expect(String(decoding: ClaimStub.lastBody ?? Data(), as: UTF8.self) == #"{"confirmed":true,"generation":"7"}"#)

        ClaimStub.last = nil
        await #expect(throws: BridgeError.self) { try await c.issueTaskClaimCheck(claimId: "ABC", generation: "7") }
        await #expect(throws: BridgeError.self) { try await c.issueTaskClaimCheck(claimId: Self.hex, generation: "07") }
        #expect(ClaimStub.last == nil, "非法参数不发请求")
    }

    // 8. 历史请求：默认无 query；limit 截到 1–50；sourceId 校验；游标原样
    @Test func historyRequestShape() async throws {
        #expect(IssueTaskHistoryQuery(limit: 500).limit == 50 && IssueTaskHistoryQuery(limit: 0).limit == 1)
        ClaimStub.body = Data(#"{"items":[],"nextCursor":null}"#.utf8)
        let c = Self.client()
        ClaimStub.last = nil
        _ = try await c.issueTaskHistory(IssueTaskHistoryQuery(), cursor: nil)
        #expect(ClaimStub.last?.url?.query == nil)
        _ = try await c.issueTaskHistory(IssueTaskHistoryQuery(limit: 50, sourceId: Self.sid), cursor: "a+b=")
        let items = URLComponents(url: ClaimStub.last?.url ?? URL(string: "http://x")!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items == [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "sourceId", value: Self.sid), URLQueryItem(name: "cursor", value: "a+b=")])
        ClaimStub.last = nil
        await #expect(throws: BridgeError.self) { try await c.issueTaskHistory(IssueTaskHistoryQuery(sourceId: "XYZ"), cursor: nil) }
        #expect(ClaimStub.last == nil)
    }

    // 9. 历史解码：四类行、固定键缺失即失败；派发状态映射
    @Test func historyRowsDecodeByKind() throws {
        let json = #"{"items":[{"id":"h1","acceptedAt":1700000000000,"dispatchState":"done","sourceHidden":false,"source":{"kind":"github","sourceId":"\#(Self.sid)","number":7,"url":"https://github.com/octo/handoff/issues/7"},"target":{"id":"t1","available":true},"intent":"review","eventKey":"e1","claimReleased":true},{"id":"h2","acceptedAt":1,"dispatchState":"queued","sourceHidden":false,"source":{"kind":"manual"},"target":{"id":"t2","available":false}},{"id":"h3","acceptedAt":2,"dispatchState":"rejected","sourceHidden":true}],"nextCursor":"c"}"#
        let page = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(json.utf8))
        #expect(page.nextCursor == "c" && page.items.map(\.kind) == [.github, .manual, .hidden])
        #expect(page.items[0].claimReleased == true && page.items[1].claimReleased == nil)
        #expect(IssueTaskHistoryActions.canRedispatch(page.items[0], control: true, paused: false, dispatchEnabled: true))
        #expect(!IssueTaskHistoryActions.canRedispatch(page.items[1], control: true, paused: false, dispatchEnabled: true))
        #expect(!IssueTaskHistoryActions.canRedispatch(page.items[0], control: false, paused: false, dispatchEnabled: true))
        #expect(!IssueTaskHistoryActions.canRedispatch(page.items[2], control: true, paused: false, dispatchEnabled: true))
        #expect(IssueTaskHistoryActions.canOpenTask(page.items[0]) && !IssueTaskHistoryActions.canOpenTask(page.items[1]))
        #expect(IssueTaskHistoryCopy.releasedNote(page.items[0]) != nil && IssueTaskHistoryCopy.releasedNote(page.items[1]) == nil)

        let missing = #"{"items":[{"id":"x","acceptedAt":1,"dispatchState":"done"}],"nextCursor":null}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(missing.utf8)) }

        #expect(IssueTaskHistoryPhase("queued") == .outgoing(.queued))
        #expect(IssueTaskHistoryPhase("sending") == .outgoing(.dispatching))
        #expect(IssueTaskHistoryPhase("expired_uncertain") == .outgoing(.queueStopped))
        #expect(IssueTaskHistoryPhase("paused") == .outgoing(.stoppedUncertain))
        #expect(IssueTaskHistoryPhase("future") == .unavailable)
    }

    // 10. 历史分页：不受 5 页限制；按 id 去重；末页为 null 时结束
    @Test func historyPagerIsNotCappedAtFivePages() throws {
        var pager = IssueTaskPager<IssueTaskHistoryItem>(maxPages: Int.max)
        var request = pager.start(key: "history|*|20")
        for page in 1...6 {
            let row = #"{"id":"r\#(page)","acceptedAt":\#(page),"dispatchState":"done","sourceHidden":false}"#
            let cursor = page < 6 ? "c\(page)" : nil
            let json = #"{"items":[\#(row),\#(row)],"nextCursor":\#(cursor.map { "\"\($0)\"" } ?? "null")}"#
            let decoded = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(json.utf8))
            let accepted = pager.accept(decoded.items, hasMore: decoded.nextCursor != nil, nextCursor: decoded.nextCursor, for: request)
            #expect(accepted)
            if let next = pager.next() { request = next }
        }
        #expect(pager.items.count == 6, "同 id 的重复行只保留一条")
        #expect(pager.phase == .end)
    }

    // 11. 能力位：intents 取交集，空集回落 implement；claims、history 都要求 templateVersion == 1
    @Test func capabilityRulesForIntentsAndFlags() throws {
        let review = try Self.options(intents: #"["review"]"#)
        let unknownOnly = try Self.options(intents: #"["unknown"]"#)
        let future = try Self.options(templateVersion: 2)
        let full = try Self.options()
        let noHistory = try Self.options(history: false)
        #expect(IssueTaskRules.intents(review) == [.review])
        #expect(IssueTaskRules.intents(unknownOnly) == [])   // K5：能力位声明但 Kit 不认识的意图得到空集合，与草稿的预览门禁一致
        #expect(IssueTaskRules.intents(future) == [.implement])
        #expect(IssueTaskRules.claimsSupported(full) && IssueTaskRules.historySupported(full))
        #expect(!IssueTaskRules.historySupported(noHistory))
        #expect(!IssueTaskRules.claimsSupported(future))
    }

    // 12. 历史的来源标题与会话名
    @Test func historyTitleAndTargetCopy() throws {
        let o = try Self.options()
        let item = try JSONDecoder().decode(IssueTaskHistoryItem.self, from: Data(#"{"id":"h","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"github","sourceId":"\#(Self.sid)","number":7},"target":{"id":"t3","label":"fallback","available":false}}"#.utf8))
        #expect(IssueTaskHistoryCopy.title(item, sources: o.sources) == "octo/handoff #7")
        let fromURL = try JSONDecoder().decode(IssueTaskHistoryItem.self, from: Data(#"{"id":"h","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"github","number":9,"url":"https://github.com/a/b/issues/9"}}"#.utf8))
        #expect(IssueTaskHistoryCopy.title(fromURL, sources: []) == "a/b #9")
        // 会话名取 options 的显示名（C），不可用时追加后缀；断言只看前缀，避免依赖显示语言。
        #expect(IssueTaskHistoryCopy.target(item, options: o)?.hasPrefix("C") == true)
    }
}

// A2-008 补修：11 个派发状态的 phase 与文案、历史恢复映射、换 key 令牌作废、领取文案映射、查看任务门禁。
@Suite struct IssueTaskReviewFixTests {
    static let sid = "0123456789abcdef"

    static func item(_ json: String) throws -> IssueTaskHistoryItem {
        try JSONDecoder().decode(IssueTaskHistoryItem.self, from: Data(json.utf8))
    }

    @Test func everyDispatchStateMapsToPhaseAndLabel() throws {
        let cases: [(String, OutgoingPhase?)] = [
            ("queued", .queued), ("sending", .dispatching), ("delivered", .delivered), ("done", .done),
            ("withdrawn", .withdrawn), ("expired", .expired), ("expired_uncertain", .queueStopped),
            ("unknown", .unknown), ("rejected", .rejected), ("paused", .stoppedUncertain), ("future", nil),
        ]
        for (raw, expected) in cases {
            let phase = IssueTaskHistoryPhase(raw)
            if let expected {
                #expect(phase == .outgoing(expected), "\(raw)")
            } else {
                #expect(phase == .unavailable, "\(raw)")
            }
            let row = try Self.item(#"{"id":"h","acceptedAt":1,"dispatchState":"\#(raw)","sourceHidden":true}"#)
            let label = IssueTaskHistoryCopy.stateLabel(row)
            if let expected {
                #expect(label == OutgoingStatus.label(expected), "\(raw)")
            } else {
                #expect(label == KitL10n.string("状态不可用"), "\(raw)")
            }
        }
    }

    @Test func recoveryMapsByCodeAndHasNotice() {
        func http(_ code: String) -> Error { IssueTaskError.http(status: 409, code: code, reason: nil, holderLabel: nil) }
        #expect(IssueTaskHistoryRecovery.forError(http("source_changed")) == .restartFirstPage)
        #expect(IssueTaskHistoryRecovery.forError(http("not_found")) == .clearSourceFilter)
        #expect(IssueTaskHistoryRecovery.forError(http("bad_request")) == .none)
        #expect(IssueTaskHistoryRecovery.forError(URLError(.timedOut)) == .none)
        #expect(IssueTaskHistoryCopy.recoveryNotice(.restartFirstPage) == IssueTaskHistoryCopy.recordsChanged)
        #expect(IssueTaskHistoryCopy.recoveryNotice(.clearSourceFilter) == IssueTaskHistoryCopy.repoNoLongerAllowed)
        #expect(IssueTaskHistoryCopy.recoveryNotice(.none) == nil)
    }

    @Test func changingPagerKeyDiscardsInFlightHistoryPage() throws {
        var pager = IssueTaskPager<IssueTaskHistoryItem>(maxPages: Int.max)
        let old = pager.start(key: IssueTaskHistoryQuery(limit: 20).pagerKey)
        let new = pager.start(key: IssueTaskHistoryQuery(limit: 20, sourceId: Self.sid).pagerKey)
        let page = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(
            #"{"items":[{"id":"h","acceptedAt":1,"dispatchState":"done","sourceHidden":true}],"nextCursor":null}"#.utf8))
        let oldAccepted = pager.accept(page, for: old)
        #expect(!oldAccepted, "换 key 后旧页作废")
        #expect(pager.items.isEmpty)
        let newAccepted = pager.accept(page, for: new)
        #expect(newAccepted)
        #expect(pager.items.count == 1 && pager.phase == .end)
    }

    @Test func claimOutcomeCopyMapsUnsupportedAndGenericFailures() {
        let unsupported = IssueTaskFlow.claimOutcome(.failure(IssueTaskError.unsupported))
        #expect(unsupported == .refused(code: "bridge_unsupported"))
        #expect(IssueTaskClaimCopy.outcome(unsupported) == KitL10n.string("这台 Bridge 还不支持领取，请升级 Bridge。"))
        let internalError = IssueTaskFlow.claimOutcome(.failure(IssueTaskError.http(status: 500, code: "internal", reason: nil, holderLabel: nil)))
        #expect(IssueTaskClaimCopy.outcome(internalError) == KitL10n.string("领取失败，请刷新后再试。"))
        #expect(IssueTaskClaimCopy.outcome(.unknown) == KitL10n.string("没能确认结果，请刷新后查看。"))
    }

    @Test func canOpenTaskRequiresEventKeyVisibleKindAndAvailableTarget() throws {
        let ok = try Self.item(#"{"id":"a","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"manual"},"eventKey":"e","target":{"id":"t","available":true}}"#)
        #expect(IssueTaskHistoryActions.canOpenTask(ok))
        let noKey = try Self.item(#"{"id":"b","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"manual"},"target":{"id":"t","available":true}}"#)
        #expect(!IssueTaskHistoryActions.canOpenTask(noKey))
        let emptyKey = try Self.item(#"{"id":"b2","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"manual"},"eventKey":"","target":{"id":"t","available":true}}"#)
        #expect(!IssueTaskHistoryActions.canOpenTask(emptyKey))
        let unknownKind = try Self.item(#"{"id":"c","acceptedAt":1,"dispatchState":"done","sourceHidden":false,"source":{"kind":"x"},"eventKey":"e","target":{"id":"t","available":true}}"#)
        #expect(!IssueTaskHistoryActions.canOpenTask(unknownKind))
        let hidden = try Self.item(#"{"id":"d","acceptedAt":1,"dispatchState":"done","sourceHidden":true,"eventKey":"e","target":{"id":"t","available":true}}"#)
        #expect(!IssueTaskHistoryActions.canOpenTask(hidden))
    }
}

@Suite struct IssueTaskGenerationTests {
    @Test func generationRejectsOverflowAndAcceptsInt64Range() {
        #expect(IssueTaskClaimBody.validGeneration("1"))
        #expect(IssueTaskClaimBody.validGeneration("9223372036854775807"), "Int64 最大值须接受")
        #expect(!IssueTaskClaimBody.validGeneration("9999999999999999999"), "19 位溢出须拒绝")
        #expect(!IssueTaskClaimBody.validGeneration("0"))
        #expect(!IssueTaskClaimBody.validGeneration("+5"))
        #expect(!IssueTaskClaimBody.validGeneration("05"))
    }
}

@Suite struct IssueTaskClaimChangedTests {
    @Test func claimChangedRefreshesDetail() {
        #expect(IssueTaskFlow.recovery(for: "claim_changed") == .refreshDetail)
    }
}
