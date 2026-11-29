import Foundation
import Testing
@testable import PalmhelmKit

// #160 Kit 第二部分 K2a（A2-plan2 §4 与 delta §4）：v2 请求编码与兼容、草稿过期、评论勾选、结果分类、待核对记录、
// removeSource 的 generation、预算与文案。
@Suite(.serialized) struct IssueTaskDispatchV2Tests {
    // 改动前捕获的旧草稿请求（d56e287），键顺序不稳定，比较时规范化为排序后的 JSON 对象。
    static let golden_gh_preview = #"""
    {"ackClosed": false, "destinationVersion": "dv", "instructions": "补充", "source": {"kind": "github", "number": 21, "sourceId": "0123456789abcdef", "version": "sv"}, "targetId": "target:a"}
    """#
    static let golden_gh_create = #"""
    {"ackClosed": false, "clientMsgId": "11111111-1111-4111-8111-111111111111", "destinationVersion": "dv", "instructions": "补充", "source": {"kind": "github", "number": 21, "sourceId": "0123456789abcdef", "version": "sv"}, "targetId": "target:a", "textDigest": "d1"}
    """#
    static let golden_manual_preview = #"""
    {"ackClosed": false, "destinationVersion": "dv", "instructions": "", "source": {"description": "描述", "kind": "manual", "referenceUrl": "https://github.com/o/r/issues/7", "title": "标题"}, "targetId": "target:a"}
    """#
    static let golden_manual_create = #"""
    {"ackClosed": false, "clientMsgId": "11111111-1111-4111-8111-111111111111", "destinationVersion": "dv", "instructions": "", "source": {"description": "描述", "kind": "manual", "referenceUrl": "https://github.com/o/r/issues/7", "title": "标题"}, "targetId": "target:a", "textDigest": "d1"}
    """#

    static func canonical(_ json: String) throws -> NSDictionary {
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
    }
    static func encodeJSON<T: Encodable>(_ v: T) throws -> String {
        String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
    }
    static func comments(_ json: String) throws -> [IssueTaskComment] {
        try JSONDecoder().decode([IssueTaskComment].self, from: Data(json.utf8))
    }
    static func detail(_ number: Int = 21) throws -> IssueTaskDetail {
        try JSONDecoder().decode(IssueTaskDetail.self, from: Data(#"{"number":\#(number),"title":"t","state":"open","updatedAt":"u","url":"https://github.com/o/r/issues/\#(number)","body":"b","sourceVersion":"sv"}"#.utf8))
    }
    static func preview(_ previewVersion: String? = nil) throws -> IssueTaskPreview {
        let pv = previewVersion.map { ",\"previewVersion\":\"\($0)\"" } ?? ""
        return try JSONDecoder().decode(IssueTaskPreview.self, from: Data(#"{"text":"x","textDigest":"d1","destinationVersion":"dv","sourceVersion":"sv"\#(pv)}"#.utf8))
    }
    static func v2Options() throws -> IssueTaskOptions {
        try JSONDecoder().decode(IssueTaskOptions.self, from: Data(#"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[],"targets":[],"maxPromptUnits":8000,"issueDispatchV2":{"intents":["implement","analyze","review"],"templateVersion":1,"claims":true,"history":true}}"#.utf8))
    }
    static func oldOptions() throws -> IssueTaskOptions {
        try JSONDecoder().decode(IssueTaskOptions.self, from: Data(#"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[],"targets":[],"maxPromptUnits":8000}"#.utf8))
    }
    static let commentsJSON = #"""
    [{"id":"1","author":"a","body":"one","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"v1"},
     {"id":"2","author":"a","body":"two","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"v2"},
     {"id":"3","author":"a","body":"","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"placeholder":"sensitive","version":"v3"},
     {"id":"4","author":"a","body":"four","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":false,"version":"v4"}]
    """#

    // 1. 旧草稿：请求的键集合与值与改动前逐项相同（键顺序不稳定，比较规范化后的对象）。
    @Test func oldDraftRequestsMatchPreChangeBytesAfterCanonicalization() throws {
        var gh = IssueTaskDraft()
        gh.source = .github
        gh.targetId = "target:a"
        gh.destinationVersion = "dv"
        gh.sourceId = "0123456789abcdef"
        gh.issue = try Self.detail()
        gh.instructions = "补充"
        gh.setPreview(try Self.preview())
        #expect(try Self.canonical(Self.encodeJSON(gh.previewRequest())) == Self.canonical(Self.golden_gh_preview))
        #expect(try Self.canonical(Self.encodeJSON(gh.createRequest(clientMsgId: "11111111-1111-4111-8111-111111111111"))) == Self.canonical(Self.golden_gh_create))

        var manual = IssueTaskDraft()
        manual.source = .manual
        manual.targetId = "target:a"
        manual.destinationVersion = "dv"
        manual.title = "标题"
        manual.description = "描述"
        manual.referenceUrl = "https://github.com/o/r/issues/7"
        manual.setPreview(try Self.preview())
        #expect(try Self.canonical(Self.encodeJSON(manual.previewRequest())) == Self.canonical(Self.golden_manual_preview))
        #expect(try Self.canonical(Self.encodeJSON(manual.createRequest(clientMsgId: "11111111-1111-4111-8111-111111111111"))) == Self.canonical(Self.golden_manual_create))
    }

    // 2. v2 草稿：GitHub 带 templateVersion、intent 与有序 comments；manual 与空评论不带 comments；Create 带 previewVersion。
    @Test func v2DraftEncodesOrderedCommentsAndPreviewVersion() throws {
        var d = IssueTaskDraft()
        d.source = .github
        d.targetId = "target:a"
        d.destinationVersion = "dv"
        d.sourceId = "0123456789abcdef"
        d.issue = try Self.detail()
        d.syncDispatchCapability(try Self.v2Options())
        d.intent = .analyze
        let list = try Self.comments(Self.commentsJSON)
        // 先选第二条，再选第一条：请求里按列表顺序排列。
        #expect(d.toggleComment(list[1], in: list) == .added)
        #expect(d.toggleComment(list[0], in: list) == .added)
        d.setPreview(try Self.preview("abcd"))
        let pre = try Self.canonical(Self.encodeJSON(d.previewRequest()))
        #expect(pre["templateVersion"] as? Int == 1)
        #expect(pre["intent"] as? String == "analyze")
        let refs = pre["comments"] as? [[String: String]]
        #expect(refs == [["id": "1", "version": "v1"], ["id": "2", "version": "v2"]])
        let create = try Self.canonical(Self.encodeJSON(d.createRequest(clientMsgId: "11111111-1111-4111-8111-111111111111")))
        #expect(create["previewVersion"] as? String == "abcd")

        var manual = IssueTaskDraft()
        manual.source = .manual
        manual.targetId = "target:a"
        manual.destinationVersion = "dv"
        manual.title = "t"
        manual.description = "d"
        manual.syncDispatchCapability(try Self.v2Options())
        manual.setPreview(try Self.preview("abcd"))
        let m = try Self.canonical(Self.encodeJSON(manual.previewRequest()))
        #expect(m["comments"] == nil, "manual 不带 comments")
        #expect(m["templateVersion"] as? Int == 1)
    }

    // 2b. v2 下没有 previewVersion 的预览不能确认。
    @Test func createWithoutPreviewVersionIsNilInV2() throws {
        var d = IssueTaskDraft()
        d.source = .github
        d.targetId = "target:a"
        d.destinationVersion = "dv"
        d.sourceId = "0123456789abcdef"
        d.issue = try Self.detail()
        d.syncDispatchCapability(try Self.v2Options())
        d.setPreview(try Self.preview())
        #expect(d.createRequest(clientMsgId: "11111111-1111-4111-8111-111111111111") == nil)
    }

    // 3. 请求编码再解码后相等（GitHub 与手工、带或不带 v2）；未知键被忽略。
    @Test func requestRoundTripsForBothSourcesWithAndWithoutV2() throws {
        let cases: [IssueTaskRequest] = [
            IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .github(sourceId: "0123456789abcdef", number: 1, version: "sv"), instructions: "i", ackClosed: false),
            IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .manual(title: "t", description: "d", referenceUrl: nil), instructions: "", ackClosed: true, clientMsgId: "c", textDigest: "x"),
            IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .github(sourceId: "0123456789abcdef", number: 1, version: "sv"), instructions: "i", ackClosed: false,
                             clientMsgId: "c", textDigest: "x", templateVersion: 1, intent: .review, comments: [IssueTaskCommentRef(id: "1", version: "v1")], previewVersion: "pv"),
        ]
        for r in cases {
            let back = try JSONDecoder().decode(IssueTaskRequest.self, from: JSONEncoder().encode(r))
            #expect(back == r)
        }
        let extra = Data(#"{"targetId":"t","destinationVersion":"dv","source":{"kind":"manual","title":"t","description":"d"},"instructions":"","ackClosed":false,"unknownFutureKey":1}"#.utf8)
        #expect(try JSONDecoder().decode(IssueTaskRequest.self, from: extra).targetId == "t")
    }

    // 4. 解码 v2 预览响应与带 version 的评论；canAddToTask 的四种组合。
    @Test func decodesV2PreviewAndCommentVersions() throws {
        let p = try JSONDecoder().decode(IssueTaskPreview.self, from: Data(#"{"text":"x","textDigest":"d","destinationVersion":"dv","sourceVersion":null,"intent":"analyze","templateVersion":1,"previewVersion":"pv"}"#.utf8))
        #expect(p.intent == "analyze" && p.templateVersion == 1 && p.previewVersion == "pv")
        let list = try Self.comments(Self.commentsJSON)
        #expect(list[0].canAddToTask, "正常")
        #expect(list[1].canAddToTask, "正常")
        #expect(!list[2].canAddToTask, "占位不能加入")
        #expect(!list[3].canAddToTask, "不可选")
        let noVersion = try JSONDecoder().decode(IssueTaskComment.self, from: Data(#"{"id":"9","author":"a","body":"b","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true}"#.utf8))
        #expect(!noVersion.canAddToTask, "版本缺失不能加入")
    }

    // 5. 逐个字段修改：预览作废、保留旧正文、标记原因；采纳新预览后清空；旧 revision 的结果被丢弃。
    @Test func editsExpirePreviewWithReasonAndAcceptClearsIt() throws {
        func fresh() throws -> IssueTaskDraft {
            var d = IssueTaskDraft()
            d.source = .github
            d.targetId = "t"
            d.destinationVersion = "dv"
            d.sourceId = "0123456789abcdef"
            d.issue = try Self.detail()
            d.setPreview(try Self.preview())
            return d
        }
        let cases: [(IssueTaskDraftField, (inout IssueTaskDraft) -> Void)] = [
            (.instructions, { $0.instructions = "新" }),
            (.intent, { $0.intent = .review }),
            (.target, { $0.destinationVersion = "dv2" }),
            (.issue, { $0.issue = try? Self.detail(22) }),
            (.other, { $0.ackClosed = true }),
        ]
        for (field, edit) in cases {
            var d = try fresh()
            let started = d.revision
            edit(&d)
            #expect(d.preview == nil, "\(field)")
            #expect(d.expiredPreview != nil, "\(field) keeps old text")
            #expect(d.expiredBy == field, "\(field)")
            #expect(!d.acceptPreview(try Self.preview(), startedAt: started), "旧 revision 被丢弃")
            #expect(d.acceptPreview(try Self.preview(), startedAt: d.revision))
            #expect(d.expiredPreview == nil && d.expiredBy == nil, "采纳后清空")
        }
    }

    // 6. 评论勾选：列表顺序、第 11 条 limit、不可选、换 Issue 或仓库清空、勾选会让预览过期。
    @Test func commentSelectionRulesAndResets() throws {
        var d = IssueTaskDraft()
        d.source = .github
        d.targetId = "t"
        d.destinationVersion = "dv"
        d.sourceId = "0123456789abcdef"
        d.issue = try Self.detail()
        let list = try Self.comments(Self.commentsJSON)
        d.setPreview(try Self.preview())
        #expect(d.toggleComment(list[3], in: list) == .notSelectable)
        #expect(d.toggleComment(list[2], in: list) == .notSelectable)
        #expect(d.toggleComment(list[1], in: list) == .added)
        #expect(d.preview == nil && d.expiredBy == .comments, "勾选会让预览过期")
        var many = d
        let big = (101...111).map { i in
            try! JSONDecoder().decode(IssueTaskComment.self, from: Data(#"{"id":"\#(i)","author":"a","body":"b","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"v\#(i)"}"#.utf8))
        }
        for c in big.prefix(10) { _ = many.toggleComment(c, in: big) }
        let eleventh = many.toggleComment(big[10], in: big)
        #expect(eleventh == .limit, "第 11 条: got \(eleventh), count \(many.comments.count), ids \(many.comments.map(\.id))")
        var reset = d
        reset.issue = try Self.detail(22)
        #expect(reset.comments.isEmpty, "换 Issue 编号清空")
        var reset2 = d
        reset2.sourceId = "fedcba9876543210"
        #expect(reset2.comments.isEmpty, "换来源清空")
    }

    // 7. 能力位：从无到有使预览过期；旧 Bridge 下 intent 非 implement 或有评论时 readyForPreview 为假。
    @Test func capabilityChangeExpiresAndOldBridgeBlocksV2Fields() throws {
        var d = IssueTaskDraft()
        d.source = .github
        d.targetId = "t"
        d.destinationVersion = "dv"
        d.sourceId = "0123456789abcdef"
        d.issue = try Self.detail()
        d.setPreview(try Self.preview())
        d.syncDispatchCapability(try Self.v2Options())
        #expect(d.preview == nil && d.expiredBy == .other, "能力从无到有使预览过期")
        var old = IssueTaskDraft()
        old.source = .github
        old.targetId = "t"
        old.destinationVersion = "dv"
        old.sourceId = "0123456789abcdef"
        old.issue = try Self.detail()
        old.syncDispatchCapability(try Self.oldOptions())
        #expect(old.readyForPreview)
        old.intent = .analyze
        #expect(!old.readyForPreview, "旧 Bridge 不能带 intent")
    }

    // 7b. 能力位判定（A2-007 必改 1）：templateVersion 不是 1 时按旧格式；intents 不含所选意图时不可预览。
    @Test func capabilityNeedsTemplateVersionOneAndDeclaredIntent() throws {
        let v2Other = try JSONDecoder().decode(IssueTaskOptions.self, from: Data(#"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[],"targets":[],"maxPromptUnits":8000,"issueDispatchV2":{"intents":["implement","analyze","review"],"templateVersion":2,"claims":true,"history":true}}"#.utf8))
        var future = IssueTaskDraft()
        future.source = .github; future.targetId = "t"; future.destinationVersion = "dv"; future.sourceId = "0123456789abcdef"; future.issue = try Self.detail()
        future.syncDispatchCapability(v2Other)
        #expect(!future.dispatchV2, "templateVersion 2 不认识，走旧格式")
        future.intent = .analyze
        #expect(!future.readyForPreview, "旧格式不能带意图")

        let implementOnly = try JSONDecoder().decode(IssueTaskOptions.self, from: Data(#"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[],"targets":[],"maxPromptUnits":8000,"issueDispatchV2":{"intents":["implement"],"templateVersion":1,"claims":true,"history":true}}"#.utf8))
        var d = IssueTaskDraft()
        d.source = .github; d.targetId = "t"; d.destinationVersion = "dv"; d.sourceId = "0123456789abcdef"; d.issue = try Self.detail()
        d.syncDispatchCapability(implementOnly)
        #expect(d.dispatchV2 && d.readyForPreview, "implement 在声明之内")
        d.intent = .analyze
        #expect(!d.readyForPreview, "intents 只有 implement 时选 analyze 不可预览")
        d.intent = .implement
        #expect(d.readyForPreview)
    }

    // 7c. 不完整的评论列表（pager 未到 .end）不能当作已删除；完整列表才删缺失项。
    @Test func incompleteCommentListKeepsMissingSelections() throws {
        var d = IssueTaskDraft()
        d.source = .github; d.targetId = "t"; d.destinationVersion = "dv"; d.sourceId = "0123456789abcdef"; d.issue = try Self.detail()
        let list = try Self.comments(Self.commentsJSON)
        _ = d.toggleComment(list[0], in: list)
        _ = d.toggleComment(list[1], in: list)
        let firstPageOnly = try Self.comments(#"[{"id":"1","author":"a","body":"one","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"v1"}]"#)
        #expect(d.reconcileComments(firstPageOnly, complete: false) == 0, "列表未完整：缺失的第 2 条保留")
        #expect(d.comments.map(\.id) == ["1", "2"])
        let changed = try Self.comments(#"[{"id":"1","author":"a","body":"one","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"vX"}]"#)
        #expect(d.reconcileComments(changed, complete: false) == 1, "未完整时仍删版本已变的")
        #expect(d.comments.map(\.id) == ["2"])
        #expect(d.reconcileComments(firstPageOnly, complete: true) == 1, "完整时缺失项才删")
        #expect(d.comments.isEmpty)
    }

    // 8. submitOutcome 的真值表（delta §2.2）。
    @Test func submitOutcomeTable() throws {
        struct Row { let r: Result<IssueTaskCreated, Error>; let terminal: Bool; let clears: Bool; let kind: String }
        let created = Result<IssueTaskCreated, Error>.success(try JSONDecoder().decode(IssueTaskCreated.self, from: Data(#"{"accepted":true,"eventKey":"api:d:u"}"#.utf8)))
        func http(_ s: Int, _ c: String?, holder: String? = nil) -> Result<IssueTaskCreated, Error> {
            .failure(IssueTaskError.http(status: s, code: c, reason: nil, holderLabel: holder))
        }
        let rows: [Row] = [
            Row(r: created, terminal: true, clears: true, kind: "accepted"),
            Row(r: http(410, "receipt_expired"), terminal: true, clears: true, kind: "expired"),
            Row(r: http(409, "stale_request"), terminal: true, clears: false, kind: "stale"),
            Row(r: http(409, "issue_claimed"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(409, "issue_claimed", holder: "会话甲"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(409, "destination_changed"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(409, "target_unavailable"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(409, "source_changed"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(409, "idempotency_conflict"), terminal: false, clears: false, kind: "refused"),
            Row(r: http(413, "prompt_too_large"), terminal: false, clears: false, kind: "refused"),
            Row(r: .failure(URLError(.timedOut)), terminal: false, clears: false, kind: "unknown"),
            Row(r: .failure(IssueTaskError.unsupported), terminal: false, clears: false, kind: "legacy"),
        ]
        for row in rows {
            let o = IssueTaskFlow.submitOutcome(row.r)
            #expect(o.isTerminal == row.terminal, "\(row.kind)")
            #expect(o.clearsDraft == row.clears, "\(row.kind)")
            switch row.kind {
            case "accepted": #expect(o == .accepted(eventKey: "api:d:u"))
            case "expired": #expect(o == .acceptedReceiptExpired)
            case "stale": #expect(o == .staleRejected)
            case "unknown": #expect(o == .unknown)
            case "legacy": #expect(o == .legacyBridge)
            default: if case .refused = o {} else { Issue.record("expected refused") }
            }
        }
        if case let .refused(code, _, holder) = IssueTaskFlow.submitOutcome(http(409, "issue_claimed", holder: "会话甲")) {
            #expect(code == "issue_claimed" && holder == "会话甲")
        } else { Issue.record("refused expected") }
        #expect(IssueTaskFlow.recovery(for: "stale_request") == .repreview)
        #expect(IssueTaskFlow.recovery(for: "target_unavailable") == .refreshOptions, "9c")
        #expect(IssueTaskFlow.recovery(for: "issue_claimed") == .refreshDetail)
        #expect(IssueTaskFlow.recovery(for: "idempotency_conflict") == .none)
        #expect(IssueTaskFlow.recovery(for: "source_changed") == .refreshDetail)
    }

    // 9. 待核对记录：编码恢复、绑定不符或损坏即 lost、nil 即 none；重投用同一 UUID；键白名单；放弃可见性。
    @Test func pendingRecordRestoresOnlyWithMatchingBinding() throws {
        let req = IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .github(sourceId: "0123456789abcdef", number: 1, version: "sv"),
                                   instructions: "i", ackClosed: false, clientMsgId: "11111111-1111-4111-8111-111111111111", textDigest: "d1")
        let record = try #require(IssueTaskPendingRecord.make(bridgeScope: "scope-a", deviceId: "dev-1", draftId: nil, createdAt: 1, request: req))
        let data = try record.encoded()
        guard case let .pending(back) = IssueTaskPendingRecord.restore(data, bridgeScope: "scope-a", deviceId: "dev-1") else {
            Issue.record("pending expected"); return
        }
        #expect(back.request == req, "请求逐字段相等")
        #expect(back.request.clientMsgId == "11111111-1111-4111-8111-111111111111" && back.request.textDigest == "d1")
        #expect(IssueTaskPendingRecord.restore(data, bridgeScope: "scope-b", deviceId: "dev-1") == .lost)
        #expect(IssueTaskPendingRecord.restore(data, bridgeScope: "scope-a", deviceId: "dev-2") == .lost)
        #expect(IssueTaskPendingRecord.restore(Data("not json".utf8), bridgeScope: "scope-a", deviceId: "dev-1") == .lost)
        var futureObject = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        futureObject["schemaVersion"] = 2
        let future = try JSONSerialization.data(withJSONObject: futureObject)
        #expect(IssueTaskPendingRecord.restore(future, bridgeScope: "scope-a", deviceId: "dev-1") == .lost)
        #expect(IssueTaskPendingRecord.restore(nil, bridgeScope: "scope-a", deviceId: "dev-1") == .none)
        #expect(IssueTaskPendingRecord.make(bridgeScope: "s", deviceId: "d", draftId: nil, createdAt: 1,
                                            request: IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .github(sourceId: "0123456789abcdef", number: 1, version: "sv"), instructions: "", ackClosed: false)) == nil)

        // 键白名单：不含正文字段。
        let top = Set(try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        #expect(top.isSubset(of: ["schemaVersion", "bridgeScope", "deviceId", "draftId", "createdAt", "request", "lastOutcome"]))
        let reqKeys = Set(((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["request"] as? [String: Any] ?? [:]).keys)
        #expect(reqKeys.isSubset(of: ["targetId", "destinationVersion", "source", "instructions", "ackClosed", "clientMsgId", "textDigest", "templateLanguage", "templateVersion", "intent", "comments", "previewVersion"]))
        #expect(!reqKeys.contains("text"))

        // 放弃可见性：refused / legacy 可见；unknown 与未重投不可见；lastOutcome 编码再解码不变。
        var r = back
        #expect(!r.canDiscard, "未重投不可见")
        r.record(.unknown)
        #expect(!r.canDiscard, "unknown 不可见")
        r.record(.refused(code: "destination_changed", recovery: .refreshOptions, holderLabel: nil))
        #expect(r.canDiscard, "最近一次确定拒绝可见")
        let again = try JSONDecoder().decode(IssueTaskPendingRecord.self, from: try r.encoded())
        #expect(again.lastOutcome == r.lastOutcome)
        // Bridge 重启后按原请求重投仍得到非终态：记录保留，直到用户确认放弃。
        #expect(IssueTaskFlow.submitOutcome(.failure(IssueTaskError.http(status: 409, code: "destination_changed"))).isTerminal == false)
    }

    // 9b. reconcileComments：版本变化或已不在列表的移除，未变的保留且顺序不变，预览过期于 .comments。
    @Test func reconcileRemovesChangedAndMissingKeepsOrder() throws {
        var d = IssueTaskDraft()
        d.source = .github
        d.targetId = "t"
        d.destinationVersion = "dv"
        d.sourceId = "0123456789abcdef"
        d.issue = try Self.detail()
        let list = try Self.comments(Self.commentsJSON)
        _ = d.toggleComment(list[0], in: list)
        _ = d.toggleComment(list[1], in: list)
        d.setPreview(try Self.preview())
        let changed = try Self.comments(#"[{"id":"1","author":"a","body":"one","createdAt":"c","updatedAt":"u","url":null,"attachments":[],"selectable":true,"version":"vX"}]"#)
        #expect(d.reconcileComments(changed, complete: true) == 2, "版本变化与已不在列表都移除")
        #expect(d.comments.isEmpty)
        #expect(d.expiredBy == .comments)
        var kept = IssueTaskDraft()
        kept.source = .github
        kept.targetId = "t"; kept.destinationVersion = "dv"; kept.sourceId = "0123456789abcdef"; kept.issue = try Self.detail()
        _ = kept.toggleComment(list[0], in: list)
        _ = kept.toggleComment(list[1], in: list)
        #expect(kept.reconcileComments(list, complete: true) == 0, "版本未变则保留")
        #expect(kept.comments.map(\.id) == ["1", "2"])
    }

    // 18. 预算：UTF-16 估算；80% 边界（恰好 80% 不提示）。
    @Test func budgetCountsUTF16AndTriggersAboveEighty() throws {
        let list = try Self.comments(Self.commentsJSON)
        #expect(IssueTaskBudget.estimate(instructions: "ab", selected: [list[0], list[1]]) == 2 + 3 + 3)
        #expect(IssueTaskBudget.estimate(instructions: "😀", selected: []) == 2, "UTF-16 代理对计 2")
        #expect(!IssueTaskBudget.nearLimit(6400, max: 8000), "恰好 80% 不提示")
        #expect(IssueTaskBudget.nearLimit(6401, max: 8000))
    }

    // 文案：v2 固定文案存在且与键一致。
    @Test func v2CopyIsLocalizedInBothLanguages() {
        KitL10n.$locale.withValue(Locale(identifier: "en")) {
            #expect(IssueTaskDispatchCopy.upgradeForV2 == "This Bridge doesn't support intents, comments, or claims yet. Update the Bridge.")
            #expect(IssueTaskDispatchCopy.pendingTitle == "A dispatch has an unknown result")
        }
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            #expect(IssueTaskDispatchCopy.pendingTitle == "有一条结果不明的派发")
            #expect(IssueTaskDispatchCopy.commentsRemoved(2) == "选中的评论有更新，已移除 2 条，请重新勾选。")
        }
    }
}

// 附件链接（从 Mac M1 挪入 Kit）：与服务端 uploadRe 一致，拒绝其它形式。
@Suite struct IssueTaskAttachmentRulesTests {
    @Test func acceptsOnlyStrictGitHubUploads() {
        let valid = "https://github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab"
        #expect(IssueTaskAttachmentRules.openableURL(valid) != nil)
        let bad = [
            "http://github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab",
            "https://github.com:443/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab",
            "https://github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab?x=1",
            "https://github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab#frag",
            "https://github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab/",
            "https://u@github.com/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab",
            "https://evil.example/user-attachments/assets/0123abcd-0123-4567-89ab-0123456789ab",
            "https://github.com/user-attachments/assets/not-a-uuid",
            "https://github.com/user-attachments/assets/0123ABCD-0123-4567-89ab-0123456789ab",
        ]
        for raw in bad { #expect(IssueTaskAttachmentRules.openableURL(raw) == nil, "\(raw)") }
    }
}
