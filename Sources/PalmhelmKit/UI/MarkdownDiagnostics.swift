import Foundation

/// Markdown 准备成本的取证计数：只记次数与耗时，不记任何正文。
/// 计数挂在 TaskLocal 收集器上，只有 `collecting` 作用域内（含其中创建的子任务）的解析才被记录：
/// 并行跑的其他用例、视图渲染、别的任务的解析不会进来，也没有全局开关和全局计数可被互相改写（#36）。
enum MarkdownDiagnostics {
    struct Snapshot: Equatable {
        var blockParses = 0
        var inlineParses = 0
        var nanos: UInt64 = 0
    }

    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var counts = Snapshot()
        func snapshot() -> Snapshot { lock.lock(); defer { lock.unlock() }; return counts }
        fileprivate func add(block: Bool, nanos: UInt64) {
            lock.lock()
            if block { counts.blockParses += 1 } else { counts.inlineParses += 1 }
            counts.nanos &+= nanos
            lock.unlock()
        }
    }

    @TaskLocal static var collector: Collector?

    /// 在作用域内计数；作用域结束后不留任何全局状态。
    static func collecting<T>(_ body: (Collector) throws -> T) rethrows -> T {
        let c = Collector()
        return try $collector.withValue(c) { try body(c) }
    }

    /// 计一次块解析 / 行内解析并累计耗时；没有收集器时只是一次 TaskLocal 读取（相对一次 Markdown 解析可忽略）。
    @inline(__always) static func measure<T>(block: Bool, _ work: () -> T) -> T {
        guard let c = collector else { return work() }
        let start = DispatchTime.now().uptimeNanoseconds
        let value = work()
        c.add(block: block, nanos: DispatchTime.now().uptimeNanoseconds &- start)
        return value
    }
}
