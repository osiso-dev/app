import Foundation
import Combine
import Observation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 选定的镜像。
struct ChosenImage: Identifiable, Hashable {
    enum Origin: String {
        case catalog, cache, local, history

        var label: String {
            switch self {
            case .catalog: return L.t("lib.badge.remote")
            case .cache: return L.t("lib.badge.cached")
            case .local: return L.t("home.card.local.title")
            case .history: return L.t("hist.title")
            }
        }
    }

    var id: String
    /// 界面上显示的名字。
    var displayName: String
    /// 副标题 —— 发行版 / 版本类型之类。
    var detail: String
    /// 缓存里的文件名(也是源上的文件名)。
    var fileName: String
    var size: UInt64
    var sha256: String?
    /// 下载地址;空 = 本地已有的文件,不用下。
    var urls: [URL]
    var origin: Origin

    var needsDownload: Bool { !urls.isEmpty && Cache.cachedURL(named: fileName) == nil }
}

/// 检查镜像这一步的状态。
enum CheckState: Equatable {
    case idle
    /// 镜像比 U 盘大 —— 别下了,下下来也放不下。
    case tooBig
    /// 文件已经在本地(缓存里,或者用户自己选的)。
    case ready
    case downloading
    case verifying
    /// 一切就绪,可以刻录。
    case ok
    case failed(String)
}

/// 刻录的状态。
enum FlashState: Equatable {
    case idle
    case running
    case done
    case failed(String)
}

/// 应用的状态与动作。
///
/// **界面与 MCP 是同一份状态的两种入口。**
/// 界面上的按钮调这里的方法;MCP 的工具也调这里的方法。
/// 所以 agent 驱动应用走的是应用自己的逻辑,不是"模拟点击"——
/// 也就完全不需要屏幕录制权限。
@MainActor
@Observable
final class FlasherModel {

    // MARK: 页面

    /// 应用的三个页签。
    ///
    /// * **direct** —— 直出:选一个镜像 → 选一块盘 → 烧。**像 Etcher**,
    ///   进来就在这条路上,不给人别的岔路。
    /// * **multi** —— 多镜像:一次把多个镜像烧到多块盘上(批量装机)。
    /// * **library** —— 镜像库,另一套逻辑:找镜像、看下载情况、管理目录与缓存。
    ///   **下载并发、地区这些都归它** —— 主流程不掺和下载管理的事。
    enum Page: Hashable, CaseIterable {
        case direct
        case multi
        case library

        /// 页签在顶栏上的次序。
        var order: Int {
            switch self {
            case .direct: return 0
            case .multi: return 1
            case .library: return 2
            }
        }

        /// 文案 key。
        var key: String {
            switch self {
            case .direct: return "tab.direct"
            case .multi: return "tab.multi"
            case .library: return "tab.library"
            }
        }

        var icon: String {
            switch self {
            case .direct: return "flame"
            case .multi: return "square.stack.3d.up"
            case .library: return "square.grid.2x2"
            }
        }
    }

    /// 镜像库里的三个页签。
    enum LibraryTab: Hashable, CaseIterable {
        /// 文案 key 的后缀。
        var key: String {
            switch self {
            case .catalog: return "catalog"
            case .downloads: return "downloads"
            case .history: return "history"
            }
        }

        /// 目录 —— 找镜像、挑源。
        case catalog
        /// 下载 —— 正在下什么、下过什么、并发多少。
        case downloads
        /// 历史 —— 烧过什么。
        case history
    }

    /// 正在下的那个任务(界面上要显示进度)。
    var downloadingItem: DownloadCenter.Item? {
        guard let name = chosen?.fileName, let downloads else { return nil }
        return downloads.item(name)
    }

    var page: Page = .direct

    /// 镜像库当前在哪一栏。
    var libraryTab: LibraryTab = .catalog

    /// 正在从主流程里挑镜像(弹窗)。
    var pickingLibrary = false

    /// 收起镜像库弹窗。
    func dismissLibrary() { pickingLibrary = false }

    // MARK: 状态

    var chosen: ChosenImage? = nil
    var devices: [Device] = []
    var deviceIndex: Int? = nil
    var check: CheckState = .idle
    var flash: FlashState = .idle
    /// 刻录走到哪一步了 —— 写 / 落盘 / 读回校验是三件事,分开说。
    var flashPhase: WritePhase = .idle
    /// **这次刻录有没有真的校验过。**
    ///
    /// 没校验就不能说"成功" —— 只能说"写完了,没验"。
    /// 这是 Etcher 缺的那一条:它可以跳过校验,跳过之后照样报成功。
    var flashVerified: Bool = false
    /// 喊停的把手 —— 刻录进行中才有。
    private var cancelToken: WriteHelper.Cancel?
    var flashProgress: Double = 0
    var flashWritten: UInt64 = 0
    var flashTotal: UInt64 = 0
    var flashSpeed: Double = 0
    var errorText = ""
    var status = ""

