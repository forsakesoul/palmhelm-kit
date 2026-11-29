import Foundation
import XCTest
@testable import PalmhelmKit


// #160 M1（Mac）：Issue 浏览控制器的读取行为。假传输记录每次调用；延迟用 actor 屏障（continuation）控制，
// 迟到的成功与失败、连接代次切换、409、搜索与定位的零请求、「我」开关的可用性，以及附件链接的核验。

/// 可控的延迟屏障：未释放前 wait() 挂起，release() 后全部放行。
actor BrowseGate {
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

/// 只记录读取与写入调用的假传输。写入（预览、确认）计数单独保留，用于断言浏览路径零写入。
final class BrowseFakeTransport: IssueTaskTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private(set) var previews = 0
    private(set) var creates = 0
    var listHandler: (@Sendable (String, IssueTaskIssueState, Int) async throws -> IssueTaskListPage)?
    var detailHandler: (@Sendable (String, Int) async throws -> IssueTaskDetail)?
    var commentsHandler: (@Sendable (String, Int, String?) async throws -> IssueTaskCommentPage)?

    var calls: [String] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    private func record(_ call: String) {
        lock.lock(); recorded.append(call); lock.unlock()
    }

    func issueTaskOptions() async throws -> IssueTaskOptions {
        record("options")
        throw IssueTaskBlocked(reason: "unused")
    }

    func issueTaskList(sourceId: String, page: Int) async throws -> IssueTaskListPage {
        try await issueTaskList(sourceId: sourceId, state: .open, page: page)
    }

    func issueTaskList(sourceId: String, state: IssueTaskIssueState, page: Int) async throws -> IssueTaskListPage {
        record("list:\(sourceId):\(state.rawValue):\(page)")
        guard let handler = listHandler else { throw IssueTaskBlocked(reason: "no list handler") }
        return try await handler(sourceId, state, page)
    }

    func issueTaskDetail(sourceId: String, number: Int) async throws -> IssueTaskDetail {
        record("detail:\(sourceId):\(number)")
        guard let handler = detailHandler else { throw IssueTaskBlocked(reason: "no detail handler") }
        return try await handler(sourceId, number)
    }

    func issueTaskPreview(_ request: IssueTaskRequest) async throws -> IssueTaskPreview {
        record("preview")
        previews += 1
        throw IssueTaskBlocked(reason: "unused")
    }

    func issueTaskCreate(_ request: IssueTaskRequest) async throws -> IssueTaskCreated {
        record("create")
        creates += 1
        throw IssueTaskBlocked(reason: "unused")
    }

    func issueTaskComments(sourceId: String, number: Int, cursor: String?) async throws -> IssueTaskCommentPage {
        record("comments:\(number):\(cursor ?? "nil")")
        guard let handler = commentsHandler else { throw IssueTaskBlocked(reason: "no comments handler") }
        return try await handler(sourceId, number, cursor)
    }
}

/// 连接代次的可变盒子（闭包捕获用）。
final class BrowseEpoch: @unchecked Sendable {
    var value = 1
}

/// 调用次数计数（闭包内递增用）。
final class BrowseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        n += 1
        return n
    }
}

private let browseSid = "0123456789abcdef"
private let otherSid = "fedcba9876543210"

private func browseListPage(_ numbers: [Int], hasMore: Bool = false, viewerKnown: Bool = true) throws -> IssueTaskListPage {
    let items = numbers.map { n in
        "{\"number\":\(n),\"title\":\"t\(n)\",\"state\":\"open\",\"updatedAt\":\"2026-11-0\(n % 9 + 1)T00:00:00Z\",\"url\":\"https://github.com/o/r/issues/\(n)\",\"labels\":[],\"assignedToViewer\":false,\"createdByViewer\":false}"
    }.joined(separator: ",")
    let json = "{\"items\":[\(items)],\"page\":1,\"hasMore\":\(hasMore),\"viewerKnown\":\(viewerKnown)}"
    return try JSONDecoder().decode(IssueTaskListPage.self, from: Data(json.utf8))
}

private func browseDetail(_ number: Int) throws -> IssueTaskDetail {
    let json = "{\"number\":\(number),\"title\":\"t\",\"state\":\"open\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":\"https://github.com/o/r/issues/\(number)\",\"body\":\"b\",\"sourceVersion\":\"v\"}"
    return try JSONDecoder().decode(IssueTaskDetail.self, from: Data(json.utf8))
}

