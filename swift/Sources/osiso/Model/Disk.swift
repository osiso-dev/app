import Foundation
import Darwin
import CryptoKit

/// 写入的阶段 —— 界面和 MCP 都靠它显示"现在到哪一步了"。
///
/// 写盘不是一步的事:写完还要**落盘**、**读回来验**。
/// 所以"写完了"和"成了"是两件事,界面必须分开说。
///
/// 顺序跟界面上的四步一一对应:卸载 → 写 → 同步 → 校验。
enum WritePhase: String, Equatable {
    /// 还没开始。
    case idle
    /// 准备:卸载挂载点、打开设备。
    case preparing
    /// 正在写。
    case writing
    /// 写完了,在落盘(F_FULLFSYNC)。
    case finishing
    /// 落盘了,在读回校验。
    case verifying
    /// 成了。
    case done
    /// 挂了。
    case failed

    var isRunning: Bool {
        self == .preparing || self == .writing || self == .finishing || self == .verifying
    }

    /// 界面上走到第几步(0…4)—— 对应 `WritePhases` 那四行。
    var step: Int {
        switch self {
        case .idle: return 0
        case .preparing: return 1
        case .writing: return 2
        case .finishing: return 3
        case .verifying, .done: return 4
        case .failed: return 4
        }
    }
}

/// 一个可写的块设备。
struct Device: Identifiable, Equatable, Hashable {
    let id: Int
    /// 平台上的路径,写盘时用它打开。
    let path: String
    /// 平台上的标识(disk6)。
    let identifier: String
    /// 型号。
    var model: String
    /// 容量(字节)—— 拿它跟镜像体积比,放不下就别烧。
    var sizeBytes: UInt64
    /// 总线类型(USB / Thunderbolt …)。
    var bus: String
    /// 内置盘?内置盘不做目标。
    var isInternal: Bool
    /// 系统盘?更不能做目标。
    var isSystem: Bool

    /// 盘是只读的 —— 写进去会失败,别让人试。
    var isReadOnly: Bool = false
    /// 可移动介质(U 盘、读卡器)。
    var isRemovable: Bool = false
    /// 虚拟盘(磁盘映像、APFS 合成容器)—— 不是真盘。
    var isVirtual: Bool = false
    /// 盘上挂着的卷的挂载点。
    var mountpoints: [String] = []
    /// 分区表类型:gpt / mbr / nil(没有分区表)。
    var partitionTableType: String? = nil

    var sizeText: String { Fmt.size(sizeBytes) }

