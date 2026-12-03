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
        case .cancelled: return "cancel"
        }
    }

    /// 补充说明 —— 数字之类,拼在文案后面。
    var detail: String {
        switch self {
        case .open(let p): return p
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

    /// 列出外接的物理盘。
    ///
    /// **一次 `diskutil list -plist` + DiskArbitration,就够了。**
    ///
    /// 特别注意**不要用 `diskutil info`** —— 实测有些盘会让它**卡住不动**
    /// (带 APFS 容器的 USB 盘就会),而这里是启动路径:
    /// 卡住就是应用起不来,界面测试的宿主都连不上
    /// ("The test runner hung before establishing connection")。
    /// `list -plist` 给的已经够用:Content、Size、容器→物理存储的对应关系;
    /// 型号、总线、能不能写、内置还是外置,DiskArbitration 全都有。
    ///
    /// - Parameter unknownModel: 型号认不出来时的兜底文案。
    ///   **由调用方在主线程上取好再传进来** —— 这个函数会跑到后台线程去,
    ///   而 `L.t` 要读界面语言(那是会被改的),不该在后台碰。
    static func list(unknownModel: String = "") -> [Device] {
        guard let root = plist(args: ["list", "-plist"]) else { return [] }

        // 设备名 → 条目;容器 → 它的物理存储(disk7 → disk6s1)。
        var entries: [String: [String: Any]] = [:]
        var stores: [String: String] = [:]
        for entry in (root["AllDisksAndPartitions"] as? [[String: Any]]) ?? [] {
            guard let id = entry["DeviceIdentifier"] as? String else { continue }
            entries[id] = entry
            if let store = (entry["APFSPhysicalStores"] as? [[String: String]])?
                .first?["DeviceIdentifier"] {
                stores[id] = store
            }
        }

        let boot = bootDiskID(stores: stores)
        let mounts = mountpointsByPhysical(stores: stores)

        var devices: [Device] = []
        for id in entries.keys.sorted() {
            let entry = entries[id]!

            // 只要**有分区表的整盘** —— 那才是能被烧的盘。
            // 容器(Apple_APFS_Container)、卷、镜像都不算。
            guard let content = entry["Content"] as? String,
                  content == "GUID_partition_scheme" || content == "FDisk_partition_scheme"
            else { continue }

            let da = DA.info(id)
            // 虚拟盘(磁盘映像、合成容器)不做目标。
            if da?.deviceProtocol == "Virtual Interface" { continue }
            // 内置盘不做目标。
            if da?.isInternal == true { continue }

            let size = (entry["Size"] as? Int).map { UInt64($0) } ?? 0
            guard size > 0 else { continue }

            let model: String
            if let da, !da.cleanName.isEmpty {
                model = da.cleanName
            } else {
                model = unknownModel
            }

            var dev = Device(
                // id 就是**数组下标** —— UI 和 MCP 都拿它当下标用。
                id: devices.count,
                path: "/dev/\(id)",
                identifier: id,
                model: model,
                sizeBytes: size,
                bus: da?.deviceProtocol ?? "",
                isInternal: da?.isInternal ?? false,
                isSystem: boot == id
            )
            // 只读盘要列出来(用户看得见),但标出来 —— 不能选。
            dev.isReadOnly = !(da?.isWritable ?? true)
            dev.isRemovable = da?.isRemovable ?? false
            dev.isVirtual = da?.deviceProtocol == "Virtual Interface"
            dev.mountpoints = mounts[id] ?? []
            dev.partitionTableType = partitionTableType(content: content)

            devices.append(dev)
        }
        return devices
    }

    /// 正在启动的那个盘 —— 绝对不能烧。
    ///
    /// 走的是「根卷在哪块物理盘上」,不查 diskutil info(会卡)。
    private static func bootDiskID(stores: [String: String]) -> String? {
        guard let session = DA.session,
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session,
                                                    URL(fileURLWithPath: "/") as CFURL),
              let bsd = DADiskGetBSDName(disk)
        else { return nil }
        // 根卷 → 它的容器 → 物理存储 → 整盘
        let whole = DA.wholeDiskName(String(cString: bsd))
        guard let store = stores[whole] else { return whole }
        return DA.wholeDiskName(store)
    }

    /// 挂载点 → 物理盘。
    ///
    /// APFS 的卷挂在**容器**上(disk7s1 → disk7),容器才挂在物理盘上(disk6)。
    /// 用户看到的是「这块 U 盘」—— 所以要归到物理盘。
    private static func mountpointsByPhysical(stores: [String: String]) -> [String: [String]] {
        var map: [String: [String]] = [:]
        guard let session = DA.session else { return map }

        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeLocalizedNameKey],
            options: []
        ) ?? []

        for url in urls {
            guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session,
                                                        url as CFURL),
                  let bsd = DADiskGetBSDName(disk)
            else { continue }
            var whole = DA.wholeDiskName(String(cString: bsd))
            // 是容器的话,再往上走一层到物理盘。
            if let store = stores[whole] {
                whole = DA.wholeDiskName(store)
            }
            map[whole, default: []].append(url.path)
        }
        return map
    }

    /// 分区表类型。
    private static func partitionTableType(content: String?) -> String? {
        switch content {
        case "GUID_partition_scheme": return "gpt"
        case "FDisk_partition_scheme": return "mbr"
        default: return nil
        }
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
        // 界面在提权之前判过了,但这里要判的是"此刻"的状态:
        // 盘可能在这中间被换掉了(TOCTOU)。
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
            unmount(device)
        }

        // O_EXLOCK:建议性独占锁 —— 别让 macOS 往正在写的盘上自动挂载。
        let outFD = Darwin.open(device, O_WRONLY | O_EXLOCK)
        guard outFD >= 0 else {
            // 分清楚两种"打不开":
            //   * 块设备 + EACCES —— 是权限不够,要提权;
            //   * EROFS —— 是这块盘只读;
            //   * 别的 —— 就是打不开。
            let code = errno
            var dst = stat()
            let isBlockDevice = stat(device, &dst) == 0 && (dst.st_mode & S_IFMT) == S_IFBLK
            if code == EROFS {
                throw DiskError.readOnlyDevice
            }
            if isBlockDevice && (code == EACCES || code == EPERM) {
                throw DiskError.needsPrivilege
            }
            throw DiskError.open(device)
        }
        defer { Darwin.close(outFD) }

        // 不走统一缓冲区缓存 —— 写直达设备,读回来验的才是盘上的东西。
        _ = fcntl(outFD, F_NOCACHE, 1)

        var hasher = SHA256()
        let bufSize = 8 * 1024 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        var written: UInt64 = 0

        progress(.writing, 0, total)
        var retries = 0
        while true {
            // 用户喊停就停 —— 写了一半的盘比不写更麻烦,别装作没听见。
            if shouldCancel() { throw DiskError.cancelled }
            let n = buf.withUnsafeMutableBytes { Darwin.read(inFD, $0.baseAddress!, bufSize) }
            if n < 0 {
                if errno == EINTR { continue }
                throw DiskError.readFailed
            }
            if n == 0 { break }

            // 写的字节数必须跟预期一致 —— 少一个字节都不算写完。
            var off = 0
            while off < n {
                let w = buf.withUnsafeBytes { Darwin.write(outFD, $0.baseAddress!.advanced(by: off), n - off) }
                if w < 0 {
                    if errno == EINTR { continue }
                    // 盘忙 / 刚插上还没认出来 —— 等一下再试,
                    // 但**要有上限** —— 不然一个一直忙着的盘能把写盘挂死。
                    if isTransient(errno) {
                        retries += 1
                        guard retries <= Self.maxTransientRetries else { throw DiskError.writeFailed }
                        usleep(200_000)
                        continue
                    }
                    throw DiskError.writeFailed
                }
                retries = 0
                if w == 0 { throw DiskError.writeFailed }
                off += w
            }

            // 顺手把源算一遍 —— 校验不用再读一遍源文件。
            buf.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress!, count: n))
            }

            written += UInt64(n)
            progress(.writing, written, total)
        }

        // 数据真的落盘 —— macOS 上 fsync 只到驱动,F_FULLFSYNC 才到盘。
        progress(.finishing, written, total)
        if fcntl(outFD, F_FULLFSYNC, 0) == -1 {
            fsync(outFD)
        }

        // 写了多少 == 镜像多大 —— 对不上就是写了个半截,不能报成功。
        guard written == total else {
            throw DiskError.sizeMismatch(written: written, expected: total)
        }

        if verify {
            progress(.verifying, 0, written)
            let got = try hashDevice(path: device, bytes: written, shouldCancel: shouldCancel) { done in
                progress(.verifying, done, written)
            }
            let want = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard got == want else { throw DiskError.verifyFailed }
        }

        // 关掉 fd 会让 macOS 把这个盘重新挂上 —— 等它自己安顿下来再卸。
        if unmountFirst {
            usleep(2_000_000)
            unmount(device)
        }

        progress(.done, written, total)
    }

    /// 把设备上的一段读回来,算 SHA-256。
    ///
    /// **读的是盘,不是缓存** —— 所以写 fd 上的 `F_NOCACHE` 是有意义的:
    /// 没有它,读回来可能只是内存里那份刚写进去的东西,验了个寂寞。
    private static func hashDevice(
        path: String,
        bytes: UInt64,
        shouldCancel: () -> Bool,
        onProgress: (UInt64) -> Void
    ) throws -> String {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { throw DiskError.open(path) }
        defer { Darwin.close(fd) }

        _ = fcntl(fd, F_NOCACHE, 1)

        var hasher = SHA256()
        let bufSize = 8 * 1024 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        var read: UInt64 = 0
        var retries = 0

        while read < bytes {
            if shouldCancel() { throw DiskError.cancelled }
            let want = Int(min(UInt64(bufSize), bytes - read))
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, want) }
            if n < 0 {
                if errno == EINTR { continue }
                if isTransient(errno) {
                    retries += 1
                    guard retries <= Self.maxTransientRetries else { throw DiskError.readFailed }
                    usleep(200_000)
                    continue
                }
                throw DiskError.readFailed
            }
            retries = 0
            if n == 0 { break }
            buf.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress!, count: n))
            }
            read += UInt64(n)
            onProgress(read)
        }

        // 读回来的比写的少 —— 盘中途出问题了。
        guard read == bytes else { throw DiskError.verifyFailed }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 能重试的错 —— 盘忙、刚插上还没认出来。
    private static func isTransient(_ code: Int32) -> Bool {
        code == EBUSY || code == ENXIO || code == EAGAIN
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
            // 整盘的 BSD 名就是 `disk6` —— 别的(`disk6s1`、`disk3s1s1`)都是分区或快照。
            let name = (device as NSString).lastPathComponent
            guard name.range(of: #"^disk\d+$"#, options: .regularExpression) != nil else {
                throw DiskError.partitionTarget
            }
        }

        let name = (device as NSString).lastPathComponent

        // 内置盘不做目标。DiskArbitration 直接给 —— 不用 diskutil info(会卡)。
        if DA.info(name)?.isInternal == true {
            throw DiskError.systemDiskRefused
        }

        // 启动盘(不管它是不是被标成 external)。
        // `list -plist` 一次就够 —— 不用 `info`(某些盘会让它卡住,写盘就悬在那)。
        if let root = plist(args: ["list", "-plist"]),
           let boot = bootDiskID(stores: physicalStores(in: root)),
           boot == name {
            throw DiskError.systemDiskRefused
        }
    }

    /// 从 `diskutil list -plist` 的结果里取出「容器 → 物理存储」。
    private static func physicalStores(in root: [String: Any]) -> [String: String] {
        var stores: [String: String] = [:]
        for entry in (root["AllDisksAndPartitions"] as? [[String: Any]]) ?? [] {
            guard let id = entry["DeviceIdentifier"] as? String,
                  let store = (entry["APFSPhysicalStores"] as? [[String: String]])?
                    .first?["DeviceIdentifier"]
            else { continue }
            stores[id] = store
        }
        return stores
    }

    /// 瞬时错误最多重试几次。
    ///
    /// 有上限才安全:一个一直忙着的盘,不能把写盘挂死在那里。
    private static let maxTransientRetries = 25

    /// 卸载挂载点。
    ///
    /// 先老老实实卸,不行就 force —— 盘上有别的用户打开的文件时只能 force。
    static func unmount(_ device: String) {
        run(["unmountDisk", device])
        run(["unmount", "force", device])
    }

    private static func run(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: plist

    /// 跑 diskutil,把 stdout 当 plist 读回来。
    ///
    /// 参数顺序是 diskutil 定的:**动词在前,设备在后** ——
    /// `diskutil info -plist /dev/disk6` 是对的;
    /// `diskutil /dev/disk6 info -plist` 会被当成"不认识这个动词",
    /// 什么都不输出(退出码 0),于是这里悄悄返回 nil。
    ///
    /// **带看门狗。**
    ///
    /// 读管道要读到 EOF 才算完,而 EOF 要求**所有**写端都被关掉。
    /// 子进程是继承文件描述符的 —— 所以**同时**再起一个 diskutil,
    /// 它就攥着上一个管道的写端,上一个的 EOF 永远不来,
    /// 读端就**永远卡在那儿**。
    ///
    /// 所以:父进程这边的写端 spawn 完就关掉,再配一个看门狗,
    /// 超时就把它掐掉(子进程一死,写端就关,读端自然收到 EOF)。
    static func plist(args: [String], timeout: TimeInterval = 8) -> [String: Any]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }

        // **父进程这边的写端,spawn 完就关** ——
        // 不然下一个 diskutil 会继承它,这个的 EOF 就永远不来。
        try? pipe.fileHandleForWriting.close()

        // 看门狗:超时就掐掉它。
        let watchdog = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        watchdog.cancel()
        p.waitUntilExit()
        guard !data.isEmpty else { return nil }

        var fmt = PropertyListSerialization.PropertyListFormat.xml
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: &fmt),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

}
