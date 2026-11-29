import Foundation
import Observation

// #160：Issue 浏览的状态与网络编排（迁自 Mac 的 M1 控制器，指南 kit-browse-migration §2）。视图只负责展示。
// 浏览态与派发来源分开：这里从不写 IssueTaskDraft（「使用这条 Issue」由视图调用 draft）。
// 票据：列表用连接代次 + 浏览代次；详情用详情代次；评论用在途序号。所有结果落地前都核对票据。
@MainActor
@Observable
public final class IssueTaskBrowseController {
    /// 一个 Issue 的稳定身份：仓库与编号。
    public struct IssueKey: Equatable, Hashable, Sendable {
        public let sourceId: String
        public let number: Int
        public init(sourceId: String, number: Int) {
            self.sourceId = sourceId
            self.number = number
        }
    }

    /// 当前打开的详情身份（仓库、编号与详情代次）。
    public struct DetailIdentity: Equatable, Sendable {
        public let key: IssueKey
        let revision: Int
    }

    /// 列表读取的票据：连接代次、浏览代次、仓库与状态。
    struct ListTicket: Equatable {
        let epoch: Int
        let revision: Int
        let sourceId: String
        let state: IssueTaskIssueState
    }

    /// 可见尾部续页的票据：绑定这一轮要读的页，同一票据只读一次。
    public struct TailTicket: Equatable, Sendable {
        let epoch: Int
        let revision: Int
        let sourceId: String
        let state: IssueTaskIssueState
        let nextPage: Int
    }

    public enum CommentRead: Sendable { case first, next, retry }
    public enum ReadOrigin: Equatable, Sendable { case list(String), detail(IssueKey) }

    public private(set) var browseSourceId: String?
    public private(set) var browseState: IssueTaskIssueState = .open
    public var browseFilter = IssueTaskFilter()
    public var searchText = ""

    public private(set) var browse = IssueTaskIssueList()
    public private(set) var detail: IssueTaskDetail?
    public private(set) var detailIdentity: DetailIdentity?
    public private(set) var comments = IssueTaskCommentPager()
    public private(set) var commentsChanged = false
    public private(set) var notice: IssueTaskReadFault?
    public private(set) var linkNote: String?
    public private(set) var labelCounts: [IssueTaskLabelCount] = []
    private(set) var optionsViewerKnown: Bool?
    /// gh 暂态不可用（如探针超时）：保留已加载内容，暂停新读取，直到下一次 options 恢复可用。
    public private(set) var readsPaused = false
    /// 最近一次详情打开失败的编号：重试时只重开这一条，不重读列表。内部使用，不导出。
    private(set) var failedDetailKey: IssueKey?

    @ObservationIgnored private var browseRevision = 0
    @ObservationIgnored private var optionsStillRequired = false
    @ObservationIgnored private var detailRevision = 0
    @ObservationIgnored private var commentSerial = 0
    @ObservationIgnored private var activeComment: Int?
    @ObservationIgnored private var transport: (() -> IssueTaskTransport?)?
    @ObservationIgnored private var epoch: (() -> Int)?
    /// 证据失效（未授权、仓库不可读、来源变化）时通知视图，由视图决定清理与提示。
    @ObservationIgnored public var onEvidenceLost: ((IssueTaskReadFault, ReadOrigin) -> Void)?

    public init() {}

    /// 注入读取传输与连接代次（视图在 task 中绑定；测试直接绑定假传输）。
    public func bind(transport: @escaping () -> IssueTaskTransport?, epoch: @escaping () -> Int) {
        self.transport = transport
        self.epoch = epoch
    }

    /// 结束浏览（sheet 关闭或连接换代）：作废在途结果、解除注入闭包。再次使用前须先应用新 Options。
    public func endBrowsing() {
        optionsStillRequired = true
        onEvidenceLost = nil
        resetBrowse()
        transport = nil
        epoch = nil
    }

    private func currentEpoch() -> Int { epoch?() ?? 0 }

    private func listTicket() -> ListTicket? {
        guard !optionsStillRequired, !readsPaused, let sourceId = browseSourceId else { return nil }
        return ListTicket(epoch: currentEpoch(), revision: browseRevision, sourceId: sourceId, state: browseState)
    }

    /// 「我」开关：列表页报告可核验，且 options 没有明确说明无法核验。
    public var canUseMeFilters: Bool { browse.viewerKnown && optionsViewerKnown != false }

    /// 当前可见条目：已加载内筛选（搜索框文字并入筛选，本地计算，零网络）。
    public var visibleItems: [IssueTaskListItem] {
        var f = browseFilter
        f.text = searchText
        return f.apply(browse.pager.items, viewerKnown: canUseMeFilters)
    }

    /// 列表尾部续页票据：只有 pager 空闲且已有页时才给出。
    public var tailTicket: TailTicket? {
        guard let t = listTicket(), browse.pager.phase == .idle, browse.pager.key != nil else { return nil }
        return TailTicket(epoch: t.epoch, revision: t.revision, sourceId: t.sourceId, state: t.state,
                          nextPage: browse.pager.pagesLoaded + 1)
    }