    /// 盘上的卷名 —— **认出"这是哪块盘"靠的是它,不是型号**。
    ///
    /// 两个一样的 U 盘,型号一模一样;卷名("新加卷""我的备份")才分得开。
    /// Etcher 在列表里显示的就是这个。
    var volumeName: String? {
        guard let mp = mountpoints.first else { return nil }
        let name = (mp as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// 能不能当目标。
    ///
    /// **这是防呆的第一道关** —— 判定在模型层,不是界面层。
    /// 界面可以长什么样,这里说了不行就是不行。
    var writable: Bool { !isInternal && !isSystem && !isReadOnly && !isVirtual }

    /// 盘大得不像 U 盘(>128GB)—— 像是有数据的盘,值得多问一句。
    var isLarge: Bool { sizeBytes > 128_000_000_000 }
}

enum DiskError: LocalizedError {
    case open(String)
    case writeFailed
    case tooShort
    case readFailed
    /// 读回来对不上 —— 写进去的不是镜像里的东西。
    case verifyFailed
    /// 写的字节数跟镜像对不上 —— 写了个半截。
    case sizeMismatch(written: UInt64, expected: UInt64)
    /// 盘是只读的。
    case readOnlyDevice
    /// 目标是分区 —— 契约:只写整盘。
    case partitionTarget
    /// 目标是系统盘 —— 绝对不写。
    case systemDiskRefused
    /// 镜像是压缩包 —— 本应用不解压,写进去的是压缩流,盘起不来。
    case compressedImage
    /// 要提权才能写裸设备。
    case needsPrivilege
    /// 打不开设备 —— **说清楚是哪一种**,别一律报「需要管理员权限」
    /// (提权之后已经是 root 了,那个提示是误导)。
    case openFailed(device: String, errno: Int32, unmounted: Bool, tried: String)
    /// 用户中途喊停。
    case cancelled

    /// 机器读的错误码。
    ///
    /// **提权之后错误是 helper 报回来的**,helper 跑在 root 环境下,
    /// 它的界面语言跟用户的不一定一样 —— 所以它只报码,
    /// 由父进程用**用户当前的界面语言**翻成文案。
    var code: String {
        switch self {
        case .open: return "openDevice"
        case .writeFailed: return "writeFailed"
        case .tooShort: return "imageEmpty"
        case .readFailed: return "imageUnreadable"
        case .verifyFailed: return "verifyFailed"
        case .sizeMismatch: return "sizeMismatch"
        case .readOnlyDevice: return "readOnlyDevice"
        case .partitionTarget: return "partitionTarget"
        case .systemDiskRefused: return "systemDisk"
        case .compressedImage: return "compressedImage"
        case .needsPrivilege: return "needsPrivilege"
        case .openFailed: return "openFailed"
        case .cancelled: return "cancel"
        }
    }

    /// 补充说明 —— 数字之类,拼在文案后面。
    var detail: String {
        switch self {
        case .open(let p): return p
        case .openFailed(let dev, let code, let unmounted, let tried):
            return "\(dev) · errno \(code) · 卸载\(unmounted ? "成功" : "失败") · 试过: \(tried)"
        case .sizeMismatch(let w, let e): return "\(w) / \(e)"
        default: return ""
        }
    }

    var errorDescription: String? {
        let key = "err." + code
        let text = L.t(key)
        let d = detail
        return d.isEmpty ? text : "\(text)(\(d))"
    }
}

/// 设备枚举与写入。
///
/// 规矩跟 Tauri 版一模一样(那是"内核契约"):
///   * 只写**整盘**,不写分区;
///   * 系统盘永远不做目标;
///   * 写完 flush + sync,并且**把整段读回来比对**。
enum Disk {

    // MARK: 枚举

    /// 列出外接的物理盘 —— **走后端**。
    ///
    /// 真的系统在 `SystemBackend`;换成别的,这里返回的就是别的东西。
    static func list() -> [Device] {
        Backend.disk.devices()
    }

    // MARK: 写入

    /// 把镜像写进设备。
    ///
    /// **只能在提权之后跑** —— `/dev/diskN` 是 `root:operator` 0640,
    /// 普通用户打开就是 `EACCES`。见 `WriteHelper`。
    ///
    /// 写盘的四道保险:
    ///   1. `O_EXLOCK` 拿独占锁 —— 别让 macOS 往正在写的盘上挂载;
    ///   2. `F_NOCACHE` 关掉统一缓冲区缓存 —— 写直达设备;
    ///   3. `F_FULLFSYNC` 落盘 —— macOS 上 `fsync` 只到驱动,要到盘得用这个;
    ///   4. **整段读回来算 SHA-256 比对** —— 只比开头 1 MiB 是不够的。
    static func write(
        image: URL,
        device: String,
        unmountFirst: Bool = true,
        verify: Bool = true,
        shouldCancel: () -> Bool = { false },
        progress: @escaping (WritePhase, UInt64, UInt64) -> Void
    ) throws {
        // **自己再查一遍** —— 不信任界面的结论。
        try assertSafeTarget(device)

        let inFD = Darwin.open(image.path, O_RDONLY)
        guard inFD >= 0 else { throw DiskError.open(image.path) }
        defer { Darwin.close(inFD) }

        var st = stat()
        fstat(inFD, &st)
        let total = UInt64(st.st_size)
        guard total > 0 else { throw DiskError.tooShort }

        // 挂着的盘写不进去 —— 先卸载。
        if unmountFirst {
            progress(.preparing, 0, total)
            Backend.disk.unmount(device)
            // **卸载之后要等一下** —— macOS 这一刻还占着盘
            // (diskarbitrationd 正在松手),马上开写会 EPERM。
            usleep(600_000)
        }

        let handle = try Backend.disk.open(device)
        defer { handle.close() }

        var hasher = SHA256()
        let bufSize = 8 * 1024 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        var written: UInt64 = 0

        progress(.writing, 0, total)
        while true {
            // 用户喊停就停 —— 写了一半的盘比不写更麻烦,别装作没听见。
            if shouldCancel() { throw DiskError.cancelled }

            let n = buf.withUnsafeMutableBytes { Darwin.read(inFD, $0.baseAddress!, bufSize) }
            if n < 0 {
                if errno == EINTR { continue }
                throw DiskError.readFailed
            }
            if n == 0 { break }

            try handle.write(Data(buf[0..<n]))

            // 顺手把源算一遍 —— 校验不用再读一遍源文件。
            buf.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress!, count: n))
            }

            written += UInt64(n)
            progress(.writing, written, total)
        }

        // 数据真的落盘。
        progress(.finishing, written, total)
        try handle.sync()

        // 写了多少 == 镜像多大 —— 对不上就是写了个半截,不能报成功。
        guard written == total else {
            throw DiskError.sizeMismatch(written: written, expected: total)
        }

        if verify {
            progress(.verifying, 0, written)
            let got = try hashDevice(handle: handle, bytes: written, shouldCancel: shouldCancel) { done in
                progress(.verifying, done, written)
            }
            let want = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard got == want else { throw DiskError.verifyFailed }
        }

