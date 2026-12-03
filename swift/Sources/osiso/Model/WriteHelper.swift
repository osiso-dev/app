import Foundation
import Darwin

/// 提权写盘。
///
/// **为什么需要提权**:`/dev/diskN` 是 `root:operator` 0640 ——
/// 普通用户打开就是 `EACCES`(实测过)。系统自带的 `diskutil` 有
/// diskarbitrationd 在后面撑腰,我们没有,所以只能自己向系统要一次管理员授权。
///
/// **怎么做**:没签名的应用拿不到 `SMJobBless` 的特权助手(那要签名 + 用户到
/// 「系统设置」里批准),唯一走得通的路是 `osascript` 的
/// `do shell script "…" with administrator privileges` ——
/// 系统弹标准的管理员授权框,用户输完密码,命令以 root 跑。
///
/// **安全上的取舍**:提权的是**我们自己这个二进制**的一个子命令
/// (`--write-helper`),它只做一件事:把镜像写进指定的设备。
///
///   * 界面上的所有判定(这个盘能不能烧)都在提权**之前**做完;
///   * 提权之后 helper **自己再查一遍** —— 不信任界面的结论;
///   * helper 拿到的参数是明文的路径,写在临时目录里的脚本里,跑完就删。
enum WriteHelper {

    /// 一次要烧的活儿 —— 一个镜像、一块盘。
    struct Job {
        var image: String
        var device: String
        /// 给界面看的一行字 —— 进度条上要说得清现在在烧哪个。
        var label: String = ""
    }

    /// 进度。
    struct Progress: Equatable {
        var phase: WritePhase
        var written: UInt64
        var total: UInt64
        /// 第几个活儿(从 0 开始)。批量烧的时候要知道在烧哪一个。
        var jobIndex: Int = 0
        var jobCount: Int = 1
        var label: String = ""
    }

    /// 一次写盘的结果。
    struct Result {
        var ok: Bool
        var phase: WritePhase
        var written: UInt64 = 0
        var total: UInt64 = 0
        /// 错误码 —— 父进程拿它去查本地的文案(别用 helper 的语言)。
        var code: String = ""
        /// 补充说明(数字之类)。
        var detail: String = ""
        /// 用户中途喊停。
        var cancelled: Bool = false
        /// **校验真的跑了没有** —— 决定最后能不能说"成功"。
        var verified: Bool = false
        /// 批量时:有几个成了,几个挂了。
        var succeeded: Int = 0
        var failed: Int = 0
    }

    /// 喊停的把手 —— 父进程拿着它,用户按取消就调 `call()`。
    ///
    /// helper 在另一个进程里,没法直接打断它 ——
    /// 所以用一个**信号文件**:喊停时建好这个文件,helper 每写一块就看一眼。
    final class Cancel {
        private let lock = NSLock()
        private var flag = false
        private let file: String?

        init(file: String?) {
            self.file = file
        }

        var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return flag
        }

