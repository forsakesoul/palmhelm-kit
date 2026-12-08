import Testing
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import PalmhelmKit

// #150 S2：Kit 端的整理位置、最近关闭分组、远程状态合并与三个接口调用；黄金用例（I10）与 Bridge 共用同一份文件。

// MARK: - 黄金用例（I10）

@Suite struct ArchiveGoldenTests {
    private struct Golden: Decodable {
        struct Rec: Decodable {
            var absentSince: Int?; var lastObserved: Int?; var archived: ArchiveReason?; var deleted: Bool; var title: String?; var lastActivity: Int?
            var record: ArchiveRecord { ArchiveRecord(absentSince: absentSince, lastObserved: lastObserved, archived: archived, deleted: deleted, title: title, lastActivity: lastActivity) }
        }
        struct Case: Decodable {
            struct Evidence: Decodable { var online: Bool?; var pendingWork: Bool }
            var name: String; var record: Rec; var observation: BridgeObservation?; var evidence: Evidence; var expect: Rec
        }
        var sevenDaysMs: Int; var staleToleranceMs: Int; var cases: [Case]
    }

    private static var url: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/archive-golden.json") }
    private func load() throws -> Golden { try JSONDecoder().decode(Golden.self, from: Data(contentsOf: Self.url)) }

    @Test func fileIsByteIdenticalToTheBridgeCopy() throws {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: try Data(contentsOf: Self.url)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "a61973cfe54b793c83ba886048ef5facda50f89ad781d0149d47498e35b86d4c")
        #endif
    }

    @Test func constantsMatch() throws {
        let g = try load()
        #expect(g.sevenDaysMs == ArchiveRules.sevenDaysMs)
        #expect(g.staleToleranceMs == ArchiveRules.staleToleranceMs)
    }

    @Test func observeProducesTheExpectedRecordForEveryCase() throws {
        let g = try load()
        #expect(g.cases.count >= 19)
        for c in g.cases {
            let got = ArchiveRules.observe(c.record.record, c.observation, ArchiveEvidence(online: c.evidence.online, pendingWork: c.evidence.pendingWork))
            #expect(got == c.expect.record, Comment(rawValue: c.name))
        }
    }

    /// Bridge 下发的记录不含 lastObserved；同一条期望记录经远程解码后，位置只由 absentSince / archived / deleted 与证据决定。
    @Test func remoteRecordsFromExpectedStatesPlaceConsistently() throws {
        for c in try load().cases {
            let e = c.expect.record
            let wire = ArchiveRemoteRecord(targetId: c.name, absentSince: e.absentSince, archived: e.archived, deleted: e.deleted, rev: 1, title: e.title, lastActivity: e.lastActivity)
            let json = try JSONEncoder().encode(wire)
            let back = try JSONDecoder().decode(ArchiveRemoteRecord.self, from: json)
            #expect(back == wire, Comment(rawValue: c.name))
            var rec = back.placementRecord
            rec.lastObserved = e.lastObserved
            #expect(rec == e, Comment(rawValue: c.name))
            let placed = ArchivePlacement.place(record: back.placementRecord, online: c.evidence.online, bridgePending: ArchiveBridgePending(otherWork: c.evidence.pendingWork))
            let expected: ArchivePlacement
            if c.evidence.online == true { expected = .main(nil) }
            else if e.absentSince == nil && e.archived == nil && !e.deleted { expected = .main(nil) }
            else if c.evidence.pendingWork { expected = .main(.pendingWork) }
            else if e.deleted { expected = .hidden }
            else if e.archived != nil { expected = .archived }
            else if e.absentSince != nil { expected = .recentlyClosed }
            else { expected = .main(nil) }
            #expect(placed == expected, Comment(rawValue: c.name))
        }
    }
}

// MARK: - ArchivePlacement / TeamKey

@Suite struct ArchivePlacementTests {
    private let absent = ArchiveRecord(absentSince: 100)
    private let archived = ArchiveRecord(absentSince: 100, archived: .auto)
    private let tombstone = ArchiveRecord(deleted: true)

