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
}
