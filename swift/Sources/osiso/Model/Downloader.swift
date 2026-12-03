import Foundation
import CryptoKit

// MARK: - 任务

/// 一个下载任务。
struct DownloadJob: Identifiable, Sendable, Equatable {
    /// 稳定标识 —— 用文件名,同一个文件同时只允许一个任务。
    let id: String
    /// 缓存里的文件名(也是源上的文件名)。
    let fileName: String
    /// 按优先级排好的下载地址 —— 前一个挂了自动换下一个。
    let urls: [URL]
    /// 目录里记的体积。
    let expectedSize: UInt64
    /// 期望的 sha256;有就下完校验。
    let sha256: String?

    init(id: String? = nil, fileName: String, urls: [URL], expectedSize: UInt64, sha256: String?) {
        self.id = id ?? fileName
        self.fileName = fileName
        self.urls = urls
        self.expectedSize = expectedSize
        self.sha256 = sha256
    }
}

/// 下载处在哪个阶段。
enum DPhase: Equatable {
    case waiting
    case resolving
    case downloading
    case verifying
    case done
    case cancelled
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .waiting, .resolving, .downloading, .verifying: return true
        default: return false
        }
    }
}

/// 下载出错了。
enum DownloadError: LocalizedError, Equatable {
    case noSource
    case badResponse(Int)
    case rangeUnsupported
    case shortRead
    case checksumMismatch(expected: String, got: String)
    case cacheDir
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noSource: return L.t("det.noSource")
        case .badResponse(let c): return "服务器回了 HTTP \(c)"
        case .rangeUnsupported: return "服务器不支持分段下载"
        case .shortRead: return "数据不完整"
        case .checksumMismatch(let e, _): return "校验不通过(期望 \(Fmt.shortSHA(e)))"
        case .cacheDir: return L.t("err.cacheDir", Cache.root.path)
        case .cancelled: return L.t("err.cancel")
        }
    }
}

// MARK: - 引擎

/// 分段并发下载引擎。
///
/// 做的事:
///   1. 探测源 —— 拿到总大小,顺便看它支不支持 `Range`;
///   2. 把文件切成 N 段(默认 4),**同时**下;
///   3. 每段写进同一个文件的自己的区间 —— 各写各的,不打架;
///   4. 中途断了能续(记在 `state/` 里);
///   5. 下完算 sha256 对一下,对不上就报错(宁可不烧也别烧坏的)。
enum DownloadEngine {

    /// 一段字节区间(闭区间)。
    struct Segment: Codable, Equatable {
        var start: UInt64
        var end: UInt64
        var length: UInt64 { end - start + 1 }
    }

    /// 断点信息。
    struct ResumeState: Codable {
        var total: UInt64
        var fileName: String
        var ranges: [Segment]
    }

    struct SourceInfo {
        let url: URL
        let total: UInt64
        let supportsRanges: Bool
    }

    // MARK: 主流程