    // MARK: 来源、状态与列表

    /// 换仓库：清空并重读列表；同一仓库不重复请求。
    public func setSource(_ id: String?) async {
        guard id != browseSourceId else { return }
        browseSourceId = id
        await startList()
    }

    /// 换状态：开放与已关闭各自重读，不把开放项串进关闭。
    public func setState(_ state: IssueTaskIssueState) async {
        guard state != browseState else { return }
        browseState = state
        await startList()
    }

    /// 清空浏览内容：浏览代次加一（在途结果作废），详情与评论一并失效。
    private func resetBrowse() {
        browseRevision += 1
        let v2 = browse.readV2   // 换来源重建列表时保留 readV2，否则 v2 的分页校验会失效。
        browse = IssueTaskIssueList()
        browse.readV2 = v2
        if !labelCounts.isEmpty { labelCounts = [] }
        closeDetail()
        linkNote = nil
    }

    /// 重新检查开始：冻结浏览，直到新选项应用。
    public func invalidateForRecheck() {
        optionsStillRequired = true
        resetBrowse()
    }

    /// 应用新选项：撤源、无 GitHub 或旧 Bridge 时收敛状态，并解除冻结。
    public func applyOptions(_ new: IssueTaskOptions) {
        browse.readV2 = new.github.readV2
        optionsViewerKnown = new.github.viewerKnown
        if !new.github.readV2 { browseState = .open }
        let allowed = Set(new.sources.map(\.sourceId))
        // 只有「没有可读仓库」才清空浏览；其它不可用（gh 探针超时等）是暂态，保留已加载页并暂停读取。
        let permanent = new.github.reason == "no_sources"
        if !new.github.available {
            if permanent {
                readsPaused = false
                if browseSourceId != nil { browseSourceId = nil; resetBrowse() }
            } else {
                readsPaused = true
            }
        } else {
            readsPaused = false
            if let current = browseSourceId, !allowed.contains(current) {
                browseSourceId = nil
                resetBrowse()
            } else if let key = detailIdentity?.key, !allowed.contains(key.sourceId) {
                closeDetail()
            }
        }
        if new.github.available, browseSourceId == nil, let first = new.sources.first?.sourceId {
            browseSourceId = first
        }
        optionsStillRequired = false
    }

    /// 列表从第一页重读：先失效旧结果，再发起第一页。
    public func startList() async {
        guard !optionsStillRequired, !readsPaused else { return }
        resetBrowse()
        guard let ticket = listTicket(), let transport = transport?() else { return }
        let request = browse.start(sourceId: ticket.sourceId, state: ticket.state)
        await fetchPage(request, ticket: ticket, transport: transport)
    }

    public func loadMore() async {
        guard let ticket = listTicket(), let transport = transport?(), let request = browse.next() else { return }
        await fetchPage(request, ticket: ticket, transport: transport)
    }

    /// 尾部票据：只在票据仍然有效时续页（同一票据重复触发只发一次）。
    public func loadMore(for expected: TailTicket) async {
        guard tailTicket == expected else { return }
        await loadMore()
    }

    public func retryList() async {
        guard let ticket = listTicket(), let transport = transport?(), let request = browse.retry() else { return }
        await fetchPage(request, ticket: ticket, transport: transport)
    }

    /// 故障动作：列表失败重试原页；详情失败重开同一条；否则重读列表。
    public func retryAfterFault() async {
        if case .failed = browse.pager.phase { await retryList(); return }
        if let key = failedDetailKey, detailIdentity == nil { await openDetail(key); return }
        await startList()
    }

    private func fetchPage(_ request: IssueTaskListRequest, ticket: ListTicket, transport: IssueTaskTransport) async {
        do {
            let page = try await transport.issueTaskList(sourceId: ticket.sourceId, state: ticket.state, page: request.page)
            guard listTicket() == ticket else { return }
            let oldItems = browse.pager.items
            guard browse.metadataIsValid(page, for: request) else {
                // 单一可重试的列表故障：保留已收页，retryList() 只重试原页；这不是证据失效，不调用 reportInvalidEvidence。
                _ = browse.fail(.other(code: "bad_page"), for: request)
                return
            }
            guard browse.accept(page, for: request) else { return }
            if browse.pager.items != oldItems {
                let next = IssueTaskLabels.aggregate(browse.pager.items)
                if next != labelCounts { labelCounts = next }
            }
        } catch {
            guard listTicket() == ticket else { return }
            let fault = IssueTaskReadFault.classify(error)
            guard browse.fail(fault, for: request) else { return }
            reportInvalidEvidence(fault, from: .list(ticket.sourceId))
        }
    }

    // MARK: 详情与评论