private func browseCommentPage(_ items: Int, hasMore: Bool = false) throws -> IssueTaskCommentPage {
    let one = "{\"id\":\"c\",\"author\":\"a\",\"body\":\"hi\",\"createdAt\":\"2026-11-01T00:00:00Z\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":null,\"attachments\":[],\"selectable\":false}"
    let list = Array(repeating: one, count: items).joined(separator: ",")
    let json = "{\"items\":[\(list)],\"hasMore\":\(hasMore),\"nextCursor\":null}"
    return try JSONDecoder().decode(IssueTaskCommentPage.self, from: Data(json.utf8))
}

private func browseSources() throws -> [IssueTaskSource] {
    try JSONDecoder().decode([IssueTaskSource].self, from: Data("[{\"sourceId\":\"\(browseSid)\",\"repo\":\"octo/handoff\"}]".utf8))
}

@MainActor
final class IssueTaskBrowseControllerTests: XCTestCase {
    private func controller(_ t: BrowseFakeTransport, _ epoch: BrowseEpoch) -> IssueTaskBrowseController {
        let c = IssueTaskBrowseController()
        c.bind(transport: { t }, epoch: { epoch.value })
        return c
    }

    private func waitUntilCalled(_ t: BrowseFakeTransport, containing text: String) async {
        for _ in 0..<2000 where !t.calls.contains(where: { $0.contains(text) }) {
            await Task.yield()
        }
    }