        /// 喊停。
        func call() {
            lock.lock()
            flag = true
            lock.unlock()
            if let file {
                FileManager.default.createFile(atPath: file, contents: Data())
            }
        }
    }

    /// 父进程这边:提权、盯着进度、等结果。
    ///
    /// 已经在 root 下跑(比如 `sudo osiso`)就直接写,不折腾提权。
    ///
    /// - Returns: 喊停的把手 —— 拿到之后随时能喊停。
    @discardableResult
    static func run(
        jobs: [Job],
        verify: Bool = true,
        progress: @escaping (Progress) -> Void,
        completion: @escaping (Result) -> Void
    ) -> Cancel {
        guard !jobs.isEmpty else {
            completion(Result(ok: false, phase: .failed, code: "needDevice"))
            return Cancel(file: nil)
        }

        // 临时目录:信号文件、进度文件、结果文件、活儿清单、跑 helper 的脚本都在这儿。
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("osiso-write-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 目录只有自己能进。
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        } catch {
            completion(Result(ok: false, phase: .failed, code: "helperSetupFailed"))
            return Cancel(file: nil)
        }

        let cancelPath = dir.appendingPathComponent("cancel").path
        let token = Cancel(file: cancelPath)

        if getuid() == 0 {
            DispatchQueue.global(qos: .userInitiated).async {
                var written: UInt64 = 0
                var total: UInt64 = 0
                var ok = true
                var code = ""
                var detail = ""
                var cancelled = false
                var succeeded = 0
                var failed = 0

                for (index, job) in jobs.enumerated() {
                    do {
                        try Disk.write(
                            image: URL(fileURLWithPath: job.image),
                            device: job.device,
                            verify: verify,
                            shouldCancel: { token.isCancelled }
                        ) { phase, w, t in
                            written = w; total = t
                            progress(Progress(phase: phase, written: w, total: t,
                                              jobIndex: index, jobCount: jobs.count,
                                              label: job.label))
                        }
                        succeeded += 1
                    } catch let e as DiskError {
                        ok = false
                        code = e.code
                        detail = e.detail
                        cancelled = e.code == "cancel"
                        failed += 1
                        if cancelled { break }
                    } catch {
                        ok = false
                        code = "writeFailed"
                        detail = error.localizedDescription
                        failed += 1
                    }
                }

                completion(Result(ok: ok, phase: ok ? .done : .failed,
                                  written: written, total: total,
                                  code: code, detail: detail, cancelled: cancelled,
                                  verified: verify && ok,
                                  succeeded: succeeded, failed: failed))
            }
            return token
        }

        runElevated(dir: dir, cancelPath: cancelPath, jobs: jobs, verify: verify,
                    progress: progress, completion: completion)
        return token
    }

    /// 只烧一个 —— 直出那一条路用。
    @discardableResult
    static func run(
        image: URL,
        device: String,
        verify: Bool = true,
        progress: @escaping (WritePhase, UInt64, UInt64) -> Void,
        completion: @escaping (Result) -> Void
    ) -> Cancel {
        run(jobs: [Job(image: image.path, device: device,
                       label: "\(image.lastPathComponent) → \(device)")],
            verify: verify,
            progress: { p in progress(p.phase, p.written, p.total) },
            completion: completion)
    }

    // MARK: 提权

    private static func runElevated(
        dir: URL,
        cancelPath: String,
        jobs: [Job],
        verify: Bool,
        progress: @escaping (Progress) -> Void,
        completion: @escaping (Result) -> Void
    ) {
        let progressPath = dir.appendingPathComponent("progress.json").path
        let resultPath = dir.appendingPathComponent("result.json").path
        // 文件先建好 —— 属主是我们。root 只是往里写,写完我们照样读得到。
        FileManager.default.createFile(atPath: progressPath, contents: Data())
        FileManager.default.createFile(atPath: resultPath, contents: Data())
        for p in [progressPath, resultPath] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: p)
        }

        // 活儿清单 —— helper 按它来。一批活儿只提权一次。
        let jobsPath = dir.appendingPathComponent("jobs.json").path
        let jobsJSON = jobs.map { ["image": $0.image, "device": $0.device, "label": $0.label] }
        if let data = try? JSONSerialization.data(withJSONObject: jobsJSON) {
            try? data.write(to: URL(fileURLWithPath: jobsPath))
        }

        guard let exe = Bundle.main.executableURL?.path else {
            completion(Result(ok: false, phase: .failed, code: "helperSetupFailed"))
            return
        }

        let scriptPath = dir.appendingPathComponent("run.sh")
        let script = """
        #!/bin/sh
        OSISO_LANG='\(shellQuote(LangBox.shared.lang))' exec \(shellQuote(exe)) --write-helper \
          --jobs \(shellQuote(jobsPath)) \
          --progress \(shellQuote(progressPath)) \
          --result \(shellQuote(resultPath)) \
          --cancel \(shellQuote(cancelPath)) \
          --verify \(verify ? "1" : "0")
        """
        do {
            try script.write(to: scriptPath, atomically: true, encoding: .utf8)
        } catch {
            completion(Result(ok: false, phase: .failed, code: "helperSetupFailed"))
            return
        }

        // `do shell script` 弹的是系统标准的授权框。
        let command = "/bin/sh " + shellQuote(scriptPath.path)
        let apple = "do shell script \"\(appleEscape(command))\" with administrator privileges"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", apple]
        // osascript 的错误写进文件,不用管道 ——
        // 管道缓冲区满了的话 osascript 会卡住不退出,整个写盘就悬在那。
        let errPath = dir.appendingPathComponent("osascript.err").path
        FileManager.default.createFile(atPath: errPath, contents: Data())
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle(forWritingAtPath: errPath)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try p.run()
            } catch {
                completion(Result(ok: false, phase: .failed, code: "helperSetupFailed"))
                cleanUp(dir)
                return
            }

            // 盯着进度文件 —— helper 在另一个进程里,只能这么传消息。
            var last: Progress?
            while p.isRunning {
                if let now = readProgress(progressPath), now != last {
                    last = now
                    progress(now)
                }
                Thread.sleep(forTimeInterval: 0.12)
            }
            p.waitUntilExit()

            let errText = (try? String(contentsOfFile: errPath, encoding: .utf8)) ?? ""
            let result = readResult(resultPath)

            guard var r = result else {
                // osascript 挂了 —— 多半是用户取消了授权框。
                let cancelled = errText.contains("-128") || errText.contains("User canceled")
                completion(Result(ok: false, phase: .failed,
                                  code: cancelled ? "helperCancelled" : "helperFailed",
                                  detail: cancelled ? "" : errText.trimmingCharacters(in: .whitespacesAndNewlines)))
                cleanUp(dir)
                return
            }

            if r.phase == .done && !r.ok { r.phase = .failed }
            completion(r)
            cleanUp(dir)
        }
    }

    // MARK: 子进程那边

    /// 以 root 跑的那一段 —— 由 `main.swift` 的 `--write-helper` 分支调用。
    ///
    /// **只做一件事**:把镜像写进指定的设备。一批活儿按清单来。
    /// 退出码 0 = 全成了。
    @discardableResult
    static func runHelper(
        jobsPath: String,
        progressPath: String,
        resultPath: String,
        cancelPath: String,
        verify: Bool
    ) -> Int32 {
        // 父进程建好这个文件就是喊停。
        let shouldCancel = { FileManager.default.fileExists(atPath: cancelPath) }

        var jobs: [Job] = []
        if let data = FileManager.default.contents(atPath: jobsPath),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] {
            jobs = raw.compactMap { dict in
                guard let image = dict["image"], let device = dict["device"] else { return nil }
                return Job(image: image, device: device, label: dict["label"] ?? "")
            }
        }
        guard !jobs.isEmpty else {
            writeJSON(["ok": false, "phase": WritePhase.failed.rawValue, "code": "needDevice",
                       "written": 0, "total": 0, "detail": "", "cancelled": false,
                       "verified": false, "succeeded": 0, "failed": 0], to: resultPath)
            return 1
        }

        var written: UInt64 = 0
        var total: UInt64 = 0
        var ok = true
        var code = ""
        var detail = ""
        var cancelled = false
        var succeeded = 0
        var failed = 0

        for (index, job) in jobs.enumerated() {
            do {
                try Disk.write(
                    image: URL(fileURLWithPath: job.image),
                    device: job.device,
                    verify: verify,
                    shouldCancel: shouldCancel
                ) { phase, w, t in
                    written = w; total = t
                    writeJSON([
                        "phase": phase.rawValue, "written": w, "total": t,
                        "job": index, "jobs": jobs.count, "label": job.label,
                    ], to: progressPath)
                }
                succeeded += 1
            } catch let e as DiskError {
                ok = false
                code = e.code
                detail = e.detail
                cancelled = e.code == "cancel"
                failed += 1
                if cancelled { break }
            } catch {
                ok = false
                code = "writeFailed"
                detail = error.localizedDescription
                failed += 1
            }
        }

        writeJSON([
            "ok": ok, "phase": (ok ? WritePhase.done : WritePhase.failed).rawValue,
            "written": written, "total": total, "code": code, "detail": detail,
            "cancelled": cancelled, "verified": verify && ok,
            "succeeded": succeeded, "failed": failed,
        ], to: resultPath)
        return ok ? 0 : 1
    }

    // MARK: 文件

    /// 写 JSON —— 先写临时文件再改名,读的人不会读到写了一半的。
    private static func writeJSON(_ obj: [String: Any], to path: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let tmp = path + ".tmp"
        try? data.write(to: URL(fileURLWithPath: tmp))
        rename(tmp, path)
    }

    private static func readProgress(_ path: String) -> Progress? {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["phase"] as? String,
              let phase = WritePhase(rawValue: raw)
        else { return nil }
        return Progress(
            phase: phase,
            written: (obj["written"] as? NSNumber)?.uint64Value ?? 0,
            total: (obj["total"] as? NSNumber)?.uint64Value ?? 0,
            jobIndex: (obj["job"] as? NSNumber)?.intValue ?? 0,
            jobCount: (obj["jobs"] as? NSNumber)?.intValue ?? 1,
            label: (obj["label"] as? String) ?? ""
        )
    }

    private static func readResult(_ path: String) -> Result? {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return Result(
            ok: (obj["ok"] as? Bool) ?? false,
            phase: WritePhase(rawValue: (obj["phase"] as? String) ?? "") ?? .failed,
            written: (obj["written"] as? NSNumber)?.uint64Value ?? 0,
            total: (obj["total"] as? NSNumber)?.uint64Value ?? 0,
            code: (obj["code"] as? String) ?? "",
            detail: (obj["detail"] as? String) ?? "",
            cancelled: (obj["cancelled"] as? Bool) ?? false,
            verified: (obj["verified"] as? Bool) ?? false,
            succeeded: (obj["succeeded"] as? NSNumber)?.intValue ?? 0,
            failed: (obj["failed"] as? NSNumber)?.intValue ?? 0
        )
    }

    private static func cleanUp(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: 引号

    /// 单引号包起来 —— shell 里最稳的一种引法。
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript 字符串里的转义 —— 只反斜杠和双引号。
    static func appleEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
