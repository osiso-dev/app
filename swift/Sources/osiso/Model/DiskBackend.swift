import Foundation
import Darwin
import CryptoKit

/// 一块打开了、能写的设备。
protocol DiskHandle: AnyObject {
    /// 写一段。
    func write(_ bytes: Data) throws
    /// 读回来 —— 校验用。
    func read(at offset: UInt64, count: Int) throws -> Data
    /// 落盘。
    func sync() throws
    /// 关上。
    func close()
}

/// 磁盘层的后端 —— **换掉它,整套流程就能在假盘上跑**。
///
/// 真的系统在这一层之下(`SystemBackend`)。
/// 上面的一切(选盘、护栏、写入、校验)都只认这个协议,
/// 所以后端一换,整套流程就能被完整地驱动一遍 —— 不碰真盘、不要管理员密码。
protocol DiskBackend: AnyObject {
    /// 现在能看到的设备。
    func devices() -> [Device]
    /// 打开设备写。
    func open(_ path: String) throws -> DiskHandle
    /// 卸载挂载点。返回有没有卸掉。
    func unmount(_ path: String) -> Bool
}

/// 后端的存放处 —— 默认是真的系统。
enum Backend {
    /// 换掉它,整套流程就跑在别的东西上了。
    static var disk: DiskBackend = SystemBackend()
}

/// 真的系统 —— diskutil + DiskArbitration + Darwin。
final class SystemBackend: DiskBackend {

    func devices() -> [Device] {
        guard let root = Self.plist(args: ["list", "-plist"]) else { return [] }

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

            var dev = Device(
                // id 就是**数组下标** —— UI 和 MCP 都拿它当下标用。
                id: devices.count,
                path: "/dev/\(id)",
                identifier: id,
                model: (da?.cleanName.isEmpty == false) ? da!.cleanName : id,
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

    func open(_ path: String) throws -> DiskHandle {
        // claim 失败的原因要带出来 —— 「谁占着这块盘」是最关键的线索。
        // **先独占这块盘。**
        //
        // macOS 上写整盘**必须先 claim** —— 没有 claim 的话,
        // 打开块设备写会拿到 EPERM,就算是 root 也一样。
        // 是 diskarbitrationd 管的:不 claim 就不给写。
        // (Etcher 的 drivelist 里那一堆 DiskArbitration 的东西,就是为了这个。)
        let claimCtx = claim(path)
        let opened = openDevice(path)
        guard opened.fd >= 0 else {
            throw DiskError.openFailed(device: path, errno: opened.errno,
                                       unmounted: true,
                                       tried: opened.tried + " · claim=\(claimCtx.reason.isEmpty ? "成了" : claimCtx.reason)")
        }
        return SystemHandle(fd: opened.fd, path: opened.path, claimed: claimCtx.claimed, device: path)
    }

    /// 独占这块盘 —— 返回有没有 claim 上。
    ///
    /// claim 是**异步**的(有回调),这里用信号量等它。
    /// 等不到就算了 —— 后面开设备会失败,错��会说清楚。
    private func claim(_ path: String) -> ClaimContext {
        let ctx = ClaimContext()
        guard let session = DA.session else { return ctx }
        let name = (path as NSString).lastPathComponent
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name) else { return ctx }

        // C 的函数指针**不能捕获上下文** —— 要传的东西走 callbackContext 参数。
        //
        // DADiskClaim(disk, options, release, releaseContext, callback, callbackContext)
        // —— claim 完成的回调是**第五个**参数。
        let handler: DADiskClaimCallback = { _, dissenter, raw in
            let c = Unmanaged<ClaimContext>.fromOpaque(raw!).takeUnretainedValue()
            // dissenter 为 nil 才算 claim 上 —— 有 dissenter 就是**被别人占着**,
            // 它的说明就是「为什么不给写」,必须带出来。
            if dissenter == nil {
                c.claimed = true
            } else {
                c.reason = dissenter.flatMap { DADissenterGetStatusString($0) as String? }
                    ?? "被别的东西占着"
            }
            c.done.signal()
        }
        DADiskClaim(disk, 0, nil, nil, handler, Unmanaged.passUnretained(ctx).toOpaque())
        _ = ctx.done.wait(timeout: .now() + 5)
        return ctx
    }

    /// claim 回调要用的东西 —— 通过 context 指针传进去。
    private final class ClaimContext {
        let done = DispatchSemaphore(value: 0)
        var claimed = false
        /// claim 失败的原因。
        var reason = ""
    }

    func unmount(_ path: String) -> Bool {
        let a = run(["unmountDisk", path])
        let b = run(["unmount", "force", path])
        return a || b
    }

    // MARK: 设备句柄

    /// 真的设备句柄。
    private final class SystemHandle: DiskHandle {
        private var fd: Int32
        private let path: String
        /// 有没有独占这块盘 —— 关的时候要还回去。
        private let claimed: Bool
        private let device: String

        init(fd: Int32, path: String, claimed: Bool, device: String) {
            self.fd = fd
            self.path = path
            self.claimed = claimed
            self.device = device
        }

        deinit { close() }

        func write(_ bytes: Data) throws {
            var off = 0
            let total = bytes.count
            while off < total {
                let n = bytes.withUnsafeBytes { raw -> Int in
                    Darwin.write(fd, raw.baseAddress!.advanced(by: off), total - off)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw DiskError.writeFailed
                }
                if n == 0 { throw DiskError.writeFailed }
                off += n
            }
        }

        func read(at offset: UInt64, count: Int) throws -> Data {
            var out = Data(count: count)
            let n = out.withUnsafeMutableBytes { raw -> Int in
                lseek(fd, off_t(offset), SEEK_SET)
                return Darwin.read(fd, raw.baseAddress!, count)
            }
            if n < 0 { throw DiskError.readFailed }
            return out.prefix(n)
        }

        func sync() throws {
            // macOS 上 fsync 只到驱动,要到盘得用 F_FULLFSYNC。
            if fcntl(fd, F_FULLFSYNC, 0) == -1 {
                fsync(fd)
            }
        }

        func close() {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
            // 还回独占权 —— 不还的话,这块盘会被一直占着。
            if claimed, let session = DA.session {
                let name = (device as NSString).lastPathComponent
                if let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name) {
                    let done = DispatchSemaphore(value: 0)
                    DADiskUnclaim(disk)
                }
            }
        }
    }