    /// 下完返回最终文件路径。
    static func run(
        job: DownloadJob,
        concurrency: Int,
        progress: @escaping @Sendable (UInt64, Int) -> Void,
        phase: @escaping @Sendable (DPhase) -> Void,
        resolved: @escaping @Sendable (UInt64) -> Void = { _ in }
    ) async throws -> URL {

        guard Cache.prepare() else { throw DownloadError.cacheDir }
        guard !job.urls.isEmpty else { throw DownloadError.noSource }

        let dest = Cache.imageDir.appendingPathComponent(job.fileName)
        let part = Cache.imageDir.appendingPathComponent(job.fileName + ".part")
        let stateURL = Cache.stateDir.appendingPathComponent("\(job.id).json")

        phase(.resolving)

        // ---- 1. 探测源 ----
        var info: SourceInfo? = nil
        for url in job.urls {
            try Task.checkCancellation()
            if let got = await probe(url) {
                info = got
                break
            }
        }
        guard let src = info else { throw DownloadError.noSource }

        // 目录记的体积和源上的不一致 —— 以源为准,并告诉界面。
        let total = src.total > 0 ? src.total : job.expectedSize
        guard total > 0 else { throw DownloadError.noSource }
        resolved(total)

        // ---- 2. 准备 .part 文件(先按最终大小开好) ----
        let fm = FileManager.default
        if !fm.fileExists(atPath: part.path) {
            fm.createFile(atPath: part.path, contents: nil)
        }
        if (Cache.fileSize(part) ?? 0) != total {
            let fh = try FileHandle(forUpdating: part)
            try fh.truncate(atOffset: total)
            try fh.close()
        }

        // ---- 3. 读断点 ----
        var done: [Segment] = []
        if let data = try? Data(contentsOf: stateURL),
           let st = try? JSONDecoder().decode(ResumeState.self, from: data),
           st.total == total, st.fileName == job.fileName {
            done = st.ranges
        }

        // ---- 4. 切段 ----
        var pending: [Segment] = []
        if src.supportsRanges && concurrency > 1 {
            let n = UInt64(concurrency)
            let chunk = total / n
            var s: UInt64 = 0
            for i in 0..<n {
                let e = (i == n - 1) ? (total - 1) : (s + chunk - 1)
                pending.append(Segment(start: s, end: e))
                s = e + 1
            }
            // 已经下好的段剔掉
            pending = pending.filter { seg in
                !done.contains { d in d.start <= seg.start && d.end >= seg.end }
            }
        } else {
            pending = [Segment(start: 0, end: total - 1)]
        }

        if pending.isEmpty {
            // 全部下过了 —— 直接去校验
            return try await finalize(job: job, part: part, dest: dest, total: total, phase: phase)
        }

        phase(.downloading)

        // ---- 5. 并发下 ----
        //  `active` 记着此刻有几段在同时下 —— 界面上那个"N 路并发"是**量出来的**,
        //  不是照着设置念的。
        let live = LiveCount()
        do {
            try await withThrowingTaskGroup(of: Segment.self) { group in
                var running = 0
                for seg in pending {
                    if running >= concurrency {
                        _ = try await group.next()
                        running -= 1
                    }
                    group.addTask {
                        live.enter()
                        defer { live.leave() }
                        try await fetchSegment(
                            urls: job.urls,
                            segment: seg,
                            partURL: part,
                            progress: { delta in
                                progress(delta, live.count)
                            }
                        )
                        return seg
                    }
                    running += 1
                }
                while let seg = try await group.next() {
                    done.append(seg)
                    save(stateURL, total: total, name: job.fileName, ranges: done)
                }
            }
        } catch {
            save(stateURL, total: total, name: job.fileName, ranges: done)
            throw error
        }

        // ---- 6. 校验 + 收尾 ----
        return try await finalize(job: job, part: part, dest: dest, total: total, phase: phase)
    }

    // MARK: 收尾

