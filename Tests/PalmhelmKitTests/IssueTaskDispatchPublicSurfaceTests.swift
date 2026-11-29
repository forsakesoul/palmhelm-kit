import XCTest
import PalmhelmKit

// 公开面冒烟：普通 import（不用 @testable）即可使用迁入的派发规则、来源门禁、读取器与预览票据。
final class IssueTaskDispatchPublicSurfaceTests: XCTestCase {
    @MainActor
    func testMigratedRulesAndGateAreReachableFromOutsideTheModule() async throws {
        XCTAssertTrue(IssueTaskCandidateRule.shouldQuery(isGitHub: true, sourceId: "s", pastSourceStep: true, canControl: true))
        XCTAssertTrue(IssueTaskStageFocusRule.shouldMove(requested: 1, current: 1, requestedEpoch: 0, currentEpoch: 0, alive: true))
        let previous = try JSONDecoder().decode(IssueTaskSource.self, from: Data(#"{"sourceId":"0123456789abcdef","repo":"octo/a","generation":"7"}"#.utf8))
        XCTAssertTrue(IssueTaskSourceRevisionRule.selectedSourceStillSame(sourceId: "0123456789abcdef", previous: previous, fresh: [previous]))

        // 读取器与门禁：外部模块可构造、读取并登记代次。
        let options = try JSONDecoder().decode(IssueTaskOptions.self, from: Data(
            #"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[{"sourceId":"0123456789abcdef","repo":"octo/a"}],"targets":[],"maxPromptUnits":8000}"#.utf8))
        let loader = IssueTaskOptionsLoader()
        loader.read = { _ in options }
        let gate = IssueTaskSourceGate()
        XCTAssertNil(gate.appliedRevision)
        XCTAssertFalse(gate.optionsCurrent, "未读取：门禁关闭")
        let fetched = try await gate.fetchOptions(loader, recheck: false, stillCurrent: { true })
        XCTAssertNotNil(fetched)
        XCTAssertTrue(gate.optionsCurrent, "读取后代次已登记")

        // 预览票据：外部模块可执行并作废。
        let ticket = IssueTaskPreviewTicket()
        let result = await ticket.perform(canControl: { true }) { 42 }
        XCTAssertEqual(try XCTUnwrap(result).get(), 42)
        ticket.invalidate()
    }
}