    // 读者（只读）浏览：列表、状态切换、详情、评论全程只有读取，预览与确认计数为零。
    func testReadOnlyBrowsingMakesNoWriteRequests() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try browseListPage([1, 2]) }
        t.detailHandler = { _, n in try browseDetail(n) }
        t.commentsHandler = { _, _, _ in try browseCommentPage(1) }
        let c = controller(t, BrowseEpoch())

        await c.setSource(browseSid)
        await c.setState(.closed)
        await c.openDetail(IssueTaskBrowseController.IssueKey(sourceId: c.browseSourceId ?? "", number: 7))
        await c.loadComments(first: true)

        XCTAssertEqual(t.previews, 0)
        XCTAssertEqual(t.creates, 0)
        XCTAssertTrue(t.calls.allSatisfy { $0.hasPrefix("list:") || $0.hasPrefix("detail:") || $0.hasPrefix("comments:") },
                      "只允许读取调用：\(t.calls)")
        XCTAssertTrue(t.calls.contains("list:\(browseSid):closed:1"))
        XCTAssertEqual(c.comments.items.count, 1)
    }

    // 评论 409：清空本 Issue 评论、回首屏，并以不带游标的请求再读一次。
    func testCommentSourceChangedClearsAndRereadsFromFirstPageWithoutCursor() async throws {
        let t = BrowseFakeTransport()
        t.detailHandler = { _, n in try browseDetail(n) }
        let attempts = BrowseCounter()
        t.commentsHandler = { _, _, _ in
            if attempts.next() == 1 {
                throw IssueTaskError.http(status: 409, code: "source_changed", reason: nil)
            }
            return try browseCommentPage(1)
        }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        await c.openDetail(IssueTaskBrowseController.IssueKey(sourceId: c.browseSourceId ?? "", number: 7))
        await c.loadComments(first: true)

        XCTAssertEqual(t.calls.filter { $0.hasPrefix("comments:") }, ["comments:7:nil", "comments:7:nil"])
        XCTAssertEqual(c.comments.items.count, 1, "回首屏后重新读取到评论")
        XCTAssertFalse(c.commentsChanged)
    }

    // 409 再次出现：不无限重试，显示「评论有更新」并等用户重新加载。
    func testRepeatedCommentSourceChangedStopsAndShowsReloadPrompt() async throws {
        let t = BrowseFakeTransport()
        t.detailHandler = { _, n in try browseDetail(n) }
        t.commentsHandler = { _, _, _ in throw IssueTaskError.http(status: 409, code: "source_changed", reason: nil) }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        await c.openDetail(IssueTaskBrowseController.IssueKey(sourceId: c.browseSourceId ?? "", number: 7))
        await c.loadComments(first: true)

        XCTAssertEqual(t.calls.filter { $0.hasPrefix("comments:") }.count, 2)
        XCTAssertTrue(c.commentsChanged)
        XCTAssertTrue(c.comments.items.isEmpty)
    }

    // 普通词搜索：只做已加载内筛选，零网络请求。
    func testPlainWordSearchMakesNoNetworkRequest() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try browseListPage([1, 2]) }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        let before = t.calls.count
        c.searchText = "hello"
        await c.submitSearch(sources: try browseSources())
        XCTAssertEqual(t.calls.count, before, "普通词不请求")
        XCTAssertEqual(c.visibleItems.count, 0, "只在已加载条目内筛选（这里无匹配）")
    }

    // 外仓（未允许）链接定位：只给提示，零详情请求。
    func testExternalRepoLinkMakesNoDetailRequest() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try browseListPage([1]) }
        t.detailHandler = { _, n in try browseDetail(n) }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        let before = t.calls.count
        c.searchText = "https://github.com/other/repo/issues/3"
        await c.submitSearch(sources: try browseSources())
        XCTAssertEqual(t.calls.count, before)
        XCTAssertNil(c.detail)
        XCTAssertNotNil(c.linkNote)
    }

    // 允许的仓库链接：定位到该仓库并读取一次详情。
    func testAllowedRepoLinkOpensDetailOnce() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try browseListPage([1]) }
        t.detailHandler = { _, n in try browseDetail(n) }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        c.searchText = "https://github.com/Octo/Handoff/issues/3"
        await c.submitSearch(sources: try browseSources())
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("detail:") }, ["detail:\(browseSid):3"])
        XCTAssertEqual(c.detail?.number, 3)
    }

    // viewerKnown=false：「我」不可用，筛选忽略它们，不把未知显示成 0。
    func testViewerUnknownDisablesMeFilters() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try browseListPage([1, 2], viewerKnown: false) }
        let c = controller(t, BrowseEpoch())
        await c.setSource(browseSid)
        XCTAssertFalse(c.canUseMeFilters)
        c.browseFilter.assignedToMe = true
        XCTAssertEqual(c.visibleItems.count, 2, "未知身份时忽略「指派给我」")
    }

    // 迟到的成功：换仓库后，旧仓库的结果被丢弃。
    func testLateSuccessFromPreviousSourceIsDropped() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { sid, _, _ in
            if sid == browseSid {
                await gate.wait()
                return try browseListPage([100])
            }
            return try browseListPage([200])
        }
        let c = controller(t, BrowseEpoch())
        let late = Task { await c.setSource(browseSid) }
        await waitUntilCalled(t, containing: "list:\(browseSid)")
        await c.setSource(otherSid)
        await gate.release()
        await late.value
        XCTAssertEqual(c.browse.pager.items.map(\.number), [200])
    }

    // 迟到的失败：换仓库后，旧仓库的失败不改变新列表的状态。
    func testLateFailureFromPreviousSourceIsDropped() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { sid, _, _ in
            if sid == browseSid {
                await gate.wait()
                throw IssueTaskError.http(status: 503, code: "source_unavailable", reason: nil)
            }
            return try browseListPage([200])
        }
        let c = controller(t, BrowseEpoch())
        let late = Task { await c.setSource(browseSid) }
        await waitUntilCalled(t, containing: "list:\(browseSid)")
        await c.setSource(otherSid)
        await gate.release()
        await late.value
        XCTAssertEqual(c.browse.pager.items.map(\.number), [200])
        if case .failed = c.browse.pager.phase { XCTFail("迟到的失败不应改变新列表") }
    }

    // 连接代次切换：在途结果到达时已不属于当前连接，丢弃。
    func testLateResultAfterConnectionChangeIsDropped() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { _, _, _ in
            await gate.wait()
            return try browseListPage([300])
        }
        let epoch = BrowseEpoch()
        let c = controller(t, epoch)
        let late = Task { await c.setSource(browseSid) }
        await waitUntilCalled(t, containing: "list:\(browseSid)")
        epoch.value = 2
        await gate.release()
        await late.value
        XCTAssertTrue(c.browse.pager.items.isEmpty)
    }

    // 附件：只接受 GitHub 上传资源的严格形式（与服务端 uploadRe 一致），其它一律不可打开。
}


// #160 M1 修补（m1-fix-guide §6）：重检票据、评论 409 与详情身份、评论重试游标、跨仓定位、
// Options 撤源与未授权、尾部续页单飞。复用 IssueTaskBrowseControllerTests 中的 BrowseGate/BrowseFakeTransport/BrowseCounter/BrowseEpoch。

private let fixSid = "0123456789abcdef"
private let fixOther = "fedcba9876543210"

@MainActor private func fixKey(_ c: IssueTaskBrowseController, _ n: Int) -> IssueTaskBrowseController.IssueKey {
    IssueTaskBrowseController.IssueKey(sourceId: c.browseSourceId ?? "", number: n)
}