    @Test func noRecordOrEmptyRecordStaysInMain() {
        #expect(ArchivePlacement.place(record: nil, online: false) == .main(nil))
        #expect(ArchivePlacement.place(record: ArchiveRecord(), online: false) == .main(nil))
    }

    @Test func offlineRecordsMoveByState() {
        #expect(ArchivePlacement.place(record: absent, online: false) == .recentlyClosed)
        #expect(ArchivePlacement.place(record: archived, online: false) == .archived)
        #expect(ArchivePlacement.place(record: tombstone, online: false) == .hidden)
        // 未知在线：记录里的 absentSince 本来就来自 Bridge 的明确离线判定，位置不变。
        #expect(ArchivePlacement.place(record: absent, online: nil) == .recentlyClosed)
    }

    @Test func onlineIsPositiveEvidenceForEveryState() {
        for r in [absent, archived, tombstone] { #expect(ArchivePlacement.place(record: r, online: true) == .main(nil)) }
    }

    @Test func bridgePendingWorkKeepsTheRowInMainWithAReason() {
        #expect(ArchivePlacement.place(record: absent, online: false, bridgePending: ArchiveBridgePending(approvals: 2)) == .main(.approval(2)))
        #expect(ArchivePlacement.place(record: tombstone, online: false, bridgePending: ArchiveBridgePending(approvals: 1)) == .main(.approval(1)), "Bridge 会因待办清掉墓碑，不等下一次同步")
        #expect(ArchivePlacement.place(record: archived, online: false, bridgePending: ArchiveBridgePending(otherWork: true)) == .main(.pendingWork))
    }

    @Test func localProtectionOnlyAffectsDisplayAndNeverResurrectsADelete() {
        #expect(ArchivePlacement.place(record: absent, online: false, localProtection: .init(draft: true)) == .main(.draft))
        #expect(ArchivePlacement.place(record: archived, online: false, localProtection: .init(unconfirmedSend: true, draft: true)) == .main(.unconfirmedSend))
        #expect(ArchivePlacement.place(record: tombstone, online: false, localProtection: .init(draft: true)) == .hidden)
    }

    @Test func approvalsOutrankOtherReasons() {
        let p = ArchivePlacement.place(record: absent, online: false, bridgePending: ArchiveBridgePending(approvals: 1, otherWork: true), localProtection: .init(unconfirmedSend: true, draft: true))
        #expect(p == .main(.approval(1)))
    }

    @Test func reasonTextsAreNamedInChinese() {
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            #expect(ArchivePlacement.Reason.approval(3).text == "离线 · 有 3 条待答审批")
            #expect(ArchivePlacement.Reason.unconfirmedSend.text == "离线 · 有未确认的发送")
            #expect(ArchivePlacement.Reason.draft.text == "离线 · 有草稿")
        }
    }

    @Test func teamKeyNeedsSixHexDigitsAndAnUnderscore() {
        #expect(TeamKey.parse("task_8dc4d9a5cb40_execute2") == "task_8dc4d9a5cb40")
        #expect(TeamKey.parse("task_abcdef_x") == "task_abcdef")
        #expect(TeamKey.parse("task_abcde_x") == nil, "不足 6 位")
        #expect(TeamKey.parse("task_abcdef") == nil, "没有结尾下划线")
        #expect(TeamKey.parse("task_abcdefg_x") == nil, "非十六进制字符")
        #expect(TeamKey.parse("TASK_abcdef_x") == nil)
        #expect(TeamKey.parse("my task_abcdef_x") == nil, "只认开头")
        #expect(TeamKey.parse(nil) == nil)
    }
}

// MARK: - 最近关闭分组

@Suite struct ArchiveRecentlyClosedTests {
    private func item(_ key: String, _ title: String, _ n: Int) -> LensInput {
        LensInput(key: key, target: nil, title: title, lastActivity: n)
    }

