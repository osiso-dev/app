import Foundation

/// 本地缓存 —— 镜像文件、下载进度、目录副本、历史记录。
///
/// 位置:`~/.local/cache/osiso/`
///   image/      已经下载好的镜像(文件名就是源上的文件名)
///   state/      下载断点信息(哪些字节段已经下好了)
///   catalog.json  镜像目录的本地副本(断网时用)
///   history.json  烧录历史
///
/// 想换个位置就设 `OSISO_HOME` 环境变量。
enum Cache {

    /// 缓存根目录。
    static var root: URL {
        if let env = ProcessInfo.processInfo.environment["OSISO_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/cache/osiso")
    }

    /// 镜像文件目录。
    static var imageDir: URL { root.appendingPathComponent("image") }

    /// 下载断点信息目录。
    static var stateDir: URL { root.appendingPathComponent("state") }

    static var catalogURL: URL { root.appendingPathComponent("catalog.json") }
    static var historyURL: URL { root.appendingPathComponent("history.json") }

    // MARK: 建目录

    @discardableResult
    static func prepare() -> Bool {
        let fm = FileManager.default
        for d in [root, imageDir, stateDir] {
            if !fm.fileExists(atPath: d.path) {
                do {
                    try fm.createDirectory(at: d, withIntermediateDirectories: true)
                } catch {
                    return false
                }
            }
        }
        return true
    }

    // MARK: 镜像文件

    /// 缓存里已经有的镜像文件(同名同大小才算数)。
    static func cachedURL(named: String) -> URL? {
        let u = imageDir.appendingPathComponent(named)
        guard let size = fileSize(u), size > 0 else { return nil }
        return u
    }

    /// 缓存里所有镜像。
    static func listCached() -> [CachedImage] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: imageDir.path) else { return [] }
        var out: [CachedImage] = []
        for name in names.sorted() {
            guard !name.hasPrefix(".") else { continue }
            let u = imageDir.appendingPathComponent(name)
            guard let size = fileSize(u), size > 0 else { continue }
            let date = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate]) as? Date
            out.append(CachedImage(url: u, name: name, size: size, date: date))
        }
        return out
    }

    /// 已经下载过的文件名集合 —— 镜像库用它打「已下载」标记。
    static func cachedNames() -> Set<String> {
        Set(listCached().map { $0.name })
    }

    /// 缓存目录占了多少。
    static func usage() -> UInt64 {
        listCached().reduce(0) { $0 + $1.size }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func fileSize(_ url: URL) -> UInt64? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = a[.size] as? NSNumber else { return nil }
        return n.uint64Value
    }

    // MARK: 目录副本

    static func saveCatalog(_ data: Data) {
        guard prepare() else { return }
        try? data.write(to: catalogURL, options: .atomic)
    }

    static func loadCatalog() -> Data? {
        try? Data(contentsOf: catalogURL)
    }

    static func catalogModified() -> Date? {
        let a = try? FileManager.default.attributesOfItem(atPath: catalogURL.path)
        return a?[.modificationDate] as? Date
    }

    // MARK: 校验记录

    /// 校验过的文件记一笔 —— 下次不用再算一遍 6 GB 的 sha256。
    struct VerificationRecord: Codable {
        var fileName: String
        var sha256: String
        var size: UInt64
        var date: Date
    }

    private static func verificationURL(sha256: String) -> URL {
        stateDir.appendingPathComponent("verified-\(sha256).json")
    }

    static func verificationRecord(fileName: String, sha256: String, size: UInt64) -> VerificationRecord? {
        guard let data = try? Data(contentsOf: verificationURL(sha256: sha256)),
              let rec = try? JSONDecoder().decode(VerificationRecord.self, from: data),
              rec.fileName == fileName, rec.size == size else { return nil }
        return rec
    }

    static func saveVerificationRecord(fileName: String, sha256: String, size: UInt64) {
        guard prepare() else { return }
        let rec = VerificationRecord(fileName: fileName, sha256: sha256, size: size, date: Date())
        guard let data = try? JSONEncoder().encode(rec) else { return }
        try? data.write(to: verificationURL(sha256: sha256), options: .atomic)
    }

    // MARK: 历史记录

    static func loadHistory() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        let f = JSONDecoder()
        f.dateDecodingStrategy = .iso8601
        return (try? f.decode([HistoryEntry].self, from: data)) ?? []
    }

    static func saveHistory(_ entries: [HistoryEntry]) {
        guard prepare() else { return }
        let f = JSONEncoder()
        f.dateEncodingStrategy = .iso8601
        f.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? f.encode(entries) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }
}

/// 缓存里的一个镜像文件。
struct CachedImage: Identifiable, Hashable, Equatable {
    let url: URL
    let name: String
    let size: UInt64
    let date: Date?

    var id: String { url.path }
}

/// 一次烧录的记录。
struct HistoryEntry: Codable, Identifiable, Hashable, Equatable {
    var id = UUID()
    var date: Date
    /// 镜像文件名。
    var image: String
    var imageSize: UInt64
    var sha256: String?
    /// 目标设备。
    var device: String
    var deviceModel: String
    var deviceSize: UInt64
    /// 成功还是失败。
    var ok: Bool
    var note: String?
}