private func fixPage(_ items: String, page: Int = 1, hasMore: Bool = false, viewerKnown: Bool = true) throws -> IssueTaskListPage {
    try JSONDecoder().decode(IssueTaskListPage.self, from: Data(
        "{\"items\":[\(items)],\"page\":\(page),\"hasMore\":\(hasMore),\"nextPage\":\(hasMore ? "\(page + 1)" : "null"),\"viewerKnown\":\(viewerKnown)}".utf8))
}

private func fixItem(_ n: Int, labels: String = "[]") -> String {
    "{\"number\":\(n),\"title\":\"t\(n)\",\"state\":\"open\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":\"https://github.com/o/r/issues/\(n)\",\"labels\":\(labels),\"assignedToViewer\":false,\"createdByViewer\":false}"
}

private func fixDetail(_ n: Int) throws -> IssueTaskDetail {
    try JSONDecoder().decode(IssueTaskDetail.self, from: Data(
        "{\"number\":\(n),\"title\":\"t\",\"state\":\"open\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":\"https://github.com/o/r/issues/\(n)\",\"body\":\"b\",\"sourceVersion\":\"v\"}".utf8))
}

private func fixComments(_ json: String) throws -> IssueTaskCommentPage {
    try JSONDecoder().decode(IssueTaskCommentPage.self, from: Data(json.utf8))
}

private let fixOneComment = "{\"id\":\"c1\",\"author\":\"a\",\"body\":\"hi\",\"createdAt\":\"2026-11-01T00:00:00Z\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":null,\"attachments\":[],\"selectable\":false}"

private func fixOptions(sources: [String], viewerKnown: Bool? = true, readV2: Bool = true) throws -> IssueTaskOptions {
    let list = sources.map { "{\"sourceId\":\"\($0)\",\"repo\":\"octo/\($0.prefix(4))\"}" }.joined(separator: ",")
    let vk = viewerKnown.map { ",\"viewerKnown\":\($0)" } ?? ""
    return try JSONDecoder().decode(IssueTaskOptions.self, from: Data(
        "{\"createSupported\":true,\"dispatchEnabled\":true,\"github\":{\"available\":true,\"createSupported\":true,\"readV2Supported\":\(readV2)\(vk)},\"sources\":[\(list)],\"targets\":[],\"maxPromptUnits\":8000}".utf8))
}

private func fixUnavailableOptions(reason: String) throws -> IssueTaskOptions {
    try JSONDecoder().decode(IssueTaskOptions.self, from: Data(
        "{\"createSupported\":false,\"dispatchEnabled\":true,\"github\":{\"available\":false,\"createSupported\":false,\"reason\":\"\(reason)\"},\"sources\":[],\"targets\":[],\"maxPromptUnits\":8000}".utf8))
}

/// 每次调用依次使用不同的闸门（超出列表时直接放行）。
final class FixGates: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [BrowseGate]
    private var index = 0
    init(_ gates: [BrowseGate]) { self.gates = gates }
    func next() -> BrowseGate? {
        lock.lock(); defer { lock.unlock() }
        guard index < gates.count else { return nil }
        index += 1
        return gates[index - 1]
    }
}

@MainActor
final class IssueTaskBrowseFixControllerTests: XCTestCase {
    private func controller(_ t: BrowseFakeTransport, _ epoch: BrowseEpoch = BrowseEpoch()) -> IssueTaskBrowseController {
        let c = IssueTaskBrowseController()
        c.bind(transport: { t }, epoch: { epoch.value })
        return c
    }

    private func waitUntilCalled(_ t: BrowseFakeTransport, containing text: String) async {
        for _ in 0..<2000 where !t.calls.contains(where: { $0.contains(text) }) {
            await Task.yield()
        }
    }

    private func waitForListCalls(_ t: BrowseFakeTransport, _ n: Int) async {
        for _ in 0..<2000 where t.calls.filter({ $0.hasPrefix("list:") }).count < n {
            await Task.yield()
        }
    }