    @Test func noMembersMeansNoSection() {
        #expect(LensGrouping.recentlyClosed([]) == nil)
        #expect(LensGrouping.sections(.spaces, [], closed: []).isEmpty)
    }

    @Test func sameTeamMembersMergeIntoOneRowAndLoneOnesStayAlone() throws {
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            let s = LensGrouping.recentlyClosed([
                item("a", "task_8dc4d9a5cb40_execute1", 5), item("b", "task_8dc4d9a5cb40_execute2", 9),
                item("c", "task_111111_solo", 7), item("d", "plain", 3),
            ])!
            #expect(s.title == "最近关闭（4）")
            #expect(s.collapsedByDefault)
            #expect(s.rows.map(\.title) == ["task_8dc4d9a5cb40 · 2 个窗格", "task_111111_solo", "plain"], "按组内最近活动从新到旧；单个成员不合并")
            #expect(s.rows[0].keys == ["b", "a"] && s.rows[0].isTeam)
            #expect(s.keys == ["b", "a", "c", "d"])
        }
    }

    @Test func spacesViewPutsTheSectionLastAndInboxNeverShowsIt() {
        let main = [LensInput(key: "m", target: TargetSummary(projectName: "p", targetId: "m", status: "idle"), title: "m", lastActivity: 1)]
        let closed = [item("x", "gone", 2)]
        let spaces = LensGrouping.sections(.spaces, main, closed: closed)
        #expect(spaces.last?.id == "recentlyClosed" && spaces.count == 2)
        #expect(LensGrouping.sections(.inbox, main, closed: closed).allSatisfy { $0.id != "recentlyClosed" })
    }

    @Test func iPhoneSpaceOrderingAppendsTheSameSection() {
        let main = [LensInput(key: "m", target: TargetSummary(projectName: "p", targetId: "m", status: "idle"), title: "m", lastActivity: 1)]
        let closed = [item("x", "task_aaaaaa_one", 2), item("y", "task_aaaaaa_two", 3)]
        let secs = SpaceOrderSession.sections(bridgeId: "b", items: main, spaces: nil, document: SpaceOrderDocument(), closed: closed)
        #expect(secs.last == LensGrouping.recentlyClosed(closed))
        #expect(SpaceOrderSession.groupId(sectionId: secs.last!.id) == nil, "不是空间组，不能被移动或置顶")
        #expect(SpaceOrderSession.sections(bridgeId: "b", items: main, spaces: nil, document: SpaceOrderDocument()).count == 1, "不传 closed 时与旧行为一致")
    }
}

// MARK: - 远程状态合并

@Suite struct ArchiveRemoteStateTests {
    private func rec(_ id: String, rev: Int, archived: ArchiveReason? = nil, deleted: Bool = false) -> ArchiveRemoteRecord {
        ArchiveRemoteRecord(targetId: id, absentSince: 1, archived: archived, deleted: deleted, rev: rev)
    }

    @Test func onlyStrictlyLargerGlobalRevisionsAreAccepted() {
        var s = ArchiveRemoteState()
        #expect(s.needsRefresh(eventRev: 0), "从未拉取过")
        let r1 = s.accept(ArchiveSnapshot(rev: 0, records: []))
        #expect(r1, "空列表的第一份快照也要接受")
        let r2 = s.accept(ArchiveSnapshot(rev: 0, records: [rec("a", rev: 1)]))
        #expect(!r2, "相同版本不改状态")
        let r3 = s.accept(ArchiveSnapshot(rev: 5, records: [rec("a", rev: 5)]))
        #expect(r3)
        let r4 = s.accept(ArchiveSnapshot(rev: 4, records: []))
        #expect(!r4, "较旧快照不会让列表回退")
        #expect(s.records.keys.sorted() == ["a"])
        #expect(!s.needsRefresh(eventRev: 5) && s.needsRefresh(eventRev: 6))
    }

