import Foundation

/// 保证 continuation 只被 resume 一次的线程安全开关。
/// HealthKit/Network 回调可能在多线程多次触发,用它替代裸 `var resumed` 标记,
/// 消除 Swift 6 并发模式的捕获可变变量警告。
final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    /// 返回 true 表示本次允许 resume(第一次调用);之后返回 false
    func tryResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}
