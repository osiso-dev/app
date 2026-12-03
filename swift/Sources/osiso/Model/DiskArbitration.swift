import Foundation
import CoreFoundation
import DiskArbitration

/// 原生设备信息 —— DiskArbitration 眼里的那块盘。
///
/// 这一层只回答"这块盘是什么",不回答"能不能烧"——
/// 能不能烧是 `Device` 的事,判定规则在 `Device.writable`。
struct DAInfo {
    var bsdName = ""          // disk6
    var mediaName = ""        // "SAMSUNG MZVLW256HEHP-000 Media"
    var size: UInt64 = 0
    var deviceProtocol = ""   // USB / SATA / Apple Fabric / Virtual Interface
    var isInternal = false
    var isRemovable = false
    var isEjectable = false
    var isWritable = false
    var content = ""          // GUID_partition_scheme / ...
    var busPath = ""          // IODeviceTree:/... —— 盘换了个插口也不变
    var blockSize = 512

    /// 给人看的型号 —— DA 的名字带 " Media" 后缀,去掉。
    var cleanName: String {
        if mediaName.hasSuffix(" Media") {
            return String(mediaName.dropLast(" Media".count))
        }
        return mediaName
    }
}

/// 原生设备枚举 —— DiskArbitration。
///
/// **为什么不用 diskutil 拿元数据**:
///   * diskutil 是命令行工具 —— 每查一次就得起一个进程、解析一份 plist;
///   * DiskArbitration 是系统的设备仲裁框架,**在进程里**,查多少次都不花钱;
///   * 它还知道"这块盘能不能写""是不是内置""是不是虚拟"——
///     这三个判断是防呆的第一道关(见 `Device.writable`)。
///
/// **职责分工**:
///   * **哪些盘算数** —— `diskutil list -plist external physical`。
///     diskutil 自己就懂"合成容器不算盘""磁盘映像不算盘""内置盘不算盘",
///     自己再实现一遍只会抄错。
///   * **每块盘是什么** —— DiskArbitration。
///   * **插拔事件** —— DiskArbitration(见 `DiskWatcher`)。
enum DA {

    /// 全局会话 —— 查描述、听事件都用它。
    static let session: DASession? = DASessionCreate(kCFAllocatorDefault)

    /// 查一块盘。
    static func info(_ bsdName: String) -> DAInfo? {
        guard let session,
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName),
              let d = DADiskCopyDescription(disk) as? [String: Any]
        else { return nil }

        var i = DAInfo()
        i.bsdName = bsdName
        i.mediaName = (d[kDADiskDescriptionMediaNameKey as String] as? String) ?? ""
        i.size = (d[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.uint64Value ?? 0
        i.deviceProtocol = (d[kDADiskDescriptionDeviceProtocolKey as String] as? String) ?? ""
        i.isInternal = (d[kDADiskDescriptionDeviceInternalKey as String] as? NSNumber)?.boolValue ?? false
        i.isRemovable = (d[kDADiskDescriptionMediaRemovableKey as String] as? NSNumber)?.boolValue ?? false
        i.isEjectable = (d[kDADiskDescriptionMediaEjectableKey as String] as? NSNumber)?.boolValue ?? false
        i.isWritable = (d[kDADiskDescriptionMediaWritableKey as String] as? NSNumber)?.boolValue ?? false
        i.content = (d[kDADiskDescriptionMediaContentKey as String] as? String) ?? ""
        i.busPath = (d[kDADiskDescriptionBusPathKey as String] as? String) ?? ""
        i.blockSize = (d[kDADiskDescriptionMediaBlockSizeKey as String] as? NSNumber)?.intValue ?? 512
        return i
    }

    /// 盘上挂着的卷 → 挂载点。
    ///
    /// DiskArbitration 只认"分区",所以要把 `disk6s1` 归到 `disk6` 头上。
    /// 找 "s" 从第 5 个字符起 —— `disk0` 自己的 "s" 在第 2 位,不能砍。
    static func mountpoints() -> [String: [String]] {
        var map: [String: [String]] = [:]
        guard let session else { return map }

        // options 传空 —— 隐藏的卷也要看到,漏一个挂载点就可能漏判。
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeLocalizedNameKey],
            options: []
        ) ?? []

        for url in urls {
            guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
                  let bsd = DADiskGetBSDName(disk)
            else { continue }
            let whole = wholeDiskName(String(cString: bsd))
            map[whole, default: []].append(url.path)
        }
        return map
    }

    /// `disk6s1` → `disk6`;`disk3s1s1`(APFS 快照)→ `disk3`;`disk0` → `disk0`。
    static func wholeDiskName(_ partition: String) -> String {
        guard partition.count > 5,
              let r = partition.range(of: "s", options: [], range: partition.index(partition.startIndex, offsetBy: 5)..<partition.endIndex)
        else { return partition }
        return String(partition[partition.startIndex..<r.lowerBound])
    }
}

/// 设备插拔的监听。
///
/// **DiskArbitration 有事件** —— 插盘拔盘直接推过来,不用一秒一次地轮询。
/// 盘一变就通知上层重新列一次。
final class DiskWatcher {
    static let shared = DiskWatcher()

    /// 盘变了(插了、拔了、拔不动)。在主线程。
    var onChange: (() -> Void)?

    private var session: DASession?
    /// 合并用的句柄 —— 见 `scheduleRefresh()`。
    private var pending: DispatchWorkItem?
    /// **已经知道的盘** —— 用来分辨「真变了」和「又提了一遍」。
    private var known: Set<String> = []
    /// 还在听吗。
    private var active = false

    private init() {}

    /// 开始听。重复调用没坏处。
    func start() {
        guard session == nil, let s = DA.session else { return }

        DARegisterDiskAppearedCallback(s, nil, { disk, _ in
            DiskWatcher.shared.appeared(disk)
        }, nil)
        DARegisterDiskDisappearedCallback(s, nil, { disk, _ in
            DiskWatcher.shared.disappeared(disk)
        }, nil)

        // 挂在主 runloop 上 —— 回调就在主线程,不用再切一次。
        DASessionScheduleWithRunLoop(s, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        session = s
        active = true
    }

    /// 不听了。
    ///
    /// DiskArbitration 的回调注销不了(注册时不能传 nil),
    /// 所以用 `active` 挡 —— 回调还会来,但不理。
    func stop() {
        active = false
        onChange = nil
        pending?.cancel()
        session = nil
    }

    /// 来了一个盘。
    private func appeared(_ disk: DADisk) {
        guard active else { return }
        guard let name = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return }
        // **已经知道的 —— 当没看见。**
        //
        // DiskArbitration 在会话建立时会把**每个已存在的盘**重播一遍
        // (实测 31 个,全在 1 毫秒内)。更麻烦的是:我们自己查盘
        // (`DA.info()` 里 `DADiskCreateFromBSDName`)也可能再触发一次回调 ——
        // 不挡掉的话就是「刷盘 → 触发回调 → 再刷盘」,自己跟自己较劲。
        guard !known.contains(name) else { return }
        known.insert(name)
        scheduleRefresh()
    }

    /// 少了一个盘。
    private func disappeared(_ disk: DADisk) {
        guard active else { return }
        guard let name = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return }
        guard known.remove(name) != nil else { return }
        scheduleRefresh()
    }

    /// 合并:等安静了再刷一次。
    ///
    /// 一次刷新要起好几个 `diskutil` 进程,主线程上跑。
    /// 插盘拔盘是低频事件,慢 0.3 秒没人会察觉;
    /// 但一次插拔可能带来**几十个**回调,一次一个就够呛了。
    private func scheduleRefresh() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.onChange?()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}
