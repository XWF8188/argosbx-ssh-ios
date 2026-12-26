import UIKit

/// 切后台保活：流式回复 / SSH 执行期间申请系统后台时间，
/// 避免一锁屏或切 App 就被系统挂起导致连接中断。
/// 注意边界：iOS 给的后台时间有限（通常约 30 秒量级，以系统 backgroundTimeRemaining 为准），
/// 长任务仍可能被系统终止；过期回调里必须及时 end，否则 App 会被杀。
final class BackgroundTaskKeeper: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    func begin(name: String) {
        lock.lock()
        let alreadyRunning = taskID != .invalid
        lock.unlock()
        guard !alreadyRunning else { return }
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // 系统给的后台时间用完：立刻结束任务，App 随后会被挂起（不是崩溃）
            self?.end()
        }
        lock.lock()
        taskID = id
        lock.unlock()
    }

    func end() {
        lock.lock()
        let id = taskID
        taskID = .invalid
        lock.unlock()
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    deinit { end() }
}