    private static func finalize(
        job: DownloadJob, part: URL, dest: URL, total: UInt64,
        phase: @escaping @Sendable (DPhase) -> Void
    ) async throws -> URL {

        if let expect = job.sha256, !expect.isEmpty {
            phase(.verifying)
            let got = try sha256(of: part)
            guard got.lowercased() == expect.lowercased() else {
                try? FileManager.default.removeItem(at: part)
                throw DownloadError.checksumMismatch(expected: expect, got: got)
            }
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
        try fm.moveItem(at: part, to: dest)
        try? fm.removeItem(at: Cache.stateDir.appendingPathComponent("\(job.id).json"))
        phase(.done)
        return dest
    }

    // MARK: 单段

    private static func fetchSegment(
        urls: [URL],
        segment: Segment,
        partURL: URL,
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws {
        var last: Error = DownloadError.badResponse(0)
        for url in urls {
            var attempt = 0
            while attempt < 3 {
                try Task.checkCancellation()
                do {
                    try await fetchSegmentOnce(url: url, segment: segment,
                                              partURL: partURL, progress: progress)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch let e as DownloadError where e == .rangeUnsupported {
                    // 这个源不支持分段 —— 换下一个源也没用,直接抛
                    throw e
                } catch {
                    last = error
                    attempt += 1
                    if attempt < 3 {
                        try await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
                    }
                }
            }
        }
        throw last
    }

    private static func fetchSegmentOnce(
        url: URL, segment: Segment, partURL: URL,
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws {

        var req = URLRequest(url: url)
        req.setValue("bytes=\(segment.start)-\(segment.end)", forHTTPHeaderField: "Range")
        req.timeoutInterval = 60
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw DownloadError.badResponse(0) }
        if http.statusCode == 200 {
            // 服务器无视了 Range —— 整份下来了,不能这么写
            throw DownloadError.rangeUnsupported
        }
        guard http.statusCode == 206 else { throw DownloadError.badResponse(http.statusCode) }

        let fh = try FileHandle(forUpdating: partURL)
        defer { try? fh.close() }
        try fh.seek(toOffset: segment.start)

        // 用 `[UInt8]` 攒,不用 `Data` —— `Data.append(byte)` 一个字节一次调用,
        // 慢链路上光这一层就够把速度拖下一半。
        var buf = [UInt8]()
        buf.reserveCapacity(1 << 20)
        var got: UInt64 = 0

        for try await byte in bytes {
            buf.append(byte)
            if buf.count >= (1 << 20) {
                try fh.write(contentsOf: Data(buf))
                got += UInt64(buf.count)
                progress(UInt64(buf.count))
                buf.removeAll(keepingCapacity: true)
            }
        }
        if !buf.isEmpty {
            try fh.write(contentsOf: Data(buf))
            got += UInt64(buf.count)
            progress(UInt64(buf.count))
        }
        guard got == segment.length else { throw DownloadError.shortRead }
    }

    // MARK: 探测

    /// 问服务器要 1 个字节 —— 顺便看它支不支持 Range、总共多大。
    static func probe(_ url: URL) async -> SourceInfo? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = RangeProbe()
                var req = URLRequest(url: url)
                req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                req.timeoutInterval = 25
                req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 25
                let sess = URLSession(configuration: cfg, delegate: p, delegateQueue: nil)
                p.task = sess.dataTask(with: req)
                p.task?.resume()
                _ = p.sem.wait(timeout: .now() + 30)
                p.task?.cancel()
                sess.invalidateAndCancel()
                cont.resume(returning: p.info)
            }
        }
    }

    // MARK: 校验

    /// 算文件的 sha256 —— 6 GB 也是流着算的,不会把内存撑爆。
    static func sha256(of url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            let chunk = try fh.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 断点

    private static func save(_ url: URL, total: UInt64, name: String, ranges: [Segment]) {
        let st = ResumeState(total: total, fileName: name, ranges: ranges.sorted { $0.start < $1.start })
        guard let data = try? JSONEncoder().encode(st) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - 计数器

/// 线程安全的字节计数器。
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func add(_ n: UInt64) {
        lock.lock(); value += n; lock.unlock()
    }

    var total: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

/// 现在有几段在同时下。
final class LiveCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private var peak = 0

    func enter() {
        lock.lock(); n += 1; peak = max(peak, n); lock.unlock()
    }

    func leave() {
        lock.lock(); n -= 1; lock.unlock()
    }

    /// 此刻的并发数。
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return n
    }

    /// 见过的最高并发数。
    var maxCount: Int {
        lock.lock(); defer { lock.unlock() }
        return peak
    }
}

// MARK: - 探测用的 delegate

/// 只关心响应头,拿到就掐掉正文 —— 免得服务器无视 Range 时把 6 GB 拉下来。
final class RangeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let sem = DispatchSemaphore(value: 0)
    var task: URLSessionDataTask?
    private(set) var info: DownloadEngine.SourceInfo?

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        defer { sem.signal() }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        var total: UInt64 = 0
        var ranges = false
        if http.statusCode == 206 {
            ranges = true
            // Content-Range: bytes 0-0/12345
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/") {
                total = UInt64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        } else if http.statusCode == 200 {
            ranges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased() == "bytes"
            total = http.expectedContentLength > 0 ? UInt64(http.expectedContentLength) : 0
        }
        if let url = http.url {
            info = DownloadEngine.SourceInfo(url: url, total: total, supportsRanges: ranges)
        }
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        sem.signal()
    }
}