    // MARK: 多镜像(批量)

    /// 多镜像 tab:勾中的镜像。
    ///
    /// **只收已经能用的镜像** —— 缓存里下好的,或者用户自己指定的本地文件。
    /// 目录里还没下的,先在镜像库下好再来。
    var batchImages: [ChosenImage] = []
    /// 多镜像 tab:勾中的盘。
    var batchDevices: [Device] = []

    /// 配对好的活儿 —— **第 N 个镜像配第 N 个盘**。
    ///
    /// 一一配对,不交叉 —— 「镜像 A 烧到盘 1」这种事用户得心里有数,
    /// 交叉配对会让人怀疑是不是烧错了。
    var batchPairs: [(image: ChosenImage, device: Device)] {
        zip(batchImages, batchDevices).map { (image: $0, device: $1) }
    }

    /// 没配上的部分 —— 界面上要说清楚,别让人以为全都烧了。
    var batchUnpairedImages: Int { max(0, batchImages.count - batchDevices.count) }
    var batchUnpairedDevices: Int { max(0, batchDevices.count - batchImages.count) }

    /// 批量能不能开烧。
    var batchReady: Bool {
        !batchPairs.isEmpty && !batchImages.isEmpty && !batchDevices.isEmpty
    }

    /// 勾一个镜像(再点一次是取消)。
    func toggleBatchImage(_ image: ChosenImage) {
        if let i = batchImages.firstIndex(where: { $0.id == image.id }) {
            batchImages.remove(at: i)
        } else {
            batchImages.append(image)
        }
    }

    /// 勾一块盘(再点一次是取消)。
    func toggleBatchDevice(_ device: Device) {
        if let i = batchDevices.firstIndex(where: { $0.id == device.id }) {
            batchDevices.remove(at: i)
        } else {
            batchDevices.append(device)
        }
    }
    var history: [HistoryEntry] = []
    var cached: [CachedImage] = []

    /// 用户在详情栏里挑的源 —— 下载优先用它。
    var preferredSourceID: String? = nil

    // MARK: 镜像库的筛选条件
    //
    // **每个条件是独立的属性,不是塞在一个 struct 里。**
    //
    // 原因不是洁癖:几个控件绑在**同一个 struct 绑定**上时,它们回写的是
    // 各自捕获的那份拷贝 —— Picker/Toggle 回写一次,就把 TextField 刚写进去的
    // 文字抹掉了(实测搜索框里的字进不了模型)。
    // 摊平成独立属性之后,每个控件只管自己那一个字段。
    //
    // 这也是苹果官方 skill 的说法:把 struct 的字段摊到模型上,逐个跟踪。

    /// 搜索关键词。
    var searchText: String = "" {
        didSet { scheduleRefresh() }
    }
    /// 勾选的发行版;空 = 全部。
    var distroFilter: Set<String> = [] {
        didSet { scheduleRefresh() }
    }
    /// 架构;nil = 全部。
    var archFilter: String? = nil {
        didSet { scheduleRefresh() }
    }
    /// 下载源偏好。
    var region: Region = .china {
        didSet { scheduleRefresh() }
    }
    /// 只看已下载的。
    var onlyCached: Bool = false {
        didSet { scheduleRefresh() }
    }
    /// 排序。
    var sortOrder: CatalogSort = .releaseDesc {
        didSet { scheduleRefresh() }
    }

    /// 拼成一次搜索 —— 给搜索函数用。
    var query: CatalogQuery {
        CatalogQuery(
            text: searchText,
            distros: distroFilter,
            arch: archFilter,
            region: region,
            onlyCached: onlyCached,
            sort: sortOrder
        )
    }

    /// 挂起的重算任务。
    private var refreshTask: Task<Void, Never>?