    // MARK: 枚举的内部

    /// 启动盘 —— 根卷所在的那块物理盘。
    private func bootDiskID(stores: [String: String]) -> String? {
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
    private func mountpointsByPhysical(stores: [String: String]) -> [String: [String]] {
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
    private func partitionTableType(content: String?) -> String? {
        switch content {
        case "GUID_partition_scheme": return "gpt"
        case "FDisk_partition_scheme": return "mbr"
        default: return nil
        }
    }

    // MARK: 开设备

    /// 开设备 —— 依次试几种开法,哪一种成了用哪一种。
    ///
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
    private func openDevice(_ device: String) -> (fd: Int32, errno: Int32, tried: String, path: String) {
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

        // **O_RDWR** —— 校验是从**同一个口子**读回来的,
        // 只写不读的话读回来会失败(EBADF)。
        //
        // 1 —— 裸设备 + 独占锁(Etcher 的做法)。
        var fd = attempt(raw, O_RDWR | O_EXLOCK, "rdisk+锁")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }

        // 2 —— 缓冲设备 + 独占锁。
        fd = attempt(device, O_RDWR | O_EXLOCK, "disk+锁")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        // 3 —— 刚卸载完,系统可能还没松手。等一下再试。
        usleep(800_000)
        fd = attempt(raw, O_RDWR | O_EXLOCK, "rdisk+锁(等过)")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }
        fd = attempt(device, O_RDWR | O_EXLOCK, "disk+锁(等过)")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        // 4 —— 去掉独占锁 —— 有时候锁本身才是过不去的那道坎。
        fd = attempt(raw, O_RDWR, "rdisk")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), raw) }
        fd = attempt(device, O_RDWR, "disk")
        if fd >= 0 { return (fd, 0, tried.joined(separator: " "), device) }

        return (-1, errno, tried.joined(separator: " "), device)
    }

    /// 跑一个 diskutil 子命令 —— 返回成功与否。
    @discardableResult
    private func run(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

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
