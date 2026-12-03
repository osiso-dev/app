import Foundation
import Combine
import Observation
import SwiftUI

/// 用户设置 —— 存 UserDefaults。
@MainActor
@Observable
final class Settings {
    static let shared = Settings()

    /// 并发下载路数:1 / 2 / 4。
    var concurrency: Int {
        didSet { UserDefaults.standard.set(concurrency, forKey: "osiso.concurrency") }
    }

    /// 下载源偏好:中国区 or 全球。
    var region: Region {
        didSet { UserDefaults.standard.set(region.rawValue, forKey: "osiso.region") }
    }

    /// 刻录时要不要先卸载挂载点(默认要)。
    var unmountBeforeWrite: Bool {
        didSet { UserDefaults.standard.set(unmountBeforeWrite, forKey: "osiso.unmount") }
    }

    /// 写完要不要把整段读回来校验(默认要)。
    ///
    /// **这是"写成功了"这句话的唯一依据** —— 只比开头 1 MiB 不算。
    /// 关掉它等于放弃这道保险,界面上会明确说出来。
    var verifyAfterWrite: Bool {
        didSet { UserDefaults.standard.set(verifyAfterWrite, forKey: "osiso.verify") }
    }

    static let concurrencyOptions = [1, 2, 4]

    private init() {
        // 环境变量优先 —— 方便测不同并发数。
        if let e = ProcessInfo.processInfo.environment["OSISO_CONCURRENCY"],
           let n = Int(e), Self.concurrencyOptions.contains(n) {
            concurrency = n
        } else {
            let c = UserDefaults.standard.integer(forKey: "osiso.concurrency")
            concurrency = Self.concurrencyOptions.contains(c) ? c : 4
        }
        if let e = ProcessInfo.processInfo.environment["OSISO_REGION"] {
            region = Region(rawValue: e) ?? .china
        } else {
            let r = UserDefaults.standard.string(forKey: "osiso.region") ?? "china"
            region = Region(rawValue: r) ?? .china
        }
        unmountBeforeWrite = UserDefaults.standard.object(forKey: "osiso.unmount") as? Bool ?? true
        verifyAfterWrite = UserDefaults.standard.object(forKey: "osiso.verify") as? Bool ?? true
    }
}
