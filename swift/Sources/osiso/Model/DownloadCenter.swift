import Foundation
import Combine
import Observation
import SwiftUI

/// 下载总管 —— 界面看的是它,干活的是 `DownloadEngine`。
///
/// 界面上任何地方都能看见"这个镜像正在下" —— 镜像库那行会显示下载中,
/// 「检查镜像」那步会显示进度条,两边看的是同一份状态。
@MainActor
@Observable
final class DownloadCenter {

    /// 一个下载任务的实时状态。
    struct Item: Identifiable, Equatable {
        let id: String
        var job: DownloadJob
        var phase: DPhase = .waiting
        var received: UInt64 = 0
        var total: UInt64 = 0
        var speed: Double = 0
        var error: String?
        var startedAt: Date = Date()
        /// 此刻有几段在同时下 —— 量出来的。
        var active: Int = 0
        /// 见过的最高并发数。
        var peakActive: Int = 0

        var fraction: Double {
            guard total > 0 else { return 0 }
            return min(1, Double(received) / Double(total))
        }
    }

    private(set) var items: [String: Item] = [:]

    private var tasks: [String: Task<Void, Never>] = [:]
    /// 上一次测速的采样点。
    private var samples: [String: (bytes: UInt64, at: Date)] = [:]

    // MARK: 查询

    func item(_ id: String) -> Item? { items[id] }

    func isActive(_ id: String) -> Bool {
        items[id]?.phase.isBusy ?? false
    }

    var anyActive: Bool {
        items.values.contains { $0.phase.isBusy }
    }

    var totalSpeed: Double {
        items.values.filter { $0.phase == .downloading }.reduce(0) { $0 + $1.speed }
    }

    // MARK: 启动

    /// 开始下载。同一个文件已经在下就什么都不做。
    func start(_ job: DownloadJob) {
        if let existing = items[job.id], existing.phase.isBusy { return }

        var item = Item(id: job.id, job: job)
        item.total = job.expectedSize
        item.phase = .waiting
        items[job.id] = item
        samples[job.id] = (0, Date())

        let concurrency = Settings.shared.concurrency
        // 引擎的回调是 @Sendable 的,不能直接抓 self —— 用个弱引用盒子中转。
        let box = WeakBox(self)
        tasks[job.id] = Task {
            do {
                _ = try await DownloadEngine.run(
                    job: job,
                    concurrency: concurrency,
                    progress: { delta, active in
                        Task { @MainActor in box.value?.bump(job.id, delta, active) }
                    },
                    phase: { p in
                        Task { @MainActor in box.value?.setPhase(job.id, p) }
                    },
                    resolved: { total in
                        Task { @MainActor in box.value?.setTotal(job.id, total) }
                    }
                )
            } catch is CancellationError {
                Task { @MainActor in box.value?.setPhase(job.id, .cancelled) }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Task { @MainActor in box.value?.setPhase(job.id, .failed(msg)) }
            }
            Task { @MainActor in self.tasks[job.id] = nil }
        }
    }

    /// 取消。
    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        setPhase(id, .cancelled)
    }

    /// 清掉已经结束的任务记录(界面上的"已完成"标记)。
    func clearFinished() {
        for (id, item) in items where !item.phase.isBusy {
            items.removeValue(forKey: id)
            samples.removeValue(forKey: id)
        }
    }

    /// 塞一条假的下载状态 —— 只给快照/文档用。
    func injectDemo(id: String, received: UInt64, total: UInt64, active: Int, speed: Double) {
        var item = Item(id: id, job: DownloadJob(
            fileName: id, urls: [], expectedSize: total, sha256: nil
        ))
        item.phase = .downloading
        item.received = received
        item.total = total
        item.active = active
        item.peakActive = active
        item.speed = speed
        items[id] = item
    }

    // MARK: 内部

    private func bump(_ id: String, _ delta: UInt64, _ active: Int) {
        guard var item = items[id] else { return }
        item.received += delta
        item.active = active
        item.peakActive = max(item.peakActive, active)

        // 测速:拿这一小段的字节数除以耗时,做一次平滑。
        let now = Date()
        if let s = samples[id] {
            let dt = now.timeIntervalSince(s.at)
            if dt >= 0.25 {
                let instant = Double(delta) / dt
                item.speed = item.speed == 0 ? instant : (item.speed * 0.6 + instant * 0.4)
                samples[id] = (s.bytes + delta, now)
            }
        } else {
            samples[id] = (delta, now)
        }
        items[id] = item
    }

    /// 源上真正的大小 —— 跟目录里记的不一样时要告诉用户。
    private func setTotal(_ id: String, _ total: UInt64) {
        guard var item = items[id] else { return }
        item.total = total
        items[id] = item
    }

    private func setPhase(_ id: String, _ phase: DPhase) {
        guard var item = items[id] else { return }
        item.phase = phase
        if case .failed(let m) = phase { item.error = m }
        if case .downloading = phase {
            if item.total == 0 { item.total = item.job.expectedSize }
            samples[id] = (item.received, Date())
        }
        items[id] = item
    }
}

// MARK: - 弱引用盒子

/// 跨并发边界传一个弱引用 —— `@Sendable` 的回调不能直接抓 `self`。
final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ v: T) { value = v }
}
