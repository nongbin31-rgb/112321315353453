import Foundation
import QuartzCore

/// 条漫滚动静默等待器（保证唤醒、超时与 Task 取消绝不重复 resume）
private final class ScrollCalmWaiter: @unchecked Sendable {
    private enum State {
        case pending
        case registered(CheckedContinuation<Void, Never>)
        case resolved
    }

    private let lock = NSLock()
    private var state: State = .pending

    func attach(_ continuation: CheckedContinuation<Void, Never>) {
        var shouldResumeImmediately = false
        lock.lock()
        switch state {
        case .pending:
            state = .registered(continuation)
        case .resolved:
            shouldResumeImmediately = true
        case .registered:
            break
        }
        lock.unlock()

        if shouldResumeImmediately {
            continuation.resume()
        }
    }

    func resolve() {
        var contToResume: CheckedContinuation<Void, Never>?
        lock.lock()
        switch state {
        case .pending:
            state = .resolved
        case .registered(let cont):
            state = .resolved
            contToResume = cont
        case .resolved:
            break
        }
        lock.unlock()

        contToResume?.resume()
    }
}

/// 全局条漫滚动活动门控器（纯线程安全原子状态，零 ObservableObject 广播开销）：
/// 1. 让后台超分计算在条漫高速滑动/拖动期间主动插入 5~7ms 微节流，把 Metal / ANE 与统一内存带宽让给 120Hz 滚动帧；
/// 2. 让已算完的 2x/4x 巨幅超清图等待滚动停稳的静止帧再静默替换，消除滚动途中大纹理上屏引发的掉帧顿挫；
/// 3. 避免手指高速掠过的中间页无意义抢占超分互斥锁，把算力集中给最终停下来阅读的页面。
public final class ReaderScrollActivityGate: @unchecked Sendable {
    public static let shared = ReaderScrollActivityGate()

    /// 停止位移后需持续静默的时间窗口（145ms 确认停稳，避免刚松手惯性或微小回弹撞帧）
    private let calmCooldownSeconds: CFTimeInterval = 0.145
    /// 惯性滑行判定阈值（点/秒）：低于此极慢速时已接近停稳阅读，无需阻断替换超清图
    private let fastDecelerationThresholdPtPerSec: CGFloat = 150.0

    private let lock = NSLock()
    private let calmCheckQueue = DispatchQueue(
        label: "com.selfsigned.kedaonlinereader.scrollgate.calm",
        qos: .utility
    )

    private var lastMotionTime: CFTimeInterval = 0
    private var isDraggingOrTracking: Bool = false
    private var lastVelocityPtPerSec: CGFloat = 0
    private var activeMotionFlag: Bool = false
    private var motionGeneration: UInt64 = 0
    private var waiters: [UUID: ScrollCalmWaiter] = [:]
    private var pendingCalmWorkItem: DispatchWorkItem?

    private init() {}

    /// 当前是否正处于用户拖动或高速惯性滑行状态（O(1) 微秒级查询）
    public var isActivelyScrolling: Bool {
        lock.lock()
        let active = computeIsActivelyScrollingLocked(now: CACurrentMediaTime())
        lock.unlock()
        return active
    }

    /// 由底层 UIScrollView KVO 采样路径汇报位移与拖曳/减速状态
    public func reportScrollActivity(
        isTrackingOrDragging: Bool,
        isDecelerating: Bool,
        velocityPtPerSec: CGFloat
    ) {
        let now = CACurrentMediaTime()
        let absVel = abs(velocityPtPerSec)
        let shouldConsiderActive = isTrackingOrDragging || (isDecelerating && absVel >= fastDecelerationThresholdPtPerSec)

        var waitersToWake: [ScrollCalmWaiter] = []
        var workToSchedule: DispatchWorkItem?
        var oldWorkToCancel: DispatchWorkItem?

        lock.lock()
        isDraggingOrTracking = isTrackingOrDragging
        lastVelocityPtPerSec = absVel

        if shouldConsiderActive {
            lastMotionTime = now
            activeMotionFlag = true
            motionGeneration &+= 1
            let capturedGen = motionGeneration

            oldWorkToCancel = pendingCalmWorkItem
            let work = DispatchWorkItem { [weak self] in
                self?.evaluateCalmTransition(expectedGeneration: capturedGen)
            }
            pendingCalmWorkItem = work
            workToSchedule = work
        } else if activeMotionFlag {
            // 已减速至阈值以下，立即重估一次是否已静默
            if now - lastMotionTime >= calmCooldownSeconds {
                activeMotionFlag = false
                waitersToWake = Array(waiters.values)
                waiters.removeAll()
                oldWorkToCancel = pendingCalmWorkItem
                pendingCalmWorkItem = nil
            }
        }
        lock.unlock()

        oldWorkToCancel?.cancel()
        if let workToSchedule {
            calmCheckQueue.asyncAfter(deadline: .now() + calmCooldownSeconds + 0.015, execute: workToSchedule)
        }
        for waiter in waitersToWake {
            waiter.resolve()
        }
    }