    @Test func recordsOnlyMoveForward() {
        var s = ArchiveRemoteState()
        s.accept(ArchiveSnapshot(rev: 3, records: [rec("a", rev: 3)]))
        let r5 = s.accept(rec("a", rev: 4, archived: .manual))
        #expect(r5)
        let r6 = s.accept(rec("a", rev: 4))
        #expect(!r6, "同版本")
        let r7 = s.accept(rec("a", rev: 2))
        #expect(!r7, "更旧")
        #expect(s.record("a")?.archived == .manual)
        #expect(s.baseRev("a") == 4 && s.baseRev("missing") == 0)
    }

    @Test func actionResultNewerThanTheListSurvivesTheNextSnapshot() {
        var s = ArchiveRemoteState()
        s.accept(ArchiveSnapshot(rev: 3, records: [rec("a", rev: 3)]))
        s.accept(rec("a", rev: 9, archived: .manual))
        s.accept(rec("new", rev: 8, deleted: true))
        let r8 = s.accept(ArchiveSnapshot(rev: 7, records: [rec("a", rev: 3)]))
        #expect(r8)
        #expect(s.record("a")?.rev == 9, "快照在动作之前生成：保留更新的那条")
        #expect(s.record("new")?.rev == 8, "快照里没有、但本机应答更新的记录保留")
        let r9 = s.accept(ArchiveSnapshot(rev: 10, records: [rec("a", rev: 9, archived: .manual)]))
        #expect(r9)
        #expect(s.record("new") == nil, "后来的完整快照没有它：以快照为准")
    }

    @Test func actionResultDoesNotAdvanceTheGlobalRevision() {
        var s = ArchiveRemoteState()
        s.accept(ArchiveSnapshot(rev: 3, records: []))
        s.accept(rec("a", rev: 9))
        #expect(s.rev == 3 && s.needsRefresh(eventRev: 9), "应答里的版本可能含他人的写入，随后的事件仍要触发重新拉取")
    }

    @Test func decodingToleratesNullsAndUnknownArchiveSources() throws {
        let json = #"{"rev":4,"records":[{"targetId":"t","absentSince":null,"archived":null,"deleted":false,"rev":2,"title":null,"lastActivity":null},{"targetId":"u","absentSince":9,"archived":"future","deleted":false,"rev":3,"title":"x","lastActivity":7}]}"#
        let snap = try JSONDecoder().decode(ArchiveSnapshot.self, from: Data(json.utf8))
        #expect(snap.records[0].placementRecord == ArchiveRecord())
        #expect(snap.records[1].archived == .manual)
    }

    @Test func importRecordsTakeOnlyThisBridgesOrganizedEntries() {
        let local: [String: ArchiveRecord] = [
            "b1|t2": ArchiveRecord(absentSince: 5, archived: .auto, title: "T"),
            "b1|t1": ArchiveRecord(deleted: true),
            "b1|clean": ArchiveRecord(lastObserved: 3),
            "b2|t9": ArchiveRecord(absentSince: 1),
            "b1|with|bar": ArchiveRecord(archived: .manual),
        ]
        let recs = ArchiveImportRecord.records(fromLocal: local, bridgeId: "b1")
        #expect(recs.map(\.targetId) == ["t1", "t2", "with|bar"])
        #expect(recs[1] == ArchiveImportRecord(targetId: "t2", absentSince: 5, archived: .auto, title: "T"))
    }
}

// MARK: - 三个接口