    // 重检：同源同状态的旧首屏在重检后被丢弃；新首屏完成前不显示旧内容，之后只显示新结果。
    func testRecheckDiscardsOldSameSourceFirstPage() async throws {
        let t = BrowseFakeTransport()
        let g1 = BrowseGate()
        let g2 = BrowseGate()
        let gates = FixGates([g1, g2])
        t.listHandler = { _, _, _ in
            if let g = gates.next() { await g.wait() }
            return try fixPage(fixItem(100))
        }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        let old = Task { await c.startList() }
        await waitForListCalls(t, 1)

        c.invalidateForRecheck()
        c.applyOptions(try fixOptions(sources: [fixSid]))
        let fresh = Task { await c.startList() }
        await waitForListCalls(t, 2)

        // 旧首屏此时成功到达：不得进入列表，新请求仍在加载且没有旧内容。
        await g1.release()
        await old.value
        XCTAssertTrue(c.browse.pager.items.isEmpty, "旧首屏不能进入新列表")
        if case .loading = c.browse.pager.phase {} else { XCTFail("新列表应仍在加载中") }

        await g2.release()
        await fresh.value
        XCTAssertEqual(c.browse.pager.items.map(\.number), [100])
    }

    // 评论 409 只能影响发起它的那一个 Issue：关闭后打开 #8，#7 迟到的 409 不得重读或污染 #8。
    func testLateComment409CannotReloadAnotherIssue() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1)) }
        t.detailHandler = { _, n in try fixDetail(n) }
        t.commentsHandler = { _, n, _ in
            if n == 7 {
                await gate.wait()
                throw IssueTaskError.http(status: 409, code: "source_changed", reason: nil)
            }
            return try fixComments("{\"items\":[\(fixOneComment)],\"hasMore\":false,\"nextCursor\":null}")
        }
        let c = controller(t)
        await c.setSource(fixSid)
        await c.openDetail(fixKey(c, 7))
        let late = Task { await c.loadComments(first: true) }
        await waitUntilCalled(t, containing: "comments:7:nil")

        c.closeDetail()
        await c.openDetail(fixKey(c, 8))
        await gate.release()
        await late.value

        XCTAssertEqual(c.detail?.number, 8)
        XCTAssertFalse(t.calls.contains(where: { $0.hasPrefix("comments:8") }), "#8 不得发评论请求")
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("comments:7") }.count, 1, "#7 的 409 不得重读")
        XCTAssertTrue(c.comments.items.isEmpty)
        XCTAssertFalse(c.commentsChanged)
        XCTAssertNil(c.notice)
    }

    // 评论续页失败后重试：保留详情与原 cursor，列表请求数不变。
    func testCommentRetryKeepsOriginalCursorAndDetail() async throws {
        let t = BrowseFakeTransport()
        let attempts = BrowseCounter()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1)) }
        t.detailHandler = { _, n in try fixDetail(n) }
        t.commentsHandler = { _, _, _ in
            switch attempts.next() {
            case 1: return try fixComments("{\"items\":[\(fixOneComment)],\"hasMore\":true,\"nextCursor\":\"c1\"}")
            case 2: throw URLError(.timedOut)
            default: return try fixComments("{\"items\":[],\"hasMore\":false,\"nextCursor\":null}")
            }
        }
        let c = controller(t)
        await c.setSource(fixSid)
        await c.openDetail(fixKey(c, 7))
        await c.loadComments(first: true)
        let identity = try XCTUnwrap(c.detailIdentity)
        await c.loadComments(.next, for: identity)
        XCTAssertEqual(c.comments.items.count, 1, "失败时保留已加载的条目")
        await c.loadComments(.retry, for: identity)

        XCTAssertEqual(t.calls.filter { $0.hasPrefix("comments:") }, ["comments:7:nil", "comments:7:c1", "comments:7:c1"])
        XCTAssertEqual(c.detail?.number, 7)
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("list:") }.count, 1)
    }

    // 跨仓定位：只读取被定位仓库的详情，不切换浏览仓库；迟到的旧详情不得覆盖新的详情。
    func testCrossSourceLocatorKeepsBrowseAndDiscardsLateDetail() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { sid, _, _ in try fixPage(fixItem(1) + "," + fixItem(2)) }
        t.detailHandler = { sid, n in
            if sid == fixOther && n == 7 { await gate.wait() }
            return try fixDetail(n)
        }
        let c = controller(t)
        let sources = try fixOptions(sources: [fixSid, fixOther]).sources
        await c.setSource(fixSid)
        c.searchText = "https://github.com/octo/\(fixOther.prefix(4))/issues/7"

        let late = Task { await c.submitSearch(sources: sources) }
        await waitUntilCalled(t, containing: "detail:\(fixOther):7")
        XCTAssertEqual(c.browseSourceId, fixSid, "定位不切换浏览仓库")
        XCTAssertFalse(t.calls.contains(where: { $0.hasPrefix("list:\(fixOther)") }), "不发被定位仓库的列表")

        await c.openDetail(IssueTaskBrowseController.IssueKey(sourceId: fixSid, number: 8))
        await gate.release()
        await late.value

        XCTAssertEqual(c.detailIdentity?.key, IssueTaskBrowseController.IssueKey(sourceId: fixSid, number: 8))
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1, 2], "浏览的分页与筛选保留")
    }

    // Options 撤源：只影响被撤的仓库；无权仓库不再读取；未授权才回报证据失效，暂态故障不回报。
    func testOptionsInvalidatesOnlyObservedUnauthorizedSelection() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1)) }
        t.detailHandler = { _, n in try fixDetail(n) }
        let c = controller(t)
        var lost: [IssueTaskReadFault] = []
        c.onEvidenceLost = { fault, _ in lost.append(fault) }

        c.applyOptions(try fixOptions(sources: [fixSid, fixOther]))
        XCTAssertEqual(c.browseSourceId, fixSid, "默认取第一个允许仓库")
        await c.startList()
        await c.openDetail(fixKey(c, 1))
        XCTAssertNotNil(c.detail)

        c.applyOptions(try fixOptions(sources: [fixOther]))
        XCTAssertNil(c.detail, "被撤仓库的详情不可见")
        XCTAssertEqual(c.browseSourceId, fixOther)
        XCTAssertTrue(c.browse.pager.items.isEmpty)
        await c.startList()
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1], "仍允许的仓库可读")

        // 同 ID 重检：内容全部失效，新选项应用前不显示旧内容。
        c.invalidateForRecheck()
        XCTAssertTrue(c.browse.pager.items.isEmpty)
        c.applyOptions(try fixOptions(sources: [fixOther]))

        // 未授权回报失效；暂态网络故障保留旧页、不回报。
        t.listHandler = { _, _, _ in throw IssueTaskError.http(status: 401, code: "unauthorized", reason: nil) }
        await c.startList()
        XCTAssertEqual(lost, [.unauthorized])
        t.listHandler = { _, _, _ in try fixPage(fixItem(3), hasMore: true) }
        await c.startList()
        t.listHandler = { _, _, _ in throw URLError(.notConnectedToInternet) }
        await c.loadMore()
        XCTAssertEqual(lost, [.unauthorized], "暂态故障不回报证据失效")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [3], "暂态故障保留已加载的条目")
    }

    // viewerKnown：Options 明确为 false 时「我」禁用并忽略筛选；有效的新选项恢复可用。
    func testOptionsViewerUnknownDisablesMeFiltersAndRecovers() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1), viewerKnown: true) }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid], viewerKnown: false))
        await c.startList()
        XCTAssertFalse(c.canUseMeFilters, "Options 明确无法核验时禁用")
        c.applyOptions(try fixOptions(sources: [fixSid], viewerKnown: true))
        await c.startList()
        XCTAssertTrue(c.canUseMeFilters)
    }

    // 尾部续页：同一票据双触发只读一次；标签随采纳的新页变化，输入不改变标签；失败后旧票据不可用，手工重试原页。
    func testVisibleTailIsSingleFlightAndStopsOnFault() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        let labels = "[{\"name\":\"Bug\",\"color\":\"ff0000\"}]"
        t.listHandler = { _, _, page in
            if page == 1 { return try fixPage(fixItem(1) + "," + fixItem(2), page: 1, hasMore: true) }
            if page == 2 { await gate.wait(); return try fixPage(fixItem(3, labels: labels), page: 2, hasMore: true) }
            throw URLError(.timedOut)
        }
        let c = controller(t)
        await c.setSource(fixSid)
        let ticket = try XCTUnwrap(c.tailTicket)

        let first = Task { await c.loadMore(for: ticket) }
        await waitUntilCalled(t, containing: "list:\(fixSid):open:2")
        XCTAssertNil(c.tailTicket, "在途期间不再给出票据")
        await c.loadMore(for: ticket)
        XCTAssertEqual(t.calls.filter { $0.hasSuffix(":2") }.count, 1, "同一票据只发一次")

        let before = c.labelCounts
        c.searchText = "t3"
        XCTAssertEqual(c.labelCounts, before, "输入不改变标签")
        c.searchText = ""
        await gate.release()
        await first.value
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1, 2, 3])
        XCTAssertEqual(c.labelCounts.map(\.label.name), ["Bug"], "采纳新页后标签更新")

        // 第三页失败：旧票据不再可用；手工重试仍是原页。
        let next = try XCTUnwrap(c.tailTicket)
        await c.loadMore(for: next)
        if case .failed = c.browse.pager.phase {} else { XCTFail("第三页应失败") }
        XCTAssertNil(c.tailTicket)
        await c.loadMore(for: next)
        XCTAssertEqual(t.calls.filter { $0.hasSuffix(":3") }.count, 1, "失败后旧票据不再续页")
        await c.retryList()
        XCTAssertEqual(t.calls.filter { $0.hasSuffix(":3") }.count, 2, "手工重试原页")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1, 2, 3], "失败保留已加载条目")
    }

    // O1-014 3a：详情打开失败后重试只重开同一条，不重读列表（已加载页保留）。
    func testRetryAfterDetailFailureReopensSameIssueWithoutListReload() async throws {
        final class Flip: @unchecked Sendable { var failNext = true }
        let flip = Flip()
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1) + "," + fixItem(2)) }
        t.detailHandler = { _, _ in
            if flip.failNext { flip.failNext = false; throw URLError(.timedOut) }
            return try fixDetail(7)
        }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        let listCalls = t.calls.filter { $0.hasPrefix("list:") }.count
        let key = fixKey(c, 7)
        await c.openDetail(key)
        XCTAssertNil(c.detail)
        XCTAssertNotNil(c.notice, "详情失败有故障呈现")
        await c.retryAfterFault()
        XCTAssertEqual(c.detailIdentity?.key, key, "重试只重开这一条")
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("list:") }.count, listCalls, "不重读列表")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1, 2], "已加载页保留")
    }

    // O1-014 建议一：gh 暂态不可用保留已加载页并暂停新读取；只有没有可读仓库（no_sources）才清空。
    func testTransientGitHubUnavailableKeepsPagesAndPausesReads() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1)) }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        c.applyOptions(try fixUnavailableOptions(reason: "github_unavailable"))
        XCTAssertEqual(c.browseSourceId, fixSid, "暂态不清仓库")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1], "保留已加载页")
        let before = t.calls.count
        await c.startList()
        await c.loadMore()
        XCTAssertEqual(t.calls.count, before, "暂停期间不发读取")

        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("list:") }.count, 2, "恢复后重读")
    }

    func testPermanentNoSourcesClearsBrowse() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, _ in try fixPage(fixItem(1)) }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        c.applyOptions(try fixUnavailableOptions(reason: "no_sources"))
        XCTAssertNil(c.browseSourceId)
        XCTAssertTrue(c.browse.pager.items.isEmpty)
    }

    // O1-014 2：重新检查失败时旧列表不被采纳；之后再成功读取选项即恢复。
    func testRecheckFailureKeepsListFrozenUntilNextOptions() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { _, _, _ in await gate.wait(); return try fixPage(fixItem(1)) }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        let first = Task { @MainActor in await c.startList() }
        for _ in 0..<2000 where !t.calls.contains(where: { $0.hasPrefix("list:") }) { await Task.yield() }
        c.invalidateForRecheck() // 重新检查开始，随后失败：不调用 applyOptions
        await gate.release()
        await first.value
        XCTAssertTrue(c.browse.pager.items.isEmpty, "失败期间旧列表不被采纳")

        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1], "再次成功检查后恢复")
    }

}