        // 关掉 fd 会让 macOS 把这个盘重新挂上 —— 等它自己安顿下来再卸。
        if unmountFirst {
            usleep(2_000_000)
            Backend.disk.unmount(device)
        }

        progress(.done, written, total)
    }

    /// 把设备上的一段读回来,算 SHA-256。
    private static func hashDevice(
        handle: DiskHandle,
        bytes: UInt64,
        shouldCancel: () -> Bool,
        onProgress: (UInt64) -> Void
    ) throws -> String {
        var hasher = SHA256()
        let chunk = 8 * 1024 * 1024
        var read: UInt64 = 0

        while read < bytes {
            if shouldCancel() { throw DiskError.cancelled }
            let want = Int(min(UInt64(chunk), bytes - read))
            let data = try handle.read(at: read, count: want)
            guard !data.isEmpty else { break }
            hasher.update(data: data)
            read += UInt64(data.count)
            onProgress(read)
        }

        // 读回来的比写的少 —— 盘中途出问题了。
        guard read == bytes else { throw DiskError.verifyFailed }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// **裸设备(`/dev/rdiskN`)排在最前面** —— 这不是随便排的:
    ///
    /// `O_EXLOCK` 是在**设备节点的 inode** 上取独占锁。
    /// `/dev/diskN` 的 inode 正被**挂载着的卷**占着 → 锁取不到 → EPERM。
    /// `/dev/rdiskN` 是**另一个 inode**,挂载的卷占不到它 → 锁能取到。
    ///
    /// 这也是 Etcher 写 `/dev/rdiskN` 的原因(drivelist 的 `raw` 字段),
    /// 顺带还绕过了缓冲层,快得多。
    ///
    /// 每一步的 errno 都记下来 —— 失败了要说得清是哪一种,
    /// 而不是笼统地报「需要管理员权限」(提权之后已经是 root 了,那话是误导)。
    private static func openDevice(_ device: String) -> (fd: Int32, errno: Int32, tried: String, path: String) {
        let name = (device as NSString).lastPathComponent
        let raw = "/dev/r" + name
        var tried: [String] = []

        func attempt(_ path: String, _ flags: Int32, _ label: String) -> Int32 {
            let fd = Darwin.open(path, flags)
            if fd < 0 {
                tried.append("\(label)=errno\(errno)")
            } else {
                tried.append("\(label)=成功")
            }
            return fd
        }

        // 1 —— 裸设备 + 独占锁(Etcher 的做法)。
        var fd = attempt(raw, O_WRONLY | O_EXLOCK, "rdisk+锁")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }

        // 2 —— 缓冲设备 + 独占锁。
        fd = attempt(device, O_WRONLY | O_EXLOCK, "disk+锁")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        // 3 —— 刚卸载完,系统可能还没松手。等一下再试。
        usleep(800_000)
        fd = attempt(raw, O_WRONLY | O_EXLOCK, "rdisk+锁(等过)")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }
        fd = attempt(device, O_WRONLY | O_EXLOCK, "disk+锁(等过)")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        // 4 —— 去掉独占锁 —— 有时候锁本身才是过不去的那道坎。
        fd = attempt(raw, O_WRONLY, "rdisk")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }
        fd = attempt(device, O_WRONLY, "disk")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        return (-1, errno, tried.joined(separator: " "), device)
    }

    // MARK: 目标盘的最后一道检查

    /// 目标盘能不能写 —— **在真正开写之前查一遍**。
    ///
    /// 界面在提权之前判过一遍,但那一遍是"刚才"的判断。
    /// 盘可能在这中间被拔掉换上了 —— 所以这里查的是"此刻"。
    ///
    /// 两条规矩:
    ///   * **绝不写系统盘/内置盘** —— 烧它等于毁掉自己的系统;
    ///   * **绝不写分区** —— 契约写死了只写整盘。写分区会留下半张盘。
    static func assertSafeTarget(_ device: String) throws {
        var st = stat()
        let isBlockDevice = stat(device, &st) == 0 && (st.st_mode & S_IFMT) == S_IFBLK

        if isBlockDevice {
            // 整盘的 BSD 名就是 `disk6` —— 别的(`disk6s1`)都是分区或快照。
            let name = (device as NSString).lastPathComponent
            guard name.range(of: #"^disk\d+$"#, options: .regularExpression) != nil else {
                throw DiskError.partitionTarget
            }
        }

        // 内置盘 / 系统盘 —— **看后端报的**,不查系统。
        if let d = Backend.disk.devices().first(where: { $0.path == device }) {
            if d.isInternal { throw DiskError.systemDiskRefused }
            if d.isSystem { throw DiskError.systemDiskRefused }
        }
    }

    /// 瞬时错误最多重试几次。
    ///
    /// 有上限才安全:一个一直忙着的盘,不能把写盘挂死在那里。
    private static let maxTransientRetries = 25

}
