import Foundation

/// 显示用的格式化。
enum Fmt {

    /// 1.2 GB —— 给人看的。
    static func size(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(bytes)
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(bytes) B" : String(format: "%.2f %@", v, units[i])
    }

    /// 1.2 GB(6000000000) —— 要精确的时候用。
    static func sizeExact(_ bytes: UInt64) -> String {
        "\(size(bytes)) (\(bytes))"
    }

    /// MB/s
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "— " }
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var v = bytesPerSecond
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return String(format: "%.1f %@", v, units[i])
    }

    /// 1m 23s
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%dh %02dm", h, m) }
        if m > 0 { return String(format: "%dm %02ds", m, s) }
        return "\(s)s"
    }

    /// 2026-12-02 14:03
    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L.lang == "en" ? "en_US" : "zh_Hans_CN")
        // 用模板,别直接写 dateFormat —— 模板会按语言重排字段顺序。
        f.setLocalizedDateFormatFromTemplate("yMMMdHHmm")
        return f.string(from: d)
    }

    /// 2026-12-02
    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L.lang == "en" ? "en_US" : "zh_Hans_CN")
        f.setLocalizedDateFormatFromTemplate("yMMMd")
        return f.string(from: d)
    }

    static func shortSHA(_ s: String) -> String {
        s.count > 16 ? "\(s.prefix(16))…" : s
    }

    /// 从 URL 里取出主机名。
    static func host(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }

    /// 6100338816 / 1024^3 → "6.1 GB"
    static func percent(_ done: UInt64, _ total: UInt64) -> Int {
        guard total > 0 else { return 0 }
        return min(100, Int(Double(done) / Double(total) * 100))
    }
}
