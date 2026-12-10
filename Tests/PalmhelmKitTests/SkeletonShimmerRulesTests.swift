#if canImport(SwiftUI)
import Testing
@testable import PalmhelmKit

// #296：骨架流光只在「未减弱动态、在前台、未超过 10 秒」时循环。
@Suite struct SkeletonShimmerRulesTests {
    @Test func runsOnlyInForegroundWithinTenSecondsWithoutReduceMotion() {
        #expect(SkeletonShimmerBars.shimmerRuns(reduce: false, foreground: true, expired: false))
        #expect(!SkeletonShimmerBars.shimmerRuns(reduce: true, foreground: true, expired: false))
        #expect(!SkeletonShimmerBars.shimmerRuns(reduce: false, foreground: false, expired: false))
        #expect(!SkeletonShimmerBars.shimmerRuns(reduce: false, foreground: true, expired: true))
    }
}
#endif