// 关闭（endBrowsing）后迟到的列表结果不得落地；重绑但未应用新 Options 时保持冻结。
@MainActor
final class IssueTaskEndBrowsingControllerTests: XCTestCase {
    func testEndBrowsingDiscardsInFlightListAndRebindRequiresOptions() async throws {
        let t = BrowseFakeTransport()
        let gate = BrowseGate()
        t.listHandler = { _, _, _ in await gate.wait(); return try browseListPage([1]) }
        let c = IssueTaskBrowseController()
        c.bind(transport: { t }, epoch: { 0 })
        c.applyOptions(try fixOptions(sources: [fixSid]))
        let first = Task { @MainActor in await c.startList() }
        for _ in 0..<2000 where !t.calls.contains(where: { $0.hasPrefix("list:") }) { await Task.yield() }
        c.endBrowsing()
        c.bind(transport: { t }, epoch: { 0 })
        await gate.release()
        await first.value
        XCTAssertTrue(c.browse.pager.items.isEmpty, "关闭后旧结果不落地")
        await c.startList()
        XCTAssertEqual(t.calls.filter { $0.hasPrefix("list:") }.count, 1, "未应用 Options 时不发读取")
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1])
    }
}

// #160 Kit-A K8：v2 列表分页契约在控制器层的行为（缺 hasMore / nextPage 不符 为可重试故障；旧桥不校验；换来源后仍生效）。
private func fixListPageJSON(_ items: String, page: Int, _ tail: String) throws -> IssueTaskListPage {
    try JSONDecoder().decode(IssueTaskListPage.self, from: Data("{\"items\":[\(items)],\"page\":\(page),\(tail),\"viewerKnown\":true}".utf8))
}