    /// 退出阅读器、切话或关闭条漫模式时清空门控并立刻释放所有挂起任务
    public func reset() {
        var waitersToWake: [ScrollCalmWaiter] = []
        var workToCancel: DispatchWorkItem?

        lock.lock()
        isDraggingOrTracking = false
        lastVelocityPtPerSec = 0
        lastMotionTime = 0
        activeMotionFlag = false
        motionGeneration &+= 1
        workToCancel = pendingCalmWorkItem
        pendingCalmWorkItem = nil
        waitersToWake = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()

        workToCancel?.cancel()
        for waiter in waitersToWake {
            waiter.resolve()
        }
    }

    /// 供同步串行推理线程（Waifu2x / Anime4K CoreML）使用：仅在滚动期间插入短暂让步，静止时 0 延迟
    public func paceBlockingIfScrolling(milliseconds: UInt32 = 6) {
        guard milliseconds > 0, isActivelyScrolling else { return }
        usleep(milliseconds * 1000)
    }

    /// 供异步 Metal 管线（Anime4K Metal）使用：仅在滚动期间异步微让步，静止时 0 延迟
    public func paceForScrollingIfNeeded(milliseconds: UInt64 = 7) async {
        guard milliseconds > 0, isActivelyScrolling, !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    /// 异步等待条漫滚动停稳（最多等待 maxWaitNanoseconds，支持 Task.cancel 立即中断退出）
    public func waitUntilCalm(maxWaitNanoseconds: UInt64 = 1_500_000_000) async {
        guard !Task.isCancelled else { return }

        let waiterID = UUID()
        let waiter = ScrollCalmWaiter()
        var registered = false

        lock.lock()
        if computeIsActivelyScrollingLocked(now: CACurrentMediaTime()) {
            waiters[waiterID] = waiter
            registered = true
        }
        lock.unlock()

        guard registered else { return }

        // 兜底超时保护：即使持续不间断拖动超过上限，也不会永久阻断当前页替换高清图
        let timeoutWork = DispatchWorkItem { [weak self] in
            self?.cancelWaiter(id: waiterID, waiter: waiter)
        }
        let delaySec = Double(maxWaitNanoseconds) / 1_000_000_000.0
        calmCheckQueue.asyncAfter(deadline: .now() + delaySec, execute: timeoutWork)

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.attach(continuation)
            }
        } onCancel: {
            timeoutWork.cancel()
            self.cancelWaiter(id: waiterID, waiter: waiter)
        }
        timeoutWork.cancel()
    }

    private func computeIsActivelyScrollingLocked(now: CFTimeInterval) -> Bool {
        guard activeMotionFlag else { return false }
        let elapsed = now - lastMotionTime
        if elapsed >= calmCooldownSeconds {
            activeMotionFlag = false
            return false
        }
        return true
    }

    private func evaluateCalmTransition(expectedGeneration: UInt64) {
        var waitersToWake: [ScrollCalmWaiter] = []
        let now = CACurrentMediaTime()

        lock.lock()
        guard motionGeneration == expectedGeneration else {
            lock.unlock()
            return
        }
        let elapsed = now - lastMotionTime
        if elapsed >= calmCooldownSeconds {
            activeMotionFlag = false
            pendingCalmWorkItem = nil
            waitersToWake = Array(waiters.values)
            waiters.removeAll()
        } else {
            let remaining = max(0.02, calmCooldownSeconds - elapsed + 0.01)
            let work = DispatchWorkItem { [weak self] in
                self?.evaluateCalmTransition(expectedGeneration: expectedGeneration)
            }
            pendingCalmWorkItem = work
            lock.unlock()
            calmCheckQueue.asyncAfter(deadline: .now() + remaining, execute: work)
            return
        }
        lock.unlock()

        for waiter in waitersToWake {
            waiter.resolve()
        }
    }

    private func cancelWaiter(id: UUID, waiter: ScrollCalmWaiter) {
        lock.lock()
        waiters.removeValue(forKey: id)
        lock.unlock()
        waiter.resolve()
    }
}

/// 分块超分进度播报节流器（步进 ≥ 10% 且间隔 ≥ 0.18s，滚动中屏蔽中间跳字，杜绝频繁主线程切换重绘）
public final class UpscaleProgressThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private var lastReportedPercent: Int = -1
    private var lastReportTime: CFTimeInterval = 0

    public init() {}

    public func shouldEmit(percent: Int) -> Bool {
        let clamped = min(max(percent, 0), 100)
        // 滚动过程中暂停刷新小胶囊数字，把主线程 100% 留给滚动合成
        if clamped < 100 && ReaderScrollActivityGate.shared.isActivelyScrolling {
            return false
        }
        let now = CACurrentMediaTime()
        lock.lock()
        defer { lock.unlock() }

        if clamped >= 100 && lastReportedPercent < 100 {
            lastReportedPercent = 100
            lastReportTime = now
            return true
        }
        if lastReportedPercent < 0 {
            lastReportedPercent = clamped
            lastReportTime = now
            return true
        }
        if clamped - lastReportedPercent >= 10 && (now - lastReportTime) >= 0.18 {
            lastReportedPercent = clamped
            lastReportTime = now
            return true
        }
        return false
    }
}
