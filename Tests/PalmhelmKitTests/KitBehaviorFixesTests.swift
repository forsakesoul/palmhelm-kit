import Foundation
import Testing
@testable import PalmhelmKit

// #160 Kit-A 行为修正（K1 撤回不确定、K2 Create 结果收口、K5 意图与草稿对齐、K6 手工提示以服务端字段为准、K8 v2 分页契约）。
@Suite struct KitBehaviorFixesTests {
    private func en<T>(_ b: () -> T) -> T { KitL10n.$locale.withValue(Locale(identifier: "en"), operation: b) }
    private func zh<T>(_ b: () -> T) -> T { KitL10n.$locale.withValue(Locale(identifier: "zh-Hans"), operation: b) }

    // K1：撤回 409 paused 使用不确定文案；不带 withdraw 时仍是原文案；英文与 Bridge EN 逐字一致。
    @Test func withdrawPausedConflictUsesUncertainCopy() {
        zh {
            #expect(SendTimingCopy.text(for: .conflict(state: "paused"), withdraw: true) == "已停止这条任务的后续发送；以前的结果待确认。")
            #expect(SendTimingCopy.text(for: .conflict(state: "paused")) != "已停止这条任务的后续发送；以前的结果待确认。")
        }
        en {
            #expect(SendTimingCopy.text(for: .conflict(state: "paused"), withdraw: true) == "Further sending of this task has stopped; earlier results are pending confirmation.")
        }
    }
}

private func decodeOptions(_ v2: String) throws -> IssueTaskOptions {
    let json = #"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true,"readV2Supported":true,"viewerKnown":false},"sources":[],"targets":[],"maxPromptUnits":8000,"issueDispatchV2":"# + v2 + #"}"#
    return try JSONDecoder().decode(IssueTaskOptions.self, from: Data(json.utf8))
}