    /// 重算搜索结果 —— **延后一点**。
    ///
    /// 每敲一个字就重搜一遍的话,重渲染会把**正在打的字符**吃掉
    /// (实测 "openbsd" 变成 "penbsd")。延后 150ms 就不会,
    /// 而且"边打边出结果"的体验反而更顺。
    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshSearch()
        }
    }

    /// 搜索结果 —— **算好了存在这儿**。
    ///
    /// 别在 `body` 里现算:body 每次都跑,下载进度每 0.25 秒刷一次,
    /// 于是整份目录会被重新搜一遍又一遍。
    private(set) var groups: [CatalogGroup] = []
    /// 镜像库里选中的那一条。
    var selectedFileID: String? = nil
    var selectedReleaseID: String? = nil

    /// 缓存里已经有的文件名 —— 给"只看已下载"和列表上的标记用。
    var cachedNames: Set<String> = Set()

    /// 正在下的那个文件名(界面上要给那一行加个"下载中")。
    var downloadingFileName: String? = nil

    /// UI 测试模式:不下东西、不碰设备 —— 状态是定死的。
    var isUITest = false

    let catalog = CatalogStore()

    /// 下载总管 —— 视图把它塞进来,模型用它查进度。
    weak var downloads: DownloadCenter?

    // MARK: 启动

    /// 枚举设备、拉镜像目录、读历史。GUI 启动与 MCP 启动都走这里。
    func bootstrap() async {
        Cache.prepare()
        refreshDevices()
        refreshCached()
        history = Cache.loadHistory()
        await catalog.load()
        refreshSearch()
        status = catalog.offline ? L.t("lib.offline") : ""
    }

    /// 重新列设备 —— **在后台做,完了回主线程更新**。
    ///
    /// 枚举要起好几个 `diskutil` 进程,主线程上等会把界面冻住。
    /// (实测卡过一次:"The test runner hung before establishing connection"。)
    func refreshDevices() {
        // UI 测试:设备是定死的 —— 别让真设备把演示设备冲掉。
        guard !isUITest else { return }
        Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) {
                Disk.list()
            }.value
            await MainActor.run { self?.applyDevices(list) }
        }
    }

    /// 同步列设备 —— 给 MCP 用(它没有界面,等一会儿无所谓)。
    func refreshDevicesNow() {
        guard !isUITest else { return }
        applyDevices(Disk.list())
    }

    private func applyDevices(_ list: [Device]) {
        devices = list
        if let i = deviceIndex, i >= devices.count { deviceIndex = nil }
    }

    /// 开始听设备的插拔。
    ///
    /// **DiskArbitration 有事件** —— 插上盘不用手动点刷新,列表自己就更新了。
    /// 拔了盘也一样:选中的那块要是没了,选择自动作废。
    func watchDevices() {
        guard !isUITest else { return }
        DiskWatcher.shared.onChange = { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.refreshDevices() }
        }
        DiskWatcher.shared.start()
    }

    func refreshCached() {
        cached = Cache.listCached()
        cachedNames = Set(cached.map { $0.name })
        refreshSearch()
    }

    /// 重算搜索结果 —— 只在输入变了、缓存变了、目录变了的时候算。
    func refreshSearch() {
        groups = catalog.search(query, cached: cachedNames, lang: L.catalogLang)
    }

    /// 选中了哪一条 —— 列表高亮用。
    var selected: (releaseId: String, fileId: String)? {
        guard let rid = selectedReleaseID, let fid = selectedFileID else { return nil }
        return (rid, fid)
    }

    /// 选中的那一条(发行版 + 文件)。
    var selectedPair: (release: CatalogRelease, file: CatalogFile)? {
        guard let rid = selectedReleaseID, let fid = selectedFileID,
              let r = catalog.releases.first(where: { $0.id == rid }),
              let f = r.files.first(where: { $0.id == fid })
        else { return nil }
        return (r, f)
    }

    /// 在列表里点了一个文件。
    func selectFile(releaseId: String, fileId: String) {
        selectedReleaseID = releaseId
        selectedFileID = fileId
    }

    // MARK: 选镜像

    /// 镜像还没下就开下 —— 选了就开始,用户可以一边下一边去选磁盘。
    func startDownloadIfNeeded(_ downloads: DownloadCenter) {
        guard let img = chosen else { return }
        guard img.origin == .catalog, !cachedNames.contains(img.fileName) else { return }
        startDownload(image: img, downloads: downloads)
    }

    /// 镜像是不是已经就绪(下完了、校验过了)。
    var imageReady: Bool {
        guard let img = chosen else { return false }
        if img.origin != .catalog { return true }
        return cachedNames.contains(img.fileName)
    }

    /// 从镜像库里选了一个。
    func choose(release: CatalogRelease, file: CatalogFile) {
        let lang = L.catalogLang
        let urls = orderedURLs(release: release, file: file)
            .compactMap { URL(string: $0) }
        let detail = "\(release.name.text(lang)) · \(file.name.text(lang))"

        chosen = ChosenImage(
            id: "\(release.id)/\(file.id)",
            displayName: file.fileName,
            detail: detail,
            fileName: file.fileName,
            size: file.size,
            sha256: file.sha256,
            urls: urls,
            origin: .catalog
        )
        errorText = ""
        check = .idle
        refreshCheck()
    }

    /// 排好的下载地址 —— 用户挑过的源排最前面,其余按目录的优先级。
    func orderedURLs(release: CatalogRelease, file: CatalogFile) -> [String] {
        var urls = release.urls(for: file, preferCN: Settings.shared.region == .china)
        if let sid = preferredSourceID, let u = release.url(for: file, sourceId: sid) {
            urls.removeAll { $0 == u }
            urls.insert(u, at: 0)
        }
        return urls
    }

    /// 用户在详情栏里挑了一个源 —— 把它排到最前面。
    ///
    /// 「有些可以走 Tuna 下载」—— 那就让用户自己挑;挑过的这个先用,
    /// 它挂了再自动换下一个。自动挑源是后面的事。
    func preferSource(_ sourceId: String, release: CatalogRelease, file: CatalogFile) {
        preferredSourceID = sourceId
        guard chosen?.fileName == file.fileName else { return }
        chosen?.urls = orderedURLs(release: release, file: file)
            .compactMap { URL(string: $0) }
    }

    /// 打开一个本地文件。
    func chooseLocal(url: URL) {
        guard let size = Cache.fileSize(url), size > 0 else {
            errorText = L.t("err.imageEmpty")
            return
        }
        let name = url.lastPathComponent
        chosen = ChosenImage(
            id: "local:" + url.path,
            displayName: name,
            detail: url.deletingLastPathComponent().path,
            fileName: name,
            size: size,
            sha256: nil,
            urls: [],
            origin: .local
        )
        errorText = ""
        check = .idle
        refreshCheck()
    }

    /// 用缓存里已经下好的那个。
    func chooseCached(_ image: CachedImage) {
        chosen = ChosenImage(
            id: "cache:" + image.name,
            displayName: image.name,
            detail: image.url.deletingLastPathComponent().path,
            fileName: image.name,
            size: image.size,
            sha256: nil,
            urls: [],
            origin: .cache
        )
        errorText = ""
        check = .idle
        refreshCheck()
    }

    /// 历史里再来一次。
    func chooseHistory(_ entry: HistoryEntry) {
        // 缓存里还在?直接用。
        if let cachedFile = Cache.cachedURL(named: entry.image) {
            let size = Cache.fileSize(cachedFile) ?? entry.imageSize
            chosen = ChosenImage(
                id: "history:" + entry.id.uuidString,
                displayName: entry.image,
                detail: L.t("lib.badge.cached"),
                fileName: entry.image,
                size: size,
                sha256: entry.sha256,
                urls: [],
                origin: .history
            )
            errorText = ""
            check = .idle
            return
        }

        // 不在了 —— 去目录里找同名文件,找到就能重新下。
        for release in catalog.releases {
            for file in release.files where file.fileName == entry.image {
                choose(release: release, file: file)
                return
            }
        }
        errorText = L.t("err.needImage")
    }

    // MARK: 选设备

    /// 目标盘的问题。
    ///
    /// **nil = 没问题,可以烧。**
    ///
    /// 判定在**模型层**,不在界面层 —— 界面只是把这句话显示出来。
    /// 界面可以重写,这里的规矩不能变(见 AGENTS.md 的"内核契约")。
    enum TargetIssue: Equatable {
        /// 系统盘 —— 烧它等于把自己的系统烧了。
        case system
        /// 内置盘。
        case internalDisk
        /// 只读 —— 写不进去。
        case readOnly
        /// 虚拟盘(磁盘映像、APFS 合成容器)—— 不是真盘。
        case virtualDisk
        /// 镜像文件就在这块盘上 —— 烧它等于自毁。
        case containsSource

        var key: String {
            switch self {
            case .system: return "err.systemDisk"
            case .internalDisk: return "err.internalDisk"
            case .readOnly: return "err.readOnlyDevice"
            case .virtualDisk: return "err.virtualDisk"
            case .containsSource: return "err.containsSource"
            }
        }
    }

    /// 选中盘上有什么问题 —— 没有就是 nil。
    var targetIssue: TargetIssue? {
        guard let dev = selectedDevice else { return nil }
        if dev.isSystem { return .system }
        if dev.isInternal { return .internalDisk }
        if dev.isReadOnly { return .readOnly }
        if dev.isVirtual { return .virtualDisk }
        if sourceIsOnDevice(dev) { return .containsSource }
        return nil
    }

    /// 镜像文件是不是就在这块盘上。
    ///
    /// **烧它等于自毁** —— 源没了,写也写不成,用户两头落空。
    ///
    /// 判据是挂载点包含:镜像路径落在盘上某个卷的挂载点下面。
    func sourceIsOnDevice(_ dev: Device) -> Bool {
        guard let img = chosen, let path = sourcePath() else { return false }
        for mp in dev.mountpoints where pathIsInside(mp, path) {
            return true
        }
        return false
    }

    /// 镜像文件现在的**完整路径**。
    ///
    /// - 本地文件:`detail` 是目录、`fileName` 是文件名,拼起来才是完整路径
    ///   (只拿 `fileName` 是拼不出来的 —— 那只是个文件名);
    /// - 目录里下的镜像:在缓存目录里;
    /// - 还没下下来的:源不在任何盘上,返回 nil。
    private func sourcePath() -> String? {
        guard let img = chosen else { return nil }
        if img.origin == .local {
            let dir = img.detail
            guard !dir.isEmpty else { return nil }
            return URL(fileURLWithPath: dir).appendingPathComponent(img.fileName).standardizedFileURL.path
        }
        return Cache.cachedURL(named: img.fileName)?.standardizedFileURL.path
    }

    /// 目标盘大得不像 U 盘 —— 上面可能有数据,值得多问一句。
    var isLargeTarget: Bool { selectedDevice?.isLarge ?? false }

    func selectDevice(_ index: Int) {
        guard index >= 0, index < devices.count else { return }
        let d = devices[index]
        // 不能烧的盘 —— 说出来,别让人以为是自己点歪了。
        if d.isSystem {
            errorText = L.t("err.systemDisk")
            return
        }
        if d.isInternal {
            errorText = L.t("err.internalDisk")
            return
        }
        if d.isReadOnly {
            errorText = L.t("err.readOnlyDevice")
            return
        }
        if d.isVirtual {
            errorText = L.t("err.virtualDisk")
            return
        }
        deviceIndex = index
        errorText = ""
        // 换了盘,装不装得下要重算。
        refreshCheck()
    }

    var selectedDevice: Device? {
        guard let i = deviceIndex, i >= 0, i < devices.count else { return nil }
        return devices[i]
    }

    // MARK: 检查

    /// 目标盘装不装得下。
    ///
    /// **没选设备时是 nil(还不知道)**,不是 false ——
    /// 「装不下」是个明确的判断,不能拿"还没选盘"当装不下,
    /// 否则下载会被无端地拦住。
    var fit: Bool? {
        guard let img = chosen, let dev = selectedDevice else { return nil }
        return img.size <= dev.sizeBytes
    }

    /// 装得下(确定装得下才算 true)。
    var fits: Bool { fit == true }

    /// 差多少。
    var shortfall: UInt64 {
        guard let img = chosen, let dev = selectedDevice else { return 0 }
        return img.size > dev.sizeBytes ? img.size - dev.sizeBytes : 0
    }

    /// 容量检查 —— 装不下就别下(下下来也是白下)。
    func beginCheck(downloads: DownloadCenter) {
        guard chosen != nil, selectedDevice != nil else {
            errorText = L.t("err.needDevice")
            return
        }
        if fit == false {
            check = .tooBig
            return
        }
        check = .idle
        startDownloadIfNeeded(downloads)
    }

    /// 检查:放得下吗?文件准备好了吗?
    func runCheck(downloads: DownloadCenter) {
        guard let img = chosen else { return }

        // UI 测试:不真的下载,直接就绪。
        if isUITest {
            check = .ok
            return
        }

        // 1. 放不下就别下了 —— 下下来也是白下。
        //    (还没选设备就还不知道,先让它下。)
        if fit == false {
            check = .tooBig
            return
        }

        // 2. 本地已经有的文件 —— 校验一下就能烧。
        if let local = Cache.cachedURL(named: img.fileName) {
            check = .verifying
            Task {
                let ok = await verify(local: local, sha256: img.sha256)
                check = ok ? .ok : .failed(L.t("chk.verifyFail"))
            }
            return
        }

        // 3. 目录里的文件 —— 先下了。
        guard img.needsDownload, !img.urls.isEmpty else {
            check = .ok
            return
        }

        startDownload(image: img, downloads: downloads)
    }

    /// 开始下载选中的镜像。
    func startDownload(image: ChosenImage, downloads: DownloadCenter) {
        let job = DownloadJob(
            fileName: image.fileName,
            urls: image.urls,
            expectedSize: image.size,
            sha256: image.sha256
        )
        check = .downloading
        downloadingFileName = image.fileName
        downloads.start(job)
    }

    /// 校验一个本地文件 —— 有记录就跳过,没有就真算一遍。
    private func verify(local: URL, sha256: String?) async -> Bool {
        guard let want = sha256, !want.isEmpty else { return true }
        let size = Cache.fileSize(local) ?? 0
        if Cache.verificationRecord(fileName: local.lastPathComponent, sha256: want, size: size) != nil {
            return true
        }
        do {
            let got = try DownloadEngine.sha256(of: local)
            guard got.lowercased() == want.lowercased() else { return false }
            Cache.saveVerificationRecord(fileName: local.lastPathComponent, sha256: want, size: size)
            return true
        } catch {
            return false
        }
    }

    /// 下载中心的状态变了 —— 检查这一步跟着变。
    func syncCheck(with downloads: DownloadCenter) {
        guard let img = chosen else { return }
        guard let item = downloads.item(img.fileName) else { return }
        switch item.phase {
        case .waiting, .resolving:
            if check != .tooBig { check = .downloading }
        case .downloading:
            if check != .tooBig { check = .downloading }
        case .verifying:
            check = .verifying
        case .done:
            downloadingFileName = nil
            refreshCached()
            check = .ok
        case .failed(let m):
            check = .failed(m)
        case .cancelled:
            check = .failed(L.t("err.cancel"))
        }
    }

    /// 能不能进刻录那一步。
    var readyToFlash: Bool { check == .ok && fits }

    /// 选完镜像、选完盘之后 —— **跑一遍检查。**
    ///
    /// **以前这个只有 MCP 调过**(`runCheck`),界面上没人调 ——
    /// 于是「镜像早就在缓存里」的用户(check 一直停在 `.idle`)
    /// **永远点不动刻录,而且界面还不告诉他为什么**。
    ///
    /// 下载中的镜像另有一路:`syncCheck` 跟着下载进度走,下完自己变成 `.ok`。
    func refreshCheck() {
        guard let downloads else { return }
        runCheck(downloads: downloads)
    }

    /// 「刻录」那个按钮能不能按 —— **界面的根据在这,不在视图里。**
    ///
    /// **只有一条规矩**:`notReadyReason` 是 nil 就说明没有拦着的东西。
    /// 以前这里是另一套判断(而且两套会打架 ——
    /// 按钮亮着,但 `startFlash` 自己那套判断又不让烧,
    /// 于是「按了没反应」)。现在合成一条,不可能自相矛盾。
    var readyToBurn: Bool { notReadyReason == nil }

    /// 现在还不能烧的话,**为什么**。
    ///
    /// nil = 可以烧了。
    ///
    /// **目标盘的问题排在最前面** —— 安全的事不能被"还没准备好"盖住:
    /// 用户看到的是"装不下",实际是"这块盘是系统盘",那就等于没拦住。
    var notReadyReason: String? {
        if let issue = targetIssue { return L.t(issue.key) }
        if chosen == nil { return L.t("flow.need.image") }
        if selectedDevice == nil { return L.t("flow.need.drive") }
        if fit == false { return L.t("chk.fit.no") }
        if !imageReady { return L.t("flow.wait.download") }
        switch check {
        case .idle: return L.t("flow.preparing")
        case .tooBig: return L.t("chk.fit.no")
        case .downloading: return L.t("chk.downloading")
        case .verifying: return L.t("chk.verifying")
        case .failed(let m): return m
        case .ready, .ok: return nil
        }
    }

    /// 开始写之前最后一道 —— **跟按钮用的是同一条规矩**。
    func burnGuard() -> String? {
        if let r = notReadyReason { return r }
        return nil
    }

    // MARK: 刻录

    /// 开始写入。立刻返回,进度靠 `flashStatus` 查。
    ///
    /// **写裸设备要 root** —— 见 `WriteHelper`。
    /// 这里只管把活派出去、把进度收回来。
    @discardableResult
    func startFlash() -> Bool {
        guard !flashing else { return false }
        // **最后一道闸** —— 界面可能绕过去了,这里不能绕。
        // 顺序很重要:安全的问题先说,别被"还没准备好"盖住。
        if let issue = targetIssue {
            errorText = L.t(issue.key)
            return false
        }
        guard let img = chosen, let dev = selectedDevice else {
            errorText = L.t("err.needDevice")
            return false
        }
        // **跟按钮用同一条判断** —— 以前两边各判各的,会打架。
        if let reason = burnGuard() {
            errorText = reason
            return false
        }
        // 压缩包不解压 —— 写进去的是压缩流,盘起不来。别让用户白折腾。
        if isCompressed(img.fileName) {
            errorText = L.t("err.compressedImage")
            return false
        }

        let url = Cache.cachedURL(named: img.fileName) ?? URL(fileURLWithPath: img.fileName)
        let verify = Settings.shared.verifyAfterWrite
        flash = .running
        flashPhase = .preparing
        flashProgress = 0
        flashWritten = 0
        flashTotal = img.size
        flashSpeed = 0
        errorText = ""

        let started = Date()
        var lastBytes: UInt64 = 0
        var lastAt = started

        cancelToken = WriteHelper.run(image: url, device: dev.path, verify: verify) { phase, written, total in
            // 进度回调在 helper 的队列上 —— 回主线程更新状态。
            let now = Date()
            let dt = now.timeIntervalSince(lastAt)
            var instant: Double? = nil
            if dt >= 0.4 {
                instant = Double(written - lastBytes) / dt
                lastBytes = written
                lastAt = now
            }
            Task { @MainActor [weak self] in
                self?.updateFlashProgress(phase: phase, written: written, total: total, instant: instant)
            }
        } completion: { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cancelToken = nil
                self.flashVerified = result.verified
                if result.ok {
                    self.flash = .done
                    self.flashPhase = .done
                    self.flashProgress = 1
                    self.recordHistory(ok: true)
                } else {
                    self.flashPhase = .failed
                    let message = self.message(for: result)
                    self.flash = .failed(message)
                    self.recordHistory(ok: false, note: message)
                }
            }
        }
        return true
    }

    /// 喊停 —— 用户中途发现插错盘了。
    ///
    /// **写了一半的盘比不写更麻烦** —— 所以这个按钮必须有。
    func cancelFlash() {
        cancelToken?.call()
    }

    // MARK: 批量刻录

    /// 批量:现在在烧第几个(从 0 开始)。
    var batchJobIndex: Int = 0
    /// 批量:一共几个。
    var batchJobCount: Int = 0

    /// 批量:一次烧多个镜像到多块盘。
    ///
    /// **一次授权** —— 一批活儿只问一次密码,不然五个盘要输五次。
    @discardableResult
    func startBatchFlash() -> Bool {
        guard !flashing else { return false }
        guard batchReady else {
            errorText = L.t("multi.needBoth")
            return false
        }
        // **每一对都得过一遍护栏** —— 一个有问题的盘不许混进一批里。
        for pair in batchPairs {
            if pair.device.isSystem || pair.device.isInternal {
                errorText = L.t("err.systemDisk"); return false
            }
            if pair.device.isReadOnly {
                errorText = L.t("err.readOnlyDevice"); return false
            }
            if pair.device.isVirtual {
                errorText = L.t("err.virtualDisk"); return false
            }
            if isCompressed(pair.image.fileName) {
                errorText = L.t("err.compressedImage"); return false
            }
        }

        let jobs = batchPairs.map { pair -> WriteHelper.Job in
            let url = Cache.cachedURL(named: pair.image.fileName)
                ?? URL(fileURLWithPath: pair.image.detail).appendingPathComponent(pair.image.fileName)
            return WriteHelper.Job(
                image: url.path,
                device: pair.device.path,
                label: "\(pair.image.fileName) → \(pair.device.path)"
            )
        }

        let verify = Settings.shared.verifyAfterWrite
        flash = .running
        flashPhase = .preparing
        flashProgress = 0
        flashWritten = 0
        flashTotal = 0
        flashSpeed = 0
        errorText = ""
        batchJobIndex = 0
        batchJobCount = jobs.count

        let started = Date()
        var lastBytes: UInt64 = 0
        var lastAt = started

        cancelToken = WriteHelper.run(jobs: jobs, verify: verify) { p in
            let now = Date()
            let dt = now.timeIntervalSince(lastAt)
            var instant: Double? = nil
            if dt >= 0.4 {
                instant = Double(p.written - lastBytes) / dt
                lastBytes = p.written
                lastAt = now
            }
            Task { @MainActor [weak self] in
                self?.batchJobIndex = p.jobIndex
                self?.updateFlashProgress(phase: p.phase, written: p.written,
                                         total: p.total, instant: instant)
            }
        } completion: { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cancelToken = nil
                self.flashVerified = result.verified
                if result.ok {
                    self.flash = .done
                    self.flashPhase = .done
                    self.flashProgress = 1
                    self.recordHistory(ok: true)
                } else {
                    self.flashPhase = .failed
                    let message = self.message(for: result)
                    self.flash = .failed(message)
                    self.recordHistory(ok: false, note: message)
                }
            }
        }
        return true
    }

    /// 把 helper 报回来的错误码翻成**用户当前界面语言**的文案。
    ///
    /// helper 跑在 root 环境下,它的语言跟用户的不一定一样 ——
    /// 所以它只报码,文案在这儿翻。
    private func message(for result: WriteHelper.Result) -> String {
        // 喊停是特殊的一半:盘写了一半,得说清楚它现在是坏的。
        if result.cancelled { return L.t("err.cancelPartial") }
        let key = "err." + result.code
        let text = L.t(key)
        return result.detail.isEmpty ? text : "\(text)(\(result.detail))"
    }

    /// 压缩包?本应用不解压。
    private func isCompressed(_ name: String) -> Bool {
        hasCompressedExtension(name)
    }

    var flashing: Bool { flash == .running }

    /// 写入过程中的进度更新 —— 跑在主 actor 上。
    private func updateFlashProgress(phase: WritePhase, written: UInt64, total: UInt64, instant: Double?) {
        flashPhase = phase
        flashWritten = written
        flashTotal = total
        flashProgress = total > 0 ? Double(written) / Double(total) : 0
        if let instant {
            flashSpeed = flashSpeed == 0 ? instant : (flashSpeed * 0.6 + instant * 0.4)
        }
    }

    /// 写入状态 —— MCP 的 `flash_status` 与界面的状态栏是同一个来源。
    /// 诊断信息 —— **用户拿去报 bug,或者自己分析**。
    ///
    /// **没有遥测**:这一段只在本机生成,发不发是用户自己的事。
    func diagnostics() -> String {
        var lines: [String] = []
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        lines.append("osiso \(version ?? "dev") · \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("错误: \(errorText.isEmpty ? "(无)" : errorText)")
        if let d = selectedDevice {
            lines.append("目标: \(d.path) · \(d.model) · \(d.sizeText) · 卷名 \(d.volumeName ?? "-")")
        } else {
            lines.append("目标: (未选)")
        }
        if let i = chosen {
            lines.append("镜像: \(i.fileName) · \(Fmt.size(i.size))")
        } else {
            lines.append("镜像: (未选)")
        }
        lines.append("阶段: \(flashPhase.rawValue) · 校验: \(flashVerified ? "已校验" : "未校验")")
        return lines.joined(separator: "\n")
    }

    func flashStatus() -> [String: Any] {
        [
            "flashing": flashing,
            "progress": flashProgress,
            "percent": Int(flashProgress * 100),
            "status": status,
            "error": errorText,
            "device": selectedDevice?.path ?? "",
            "image": chosen?.fileName ?? "",
            "written": flashWritten,
            "total": flashTotal,
            // 写到哪一步了 —— 写 / 落盘 / 校验 是三件事。
            "phase": flashPhase.rawValue,
            // 能不能开烧 —— agent 该先问这个,而不是点了没反应。
            "ready": readyToBurn,
            "not_ready_reason": notReadyReason ?? "",
            // **校验真的跑了吗** —— 没跑就不能说成功。
            "verified": flashVerified,
            // 目标盘有没有被模型层挡住 —— agent 看到的跟界面看到的是同一份。
            "target_issue": targetIssue?.key ?? "",
        ]
    }

    // MARK: 历史

    private func recordHistory(ok: Bool, note: String? = nil) {
        guard let img = chosen, let dev = selectedDevice else { return }
        let entry = HistoryEntry(
            date: Date(),
            image: img.fileName,
            imageSize: img.size,
            sha256: img.sha256,
            device: dev.path,
            deviceModel: dev.model,
            deviceSize: dev.sizeBytes,
            ok: ok,
            note: note
        )
        history.insert(entry, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        Cache.saveHistory(history)
    }

    func clearHistory() {
        history.removeAll()
        Cache.saveHistory(history)
    }

    // MARK: 导航

    func go(_ page: Page) {
        self.page = page
        errorText = ""
    }

    func goHome() {
        page = .direct
        chosen = nil
        deviceIndex = nil
        check = .idle
        flash = .idle
        errorText = ""
    }

    /// 装一份演示目录 —— 给快照与 UI 测试用(不联网)。
    ///
    /// **装完要重算搜索结果** —— 目录换了,列表得跟着换。
    func loadDemoCatalog() {
        catalog.loadDemo()
        refreshSearch()
    }

    /// 把整条流程摆好 —— 给预览与截图用。
    ///
    /// 选中第一个镜像、第一个设备、状态停在"检查通过"。
    func loadDemoFlow() {
        loadDemoCatalog()
        loadDemoDevices()
        refreshCached()
        if let r = catalog.releases.first, let f = r.files.first {
            choose(release: r, file: f)
        }
        deviceIndex = 0
        check = .ok
    }

    /// 演示用的设备列表 —— 给快照与 UI 测试用(不碰真设备)。
    func loadDemoDevices() {
        devices = [
            Device(id: 0, path: "/dev/disk4", identifier: "disk4", model: "Samsung USB Drive",
                   sizeBytes: 68_719_476_736, bus: "USB", isInternal: false, isSystem: false),
            Device(id: 1, path: "/dev/disk2", identifier: "disk2", model: "Apple SDXC Reader",
                   sizeBytes: 137_438_953_472, bus: "USB", isInternal: false, isSystem: false),
        ]
    }

    /// UI 测试专用:把整条流程摆到**"可以按刻录"**的状态。
    ///
    /// 比 `loadDemoFlow()` 多一步:镜像得在缓存里,否则「刻录」按钮是灰的
    /// (按钮要求镜像已经准备好 —— 这是"装不下就别下"的同一条规矩)。
    ///
    /// 缓存目录由 `OSISO_HOME` 指到临时目录 —— 测试不该碰用户真的缓存。
    func loadUITestFlow() {
        loadDemoFlow()
        Cache.prepare()
        if let name = chosen?.fileName {
            let u = Cache.imageDir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: u.path) {
                try? Data(count: 1024).write(to: u)
            }
        }
        refreshCached()
    }

    // MARK: 演示数据 —— 给快照和文档用
    //
    // 只改"流程状态"(选了哪个镜像、哪个设备、进度到哪),
    // **不动目录** —— 目录由 bootstrap() 拉真的。

    func loadDemo() {
        loadDemoDevices()
        let img = ChosenImage(
            id: "demo",
            displayName: "ubuntu-24.04.5.1-desktop-amd64.iso",
            detail: "Ubuntu 24.04 LTS (Noble Numbat) · Desktop image",
            fileName: "ubuntu-24.04.5.1-desktop-amd64.iso",
            size: 6_250_332_160,
            sha256: "4da4a0c9b8a2e1f0c3d5e7a9b1c3d5e7f9a1b3c5d7e9f1a3b5c7d9e1f3a5b7c9d",
            urls: [],
            origin: .catalog
        )
        chosen = img
        deviceIndex = 0
        check = .ok
        // 假装正在写 —— 别真去动盘。
        flash = .running
        flashProgress = 0.42
        flashWritten = 2_625_139_507
        flashTotal = 6_250_332_160
        flashSpeed = 28_400_000
        status = L.t("chk.ready")
    }
}
