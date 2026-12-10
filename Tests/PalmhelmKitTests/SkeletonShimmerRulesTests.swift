#if canImport(SwiftUI)
import Testing
@testable import PalmhelmKit

// #296：SkeletonBlock 与 SkeletonShimmerBars 共用 ShimmerGate 判定。骨架流光只在「未减弱动态、在前台、未超过 10 秒」时循环。
@Suite struct SkeletonShimmerRulesTests {
    @Test func runsOnlyInForegroundWithinTenSecondsWithoutReduceMotion() {
        #expect(ShimmerGate.shimmerRuns(reduce: false, foreground: true, expired: false))
        #expect(!ShimmerGate.shimmerRuns(reduce: true, foreground: true, expired: false))
        #expect(!ShimmerGate.shimmerRuns(reduce: false, foreground: false, expired: false))
        #expect(!ShimmerGate.shimmerRuns(reduce: false, foreground: true, expired: true))
    }

    @Test func runWindowIsTenSeconds() {
        #expect(ShimmerGate.runSeconds == 10)
    }
}
#endif
