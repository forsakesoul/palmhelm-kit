import Foundation
import Testing
import PalmhelmKit   // 不用 @testable：验证外部模块可以直接访问共享文案

// #160 Kit-B（K4）：外部模块冒烟，证明 IssueSourcesCopy 的公开访问器可用、格式化文案带入参数。
@Suite struct SharedCopyImportTests {
    @Test func externalModuleReachesSharedCopy() {
        #expect(!IssueSourcesCopy.allow.isEmpty)
        #expect(IssueSourcesCopy.addTitle("octo/handoff").contains("octo/handoff"))
        #expect(IssueSourcesCopy.manageToggleFailed("Mac", "x").contains("Mac"))
    }
}