    /// 打开详情：详情代次守卫，连接或代次变化即丢弃；不写草稿。
    public func openDetail(_ key: IssueKey) async {
        guard !optionsStillRequired, !readsPaused, let transport = transport?() else { return }
        closeDetail()
        linkNote = nil
        failedDetailKey = nil
        let revision = detailRevision
        let startedEpoch = currentEpoch()
        do {
            let item = try await transport.issueTaskDetail(sourceId: key.sourceId, number: key.number)
            guard currentEpoch() == startedEpoch, revision == detailRevision, !optionsStillRequired,
                  item.number == key.number else { return }
            detail = item
            detailIdentity = DetailIdentity(key: key, revision: revision)
        } catch {
            guard currentEpoch() == startedEpoch, revision == detailRevision, !optionsStillRequired else { return }
            let fault = IssueTaskReadFault.classify(error)
            notice = fault
            failedDetailKey = key
            reportInvalidEvidence(fault, from: .detail(key))
        }
    }

    /// 关闭详情：详情代次加一，评论的在途结果与当前详情全部失效。
    public func closeDetail() {
        detailRevision += 1
        detailIdentity = nil
        detail = nil
        notice = nil
        failedDetailKey = nil
        activeComment = nil
        comments = IssueTaskCommentPager()
        commentsChanged = false
    }

    /// 评论：首次切到评论才读取；续页只用返回的游标；每次读取都核对详情身份与连接代次。
    func loadComments(first: Bool) async {
        guard let identity = detailIdentity else { return }
        await loadComments(first ? .first : .next, for: identity)
    }

    public func loadComments(_ read: CommentRead, for expected: DetailIdentity) async {
        await loadComments(read, for: expected, mayRestart: true)
    }

    private func loadComments(_ read: CommentRead, for expected: DetailIdentity, mayRestart: Bool) async {
        guard detailIdentity == expected, !optionsStillRequired, activeComment == nil,
              let transport = transport?() else { return }
        let startedEpoch = currentEpoch()
        let key = expected.key
        let request: IssueTaskCommentPager.Request?
        switch read {
        case .first:
            request = comments.start(key: "\(key.sourceId)|\(key.number)")
            commentsChanged = false
        case .next:
            request = comments.next()
        case .retry:
            request = comments.retry()
        }
        guard let request else { return }
        commentSerial += 1
        let serial = commentSerial
        activeComment = serial
        let result: Result<IssueTaskCommentPage, Error>
        do {
            result = .success(try await transport.issueTaskComments(sourceId: key.sourceId, number: key.number, cursor: request.cursor))
        } catch {
            result = .failure(error)
        }
        guard activeComment == serial, detailIdentity == expected, currentEpoch() == startedEpoch, !optionsStillRequired else { return }
        activeComment = nil
        switch result {
        case let .success(page):
            comments.accept(page, for: request)
        case let .failure(error):
            let fault = IssueTaskReadFault.classify(error)
            guard comments.fail(fault, for: request) else { return }
            if fault == .sourceChanged {
                comments = IssueTaskCommentPager()
                commentsChanged = true
                if mayRestart { await loadComments(.first, for: expected, mayRestart: false) }
            } else {
                reportInvalidEvidence(fault, from: .detail(key))
            }
        }
    }

    // MARK: 定位与搜索

    /// 搜索框输入解析为定位目标：#编号只在当前仓库内；链接必须在允许清单里。不发请求，只返回目标。
    public func locate(_ input: String, sources: [IssueTaskSource]) -> IssueKey? {
        linkNote = nil
        guard let locator = IssueTaskLocator.parse(input) else { return nil }
        switch locator.resolve(currentSourceId: browseSourceId, sources: sources) {
        case let .read(sourceId, number):
            return IssueKey(sourceId: sourceId, number: number)
        case let .repoNotAllowed(repo, _):
            linkNote = IssueTaskCopy.notAllowed(repo: repo) + " " + IssueTaskCopy.allowOnMac
        case .needsSource:
            linkNote = IssueTaskCopy.chooseRepoFirst
        }
        return nil
    }

    /// 搜索框 Return：只定位，普通词不请求。定位只读取目标详情，不改变列表。
    func submitSearch(sources: [IssueTaskSource]) async {
        guard let key = locate(searchText, sources: sources) else { return }
        await openDetail(key)
    }

    public func toggleLabel(_ key: String) {
        if browseFilter.labels.contains(key) {
            browseFilter.labels.remove(key)
        } else {
            browseFilter.labels.insert(key)
        }
    }

    // MARK: 证据失效

    /// 只有未授权、仓库不可读、来源变化三类才影响证据；暂态故障保留原内容并允许原页重试。
    func reportInvalidEvidence(_ fault: IssueTaskReadFault, from origin: ReadOrigin) {
        switch fault {
        case .unauthorized, .repoUnreadable, .sourceChanged:
            onEvidenceLost?(fault, origin)
        default:
            break
        }
    }
}