final class ArchiveStubProtocol: URLProtocol {
    struct Reply { var status: Int; var body: String = ""; var headers: [String: String] = [:] }
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest, Data) -> Reply)?
    nonisolated(unsafe) static var seen: [(URLRequest, Data)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(contentsOf: buf[0..<n]) }
        } else { body = request.httpBody ?? Data() }
        Self.seen.append((request, body))
        let r = Self.handler?(request, body) ?? Reply(status: 500)
        let resp = HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: r.headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(r.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct ArchiveClientTests {
    private func client() -> BridgeClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ArchiveStubProtocol.self]
        ArchiveStubProtocol.seen = []
        return BridgeClient(endpoint: BridgeEndpoint(host: "127.0.0.1", port: 47821, transport: .http), token: "tok", session: URLSession(configuration: config))
    }
    private let recJSON = #"{"targetId":"t 1/x","absentSince":5,"archived":"manual","deleted":false,"rev":7,"title":null,"lastActivity":null}"#

    @Test func listSendsIfNoneMatchAndHandles304() async throws {
        ArchiveStubProtocol.handler = { req, _ in
            req.value(forHTTPHeaderField: "If-None-Match") == "\"e1\"" ? .init(status: 304) : .init(status: 200, body: #"{"rev":2,"records":[]}"#, headers: ["ETag": "\"e1\""])
        }
        let c = client()
        #expect(try await c.archive() == .snapshot(ArchiveSnapshot(rev: 2, records: []), etag: "\"e1\""))
        #expect(try await c.archive(ifNoneMatch: "\"e1\"") == .notModified)
        let first = try #require(ArchiveStubProtocol.seen.first?.0)
        #expect(first.url?.path == "/v1/archive" && first.httpMethod == "GET")
        #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }

    @Test func listMapsErrorsToBridgeError() async {
        ArchiveStubProtocol.handler = { _, _ in .init(status: 401) }
        await #expect(throws: BridgeError.http(status: 401)) { _ = try await client().archive() }
        ArchiveStubProtocol.handler = { _, _ in .init(status: 200, body: "{") }
        await #expect(throws: BridgeError.decoding) { _ = try await client().archive() }
    }

    @Test func actionEncodesIdAndBodyAndDecodesOk() async throws {
        ArchiveStubProtocol.handler = { _, _ in .init(status: 200, body: #"{"rev":9,"record":"# + self.recJSON + "}") }
        let c = client()
        let out = try await c.archiveAct(targetId: "t 1/x", action: .archive, baseRev: 6)
        guard case .ok(let rev, let record) = out else { Issue.record("\(out)"); return }
        #expect(rev == 9 && record.rev == 7 && record.archived == .manual)
        let (req, body) = try #require(ArchiveStubProtocol.seen.first)
        #expect(req.httpMethod == "POST" && req.url?.absoluteString.hasSuffix("/v1/archive/t%201%2Fx") == true, "\(req.url?.absoluteString ?? "")")
        #expect(String(decoding: body, as: UTF8.self) == #"{"action":"archive","baseRev":6}"#)
        #expect(out.failureText == nil)
    }

    @Test func conflictsCarryTheCurrentRecordAndTheRightCopy() async throws {
        let c = client()
        ArchiveStubProtocol.handler = { _, _ in .init(status: 409, body: #"{"error":"archive_conflict","record":"# + self.recJSON + "}") }
        let conflict = try await c.archiveAct(targetId: "t", action: .delete, baseRev: 1)
        #expect(conflict.currentRecord?.rev == 7)
        ArchiveStubProtocol.handler = { _, _ in .init(status: 409, body: #"{"error":"archive_not_offline","record":"# + self.recJSON + "}") }
        let notOffline = try await c.archiveAct(targetId: "t", action: .archive, baseRev: 1)
        guard case .conflict = conflict, case .notOffline = notOffline else { Issue.record("\(conflict) \(notOffline)"); return }
        KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) {
            #expect(conflict.failureText == "另一台设备刚改过这个会话的整理状态")
            #expect(notOffline.failureText == "暂时无法确认已离线")
            #expect(notOffline.failureText?.contains("还在线") == false, "未知状态也会走到这里，不能说还在线")
        }
    }

    @Test func otherStatusesAreDefiniteOrThrown() async throws {
        let c = client()
        ArchiveStubProtocol.handler = { _, _ in .init(status: 404, body: #"{"error":"target_not_found"}"#) }
        #expect(try await c.archiveAct(targetId: "t", action: .restore, baseRev: 0) == .notFound)
        ArchiveStubProtocol.handler = { _, _ in .init(status: 403, body: #"{"error":"read_only"}"#) }
        #expect(try await c.archiveAct(targetId: "t", action: .restore, baseRev: 0) == .readOnly)
        for status in [401, 400, 413, 503] {
            ArchiveStubProtocol.handler = { _, _ in .init(status: status) }
            await #expect(throws: BridgeError.http(status: status)) { _ = try await c.archiveAct(targetId: "t", action: .restore, baseRev: 0) }
        }
        ArchiveStubProtocol.handler = { _, _ in .init(status: 409, body: #"{"error":"something_else"}"#) }
        await #expect(throws: BridgeError.http(status: 409)) { _ = try await c.archiveAct(targetId: "t", action: .restore, baseRev: 0) }
        ArchiveStubProtocol.handler = { _, _ in .init(status: 200, body: "{}") }
        await #expect(throws: BridgeError.decoding) { _ = try await c.archiveAct(targetId: "t", action: .restore, baseRev: 0) }
    }

    @Test func importBatchesAndSumsAndStopsOnFailure() async throws {
        ArchiveStubProtocol.handler = { _, body in
            let n = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["records"].flatMap { $0 as? [Any] }?.count ?? 0
            return .init(status: 200, body: #"{"merged":\#(n - 1),"skipped":1}"#)
        }
        let c = client()
        let many = (0..<1200).map { ArchiveImportRecord(targetId: "t\($0)", absentSince: 1) }
        let r = try await c.archiveImport(many)
        #expect(r == ArchiveImportResult(merged: 1200 - 3, skipped: 3))
        #expect(ArchiveStubProtocol.seen.count == 3 && ArchiveStubProtocol.seen.allSatisfy { $0.0.url?.path == "/v1/archive/import" })

        let calls = ArchiveStubProtocol.seen.count
        ArchiveStubProtocol.handler = { _, _ in .init(status: 503) }
        await #expect(throws: BridgeError.http(status: 503)) { _ = try await c.archiveImport(many) }
        #expect(ArchiveStubProtocol.seen.count == calls + 1, "第一批失败就停")
    }
}

// MARK: - archiveRev 能力位与 archive_changed 帧

@Suite struct ArchiveSignalTests {
    private func state(_ extra: String) throws -> BridgeState {
        try JSONDecoder().decode(BridgeState.self, from: Data(#"{"occupancy":"free","targets":[],"history":{"highWater":0,"items":[]}\#(extra)}"#.utf8))
    }

    @Test func stateDecodesWithAndWithoutArchiveRev() throws {
        #expect(try state("").archiveRev == nil, "旧 Bridge：本机模式")
        #expect(try state(#","archiveRev":0"#).archiveRev == 0, "新 Bridge 尚无任何写入：0 也是远程模式")
        #expect(try state(#","archiveRev":12"#).archiveRev == 12)
    }

    @Test func archiveChangedFrameDecodesAndDrivesRefresh() {
        let ev = BridgeEventDecoder.decode(SSEFrame(id: nil, event: "archive_changed", data: #"{"rev":7}"#))
        #expect(ev == .archiveChanged(rev: 7))
        guard case .archiveChanged(let rev) = ev else { return }
        var s = ArchiveRemoteState()
        #expect(s.needsRefresh(eventRev: rev))
        s.accept(ArchiveSnapshot(rev: 7, records: []))
        #expect(!s.needsRefresh(eventRev: rev), "同一版本不重复拉")
        #expect(s.needsRefresh(eventRev: 8))
    }

    @Test func malformedArchiveChangedFallsBackToUnknown() {
        for data in ["{}", "not json", #"{"rev":"x"}"#] {
            #expect(BridgeEventDecoder.decode(SSEFrame(id: nil, event: "archive_changed", data: data)) == .unknown(name: "archive_changed"), Comment(rawValue: data))
        }
    }
}
