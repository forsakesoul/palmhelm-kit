import Foundation

// 派发 sheet 共用的来源代次与预览/候选票据门禁（M1–M3 §2）。三者互相依赖，放在一处。

/// 预览票据：发起时记下代次，降权、换票或连接变化后迟到的结果不再交给视图。
@MainActor
public final class IssueTaskPreviewTicket {
    private var generation = 0

    public init() {}

    /// 执行一次预览；返回 nil 表示发起时不可控，或期间被 invalidate / 不可控，结果应丢弃。
    public func perform<T>(canControl: () -> Bool, _ operation: () async throws -> T) async -> Result<T, Error>? {
        generation += 1
        let mine = generation
        guard canControl() else { return nil }
        let result: Result<T, Error>
        do { result = .success(try await operation()) } catch { result = .failure(error) }
        guard mine == generation, canControl() else { return nil }
        return result
    }

    /// 降权或其他使在途预览失效的变化。
    public func invalidate() { generation += 1 }
}

/// Options 读取的广播排空：读取期间来源广播推进时丢弃这次结果并再读最新代次；
/// 返回的结果只可能对应读取结束时的当前代次。失败不改变已应用的代次。
@MainActor
public final class IssueTaskOptionsLoader {
    public var read: (IssueTaskOptionsQuery) async throws -> IssueTaskOptions = { _ in throw IssueTaskBlocked(reason: "unbound") }
    public var revision: () -> Int = { 0 }

    public init() {}

    /// 读取并排空：返回结果与它所属的来源广播代次。
    /// 过时的一轮即使失败也只丢弃并重读最新代次：失败不能抢先抛出，否则最新代次失去读取机会（A1-002）。
    func fetch(recheck: Bool) async throws -> (options: IssueTaskOptions, revision: Int) {
        var force = recheck   // 只有首轮带 recheck：广播触发的重读不再重查 gh（M1–M3 §2 L3）
        while true {
            let start = revision()
            let result: Result<IssueTaskOptions, Error>
            do {
                result = .success(try await read(IssueTaskOptionsQuery(recheck: force)))
            } catch {
                result = .failure(error)
            }
            force = false
            if IssueTaskSourceRevisionRule.shouldReread(startRevision: start, currentRevision: revision()) {
                continue
            }
            return (try result.get(), start)
        }
    }
}

/// 来源代次与 GitHub 门禁：sheet 只经它读写，测试驱动同一对象。
@MainActor
public final class IssueTaskSourceGate {
    /// 已安装 Options 对应的来源广播代次；nil 表示尚未成功首读，GitHub 门禁关闭。
    public private(set) var appliedRevision: Int?
    public let previewGate: IssueTaskPreviewTicket
    public let targetGate: IssueTaskPreviewTicket
    /// 当前会话的来源广播代次（生产中读取会话）。
    public var revision: () -> Int = { 0 }

    public init() {
        previewGate = IssueTaskPreviewTicket()
        targetGate = IssueTaskPreviewTicket()
    }

    public var optionsCurrent: Bool {
        IssueTaskSourceRevisionRule.optionsCurrent(applied: appliedRevision, current: revision())
    }

    public func didApply(revision applied: Int) {
        appliedRevision = applied
    }

    /// 读取并登记代次：过期结果（stillCurrent 为假）不登记并返回 nil。strict 表示需要严格比较已选来源的代次（P2）。
    public func fetchOptions(_ loader: IssueTaskOptionsLoader, recheck: Bool, stillCurrent: () -> Bool) async throws -> (options: IssueTaskOptions, strict: Bool)? {
        let (next, revision) = try await loader.fetch(recheck: recheck)
        guard stillCurrent() else { return nil }
        let strict = recheck || appliedRevision != revision
        didApply(revision: revision)
        return (next, strict)
    }

    /// 来源广播：同步作废预览与候选，迟到回包不得落地。
    public func sourceListDidChange() {
        previewGate.invalidate()
        targetGate.invalidate()
    }

    /// GitHub 草稿可否预览与确认：代次已应用、有 Issue，基础与定向 Options 都报 gh 可用且仍含该来源。
    public func gitHubReady(base: IssueTaskOptions?, targeted: IssueTaskOptions?, sourceId: String?, hasIssue: Bool) -> Bool {
        guard optionsCurrent, hasIssue, let sourceId, let base else { return false }
        return IssueTaskTargetedGitHubRule.ready(
            baseAvailable: base.github.available, baseSources: base.sources.map(\.sourceId),
            targetedAvailable: targeted?.github.available, targetedSources: (targeted?.sources ?? []).map(\.sourceId),
            sourceId: sourceId)
    }
}