extension KitBehaviorFixesTests {
    // K2：异常 202 与空 eventKey 不当作受理；本机门禁拦截映射为 .blocked，非终态、不清草稿、不得放弃。
    @Test func submitOutcomeClassifiesBlockedAndAbnormalAccepts() throws {
        let anomalous = try JSONDecoder().decode(IssueTaskCreated.self, from: Data(#"{"accepted":false,"eventKey":"k"}"#.utf8))
        let noKey = try JSONDecoder().decode(IssueTaskCreated.self, from: Data(#"{"accepted":true,"eventKey":""}"#.utf8))
        #expect(IssueTaskFlow.submitOutcome(.success(anomalous)) == .unknown)
        #expect(IssueTaskFlow.submitOutcome(.success(noKey)) == .unknown)
        let blocked = IssueTaskFlow.submitOutcome(.failure(IssueTaskBlocked(reason: "x")))
        #expect(blocked == .blocked(reason: "x"))
        #expect(blocked.isTerminal == false && blocked.clearsDraft == false)
        let round = try JSONDecoder().decode(IssueTaskSubmitOutcome.self, from: JSONEncoder().encode(blocked))
        #expect(round == blocked)
    }

    // K5：v2 能力位声明的意图（可为空）；未知意图得到空集合，future 版本仍为 implement。
    @Test func intentsFollowDeclaredCapability() throws {
        let unknownOnly = try decodeOptions(#"{"intents":["zzz"],"templateVersion":1,"claims":false,"history":false}"#)
        #expect(IssueTaskRules.intents(unknownOnly).isEmpty)
        let future = try decodeOptions(#"{"intents":["analyze"],"templateVersion":2,"claims":false,"history":false}"#)
        #expect(IssueTaskRules.intents(future) == [.implement])
        let declared = try decodeOptions(#"{"intents":["analyze","implement"],"templateVersion":1,"claims":false,"history":false}"#)
        #expect(IssueTaskRules.intents(declared) == [.implement, .analyze])
    }

    // K6：服务端 manualOnly 优先；只有缺字段时才由 viewerKnown 推断。
    @Test func manualOnlyNoticeTrustsServerField() throws {
        let opts = try decodeOptions(#"{"intents":["implement"],"templateVersion":1,"claims":false,"history":false}"#)
        let explicitFalse = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(#"{"items":[],"nextCursor":null,"manualOnly":false}"#.utf8))
        let missing = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(#"{"items":[],"nextCursor":null}"#.utf8))
        let explicitTrue = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(#"{"items":[],"nextCursor":null,"manualOnly":true}"#.utf8))
        en {
            #expect(IssueTaskHistoryCopy.manualOnlyNotice(explicitFalse, options: opts, filtered: false) == nil)
            #expect(IssueTaskHistoryCopy.manualOnlyNotice(missing, options: opts, filtered: false) != nil)
            #expect(IssueTaskHistoryCopy.manualOnlyNotice(explicitTrue, options: opts, filtered: false) != nil)
        }
    }

    // K8：v2 列表缺 hasMore、hasMore 时 nextPage 不是下一页都是无效回包；旧桥不校验。
    @Test func v2ListMetadataContract() throws {
        func page(_ json: String) throws -> IssueTaskListPage {
            try JSONDecoder().decode(IssueTaskListPage.self, from: Data(json.utf8))
        }
        var v2 = IssueTaskIssueList()
        v2.readV2 = true
        let r = v2.start(sourceId: "0123456789abcdef", state: .open)
        #expect(v2.metadataIsValid(try page(#"{"items":[],"page":1,"viewerKnown":true,"hasMore":true,"nextPage":2}"#), for: r))
        #expect(!v2.metadataIsValid(try page(#"{"items":[],"page":1,"viewerKnown":true}"#), for: r))
        #expect(!v2.metadataIsValid(try page(#"{"items":[],"page":1,"viewerKnown":true,"hasMore":true,"nextPage":4}"#), for: r))
        #expect(v2.metadataIsValid(try page(#"{"items":[],"page":1,"viewerKnown":true,"hasMore":false}"#), for: r))

        var legacy = IssueTaskIssueList()
        let lr = legacy.start(sourceId: "0123456789abcdef", state: .open)
        #expect(legacy.metadataIsValid(try page(#"{"items":[],"page":1,"viewerKnown":true}"#), for: lr))
    }
}

extension KitBehaviorFixesTests {
    // K2（续）：PendingRecord 对 .blocked 不可放弃；旧格式结果 JSON 仍可解码。
    @Test func pendingRecordNeverDiscardsBlockedAndOldJSONDecodes() throws {
        let req = IssueTaskRequest(targetId: "t", destinationVersion: "dv", source: .manual(title: "t", description: "d", referenceUrl: nil),
                                   instructions: "", ackClosed: true, clientMsgId: "c", textDigest: "x")
        var rec = try #require(IssueTaskPendingRecord.make(bridgeScope: "s", deviceId: "d", draftId: nil, createdAt: 1, request: req))
        rec.record(.blocked(reason: "offline"))
        #expect(!rec.canDiscard)
        let accepted = try JSONDecoder().decode(IssueTaskSubmitOutcome.self, from: Data(#"{"accepted":{"eventKey":"k"}}"#.utf8))
        let unknown = try JSONDecoder().decode(IssueTaskSubmitOutcome.self, from: Data(#"{"unknown":{}}"#.utf8))
        #expect(accepted == .accepted(eventKey: "k"))
        #expect(unknown == .unknown)
    }

    // K5（续）：intents 与 draft.dispatchIntents 同集合（未知意图被丢弃，空集合两边一致）。
    @Test func intentsMatchDraftDispatchIntents() throws {
        let o = try decodeOptions(#"{"intents":["analyze","zzz"],"templateVersion":1,"claims":false,"history":false}"#)
        var draft = IssueTaskDraft()
        draft.syncDispatchCapability(o)
        // 草稿保存的是原始声明值（含 Kit 不认识的 zzz）；预览门禁只看 Kit 认识的意图，所以比较已识别的子集。
        let recognized = draft.dispatchIntents.filter { IssueTaskIntent(rawValue: $0) != nil }
        #expect(Set(IssueTaskRules.intents(o).map(\.rawValue)) == recognized)
        let none = try decodeOptions(#"{"intents":["zzz"],"templateVersion":1,"claims":false,"history":false}"#)
        var empty = IssueTaskDraft()
        empty.syncDispatchCapability(none)
        let noneRecognized = empty.dispatchIntents.filter { IssueTaskIntent(rawValue: $0) != nil }
        #expect(Set(IssueTaskRules.intents(none).map(\.rawValue)) == noneRecognized && noneRecognized.isEmpty)
    }

    // K6（续）：有筛选时不推断手工提示（筛选本身要求账号，由错误路径处理）。
    @Test func manualOnlyNoticeIsSilentWhenFiltered() throws {
        let opts = try decodeOptions(#"{"intents":["implement"],"templateVersion":1,"claims":false,"history":false}"#)
        let missing = try JSONDecoder().decode(IssueTaskHistoryPage.self, from: Data(#"{"items":[],"nextCursor":null}"#.utf8))
        en {
            #expect(IssueTaskHistoryCopy.manualOnlyNotice(missing, options: opts, filtered: true) == nil)
        }
    }
}