@MainActor
extension IssueTaskBrowseFixControllerTests {
    // 空页但 hasMore 为真：不结束，续读下一页。
    func testV2EmptyPageWithHasMoreContinues() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, page in
            page == 1 ? try fixPage("", hasMore: true) : try fixPage(fixItem(2))
        }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        await c.loadMore()
        XCTAssertTrue(t.calls.contains("list:\(fixSid):open:2"), "空页 hasMore 时应续读第 2 页：\(t.calls)")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [2])
    }

    // 第 2 页缺 hasMore：可重试故障，保留第 1 页，retry 只重读原页，不报证据失效。
    func testV2MissingHasMoreIsRetryableFault() async throws {
        let t = BrowseFakeTransport()
        let fail = BrowseCounter()
        t.listHandler = { _, _, page in
            if page == 1 { return try fixPage(fixItem(1), hasMore: true) }
            return fail.next() == 1 ? try fixListPageJSON(fixItem(2), page: 2, "\"nextPage\":null") : try fixPage(fixItem(2))
        }
        let c = controller(t)
        var lost: [IssueTaskReadFault] = []
        c.onEvidenceLost = { fault, _ in lost.append(fault) }
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        await c.loadMore()
        if case .failed = c.browse.pager.phase {} else { XCTFail("缺 hasMore 应进入可重试故障：\(c.browse.pager.phase)") }
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1], "保留已收页")
        await c.retryList()
        XCTAssertEqual(t.calls.filter { $0 == "list:\(fixSid):open:2" }.count, 2, "retry 只重读原页：\(t.calls)")
        XCTAssertFalse(t.calls.contains("list:\(fixSid):open:3"))
        XCTAssertTrue(lost.isEmpty, "分页元数据故障不是证据失效")
    }

    // hasMore 为真但 nextPage 不是下一页：同样是可重试故障。
    func testV2NextPageMismatchIsRetryableFault() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, page in
            if page == 1 { return try fixPage(fixItem(1), hasMore: true) }
            return try fixListPageJSON(fixItem(2), page: 2, "\"hasMore\":true,\"nextPage\":4")
        }
        let c = controller(t)
        var lost: [IssueTaskReadFault] = []
        c.onEvidenceLost = { fault, _ in lost.append(fault) }
        c.applyOptions(try fixOptions(sources: [fixSid]))
        await c.startList()
        await c.loadMore()
        if case .failed = c.browse.pager.phase {} else { XCTFail("nextPage 不符应进入可重试故障") }
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1])
        XCTAssertTrue(lost.isEmpty, "onEvidenceLost 不应被调用")
    }

    // 旧桥（readV2 为假）：缺 hasMore 的非空页按旧规则续读。
    func testLegacyPageKeepsNonEmptyFallback() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, page in
            page == 1 ? try fixListPageJSON(fixItem(1), page: 1, "\"nextPage\":null") : try fixListPageJSON(fixItem(2), page: 2, "\"nextPage\":null")
        }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid], readV2: false))
        await c.startList()
        await c.loadMore()
        XCTAssertTrue(t.calls.contains("list:\(fixSid):open:2"), "旧桥非空页应继续翻页：\(t.calls)")
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1, 2])
    }

    // 换来源重建列表后，v2 校验仍然生效（readV2 在 resetBrowse 中保留）。
    func testReadV2SurvivesResetBrowse() async throws {
        let t = BrowseFakeTransport()
        t.listHandler = { _, _, page in
            page == 1 ? try fixPage(fixItem(1), hasMore: true) : try fixListPageJSON(fixItem(2), page: 2, "\"nextPage\":null")
        }
        let c = controller(t)
        c.applyOptions(try fixOptions(sources: [fixSid, fixOther]))
        await c.setSource(fixOther)
        await c.startList()
        await c.loadMore()
        if case .failed = c.browse.pager.phase {} else { XCTFail("换来源后 v2 缺 hasMore 仍应被拒绝") }
        XCTAssertEqual(c.browse.pager.items.map(\.number), [1])
    }
}
