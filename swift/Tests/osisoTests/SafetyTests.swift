//  防呆的判定 —— 单元测试。
//
//  这些是**不可逆操作的闸门**,所以要有测试守着:
//  界面可以改,这几条不能改(见 AGENTS.md 的"内核契约")。
//
//  跑:swift test   或   xcodebuild test -only-testing:osisoTests

import XCTest
@testable import osiso

final class SafetyTests: XCTestCase {

    // MARK: - 目标盘能不能烧

    /// 造一块盘,只把关心的几个开关拧一拧。
    private func makeDevice(
        id: Int = 0,
        size: UInt64 = 64_000_000_000,
        isInternal: Bool = false,
        isSystem: Bool = false,
        isReadOnly: Bool = false,
        isVirtual: Bool = false,
        mountpoints: [String] = []
    ) -> Device {
        Device(
            id: id, path: "/dev/disk\(id)", identifier: "disk\(id)",
            model: "Test Drive", sizeBytes: size, bus: "USB",
            isInternal: isInternal, isSystem: isSystem,
            isReadOnly: isReadOnly, isRemovable: true, isVirtual: isVirtual,
            mountpoints: mountpoints, partitionTableType: "gpt"
        )
    }

    func testExternalWritableDriveIsAllowed() {
        let d = makeDevice()
        XCTAssertTrue(d.writable, "外接的可写盘当然能烧")
    }

    func testSystemDriveIsNeverWritable() {
        XCTAssertFalse(makeDevice(isSystem: true).writable, "系统盘永远不做目标")
    }

    func testInternalDriveIsNeverWritable() {
        XCTAssertFalse(makeDevice(isInternal: true).writable, "内置盘永远不做目标")
    }

    func testReadOnlyDriveIsNeverWritable() {
        XCTAssertFalse(makeDevice(isReadOnly: true).writable, "只读盘写不进去,别让人试")
    }

    func testVirtualDriveIsNeverWritable() {
        XCTAssertFalse(makeDevice(isVirtual: true).writable,
                       "磁盘映像与 APFS 合成容器不是真盘")
    }

    /// 大盘阈值 —— Etcher 用的是 128GB。
    func testLargeDriveHeuristic() {
        XCTAssertFalse(makeDevice(size: 127_000_000_000).isLarge)
        XCTAssertTrue(makeDevice(size: 129_000_000_000).isLarge)
    }

    // MARK: - 选盘时的拒绝

    @MainActor
    func testSelectDeviceRefusesBadDrives() {
        let model = FlasherModel()
        model.devices = [
            makeDevice(id: 0, isReadOnly: true),
            makeDevice(id: 1, isSystem: true),
            makeDevice(id: 2, isVirtual: true),
            makeDevice(id: 3),
        ]

        model.selectDevice(0)
        XCTAssertNil(model.deviceIndex, "只读盘不能被选中")
        XCTAssertFalse(model.errorText.isEmpty, "要说明为什么不能选")

        model.selectDevice(1)
        XCTAssertNil(model.deviceIndex, "系统盘不能被选中")

        model.selectDevice(2)
        XCTAssertNil(model.deviceIndex, "虚拟盘不能被选中")

        model.selectDevice(3)
        XCTAssertEqual(model.deviceIndex, 3, "好盘当然要能选中")
        XCTAssertTrue(model.errorText.isEmpty)
    }

    @MainActor
    func testTargetIssueReportsWhyADriveIsRefused() {
        let model = FlasherModel()
        model.devices = [makeDevice(id: 0, isReadOnly: true)]
        model.deviceIndex = 0
        XCTAssertEqual(model.targetIssue, .readOnly)

        model.devices = [makeDevice(id: 0, isSystem: true)]
        model.deviceIndex = 0
        XCTAssertEqual(model.targetIssue, .system)
    }

    // MARK: - 源就在目标盘上

    @MainActor
    func testSourceOnTheTargetDriveIsRefused() {
        let model = FlasherModel()
        model.devices = [makeDevice(id: 0, mountpoints: ["/Volumes/USB"])]
        model.deviceIndex = 0

        // 本地文件:detail 是目录,fileName 是文件名 —— 拼起来才是完整路径。
        model.chosen = ChosenImage(
            id: "local:/Volumes/USB/x.iso", displayName: "x.iso",
            detail: "/Volumes/USB", fileName: "x.iso",
            size: 1000, sha256: nil, urls: [], origin: .local)

        XCTAssertTrue(model.sourceIsOnDevice(model.devices[0]),
                      "源在这个盘上,必须认出来 —— 烧它等于自毁")
        XCTAssertEqual(model.targetIssue, .containsSource)
    }

    @MainActor
    func testSourceElsewhereIsNotFlagged() {
        let model = FlasherModel()
        model.devices = [makeDevice(id: 0, mountpoints: ["/Volumes/USB"])]
        model.deviceIndex = 0

        model.chosen = ChosenImage(
            id: "local:/tmp/x.iso", displayName: "x.iso",
            detail: "/tmp", fileName: "x.iso",
            size: 1000, sha256: nil, urls: [], origin: .local)

        XCTAssertFalse(model.sourceIsOnDevice(model.devices[0]),
                       "源不在这个盘上,不该误判")
        XCTAssertNil(model.targetIssue)
    }

    /// `/Volumes/USBX` 不是 `/Volumes/USB` 里面 —— 前缀相同不等于在里面。
    func testPathInsideIsNotAPrefixMatch() {
        XCTAssertTrue(pathIsInside("/Volumes/USB", "/Volumes/USB/x.iso"))
        XCTAssertTrue(pathIsInside("/Volumes/USB", "/Volumes/USB/sub/x.iso"))
        XCTAssertFalse(pathIsInside("/Volumes/USB", "/Volumes/USBX/x.iso"))
        XCTAssertFalse(pathIsInside("/Volumes/USB", "/tmp/x.iso"))
        XCTAssertFalse(pathIsInside("/Volumes/USB", "/Volumes/USB"))
    }

    // MARK: - 压缩镜像

    /// 压缩包不解压 —— 写进去的是压缩流,盘起不来。
    /// 这种文件必须被拒绝,而不是"写成功"了事。
    func testCompressedImagesAreRecognised() {
        for name in ["x.iso.gz", "x.zip", "x.tar.xz", "x.IMG.ZIP"] {
            XCTAssertTrue(hasCompressedExtension(name), "\(name) 是压缩包")
        }
        for name in ["x.iso", "x.img", "x.raw", "x.bin"] {
            XCTAssertFalse(hasCompressedExtension(name), "\(name) 不是压缩包")
        }
    }

    // MARK: - 写盘的核心

    /// 写进去的东西必须跟镜像一模一样 —— 逐字节比。
    func testWriteProducesIdenticalBytes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("osiso-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 造一个有内容的"镜像"(不是全零 —— 全零比不出错位)。
        var bytes = [UInt8](repeating: 0, count: 3 * 1024 * 1024 + 12345)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ (i >> 8)) }
        let image = dir.appendingPathComponent("image.bin")
        try Data(bytes).write(to: image)

        let device = dir.appendingPathComponent("device.bin")
        FileManager.default.createFile(atPath: device.path, contents: Data())

        // 写 —— 这里写的是普通文件,不是块设备:
        // 逻辑完全一样(打开 → 写 → 落盘 → 读回 → 比对),只是不需要提权。
        try Disk.write(
            image: image,
            device: device.path,
            unmountFirst: false,
            verify: true
        ) { _, _, _ in }

        let got = try Data(contentsOf: device)
        XCTAssertEqual(got.count, bytes.count, "写进去的字节数必须跟镜像一样")
        XCTAssertEqual(got, Data(bytes), "写进去的内容必须跟镜像一模一样")
    }

    /// 校验不过就必须报错 —— 不能报成功。
    func testWriteFailsWhenVerificationDoesNotMatch() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("osiso-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = dir.appendingPathComponent("image.bin")
        try Data(repeating: 0xAB, count: 512 * 1024).write(to: image)

        // 目标是个**目录** —— 打开会失败。
        let device = dir.appendingPathComponent("not-a-device")
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try Disk.write(image: image, device: device.path, unmountFirst: false, verify: true) { _, _, _ in }
        ) { error in
            guard let e = error as? DiskError else {
                return XCTFail("应该是 DiskError,实际是 \(error)")
            }
            XCTAssertFalse(e.code.isEmpty, "错误必须有码 —— 提权之后靠码传话")
        }
    }

    // MARK: - 检查要真的跑起来

    /// **选完本地文件,检查必须跑过** —— 不然「刻录」永远按不动。
    ///
    /// 以前 `runCheck` 只有 MCP 调过,界面上没人调 ——
    /// 于是 check 一直停在 `.idle`,`startFlash` 直接拒绝,
    /// 而界面**什么都不显示**(errorText 只设不显示)。
    @MainActor
    func testChoosingALocalFileRunsTheCheck() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("osiso-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("x.img")
        try Data(repeating: 0, count: 4096).write(to: file)

        let model = FlasherModel()
        let dl = DownloadCenter()          // 强引用 —— model 那份是 weak
        model.downloads = dl
        model.devices = [makeDevice(id: 0)]
        model.deviceIndex = 0

        model.chooseLocal(url: file)

        XCTAssertEqual(model.check, .ok, "本地文件选完就该通过检查")
        XCTAssertTrue(model.readyToBurn, "本地文件 + 盘 → 刻录按钮必须是能按的")
    }

    // MARK: - 刻录按钮

    /// **选了本地文件,刻录按钮必须是能按的。**
    ///
    /// 曾经是按不动的,而且**不告诉你为什么** ——
    /// 因为按钮的判断用了「镜像在不在缓存里」,
    /// 而**本地选的文件从来不在缓存里**。
    @MainActor
    func testLocalImageMakesTheBurnButtonLive() {
        let model = FlasherModel()
        model.devices = [makeDevice(id: 0)]
        model.deviceIndex = 0
        model.chosen = ChosenImage(
            id: "local:/tmp/x.img", displayName: "x.img", detail: "/tmp",
            fileName: "x.img", size: 1000, sha256: nil, urls: [], origin: .local)
        model.check = .ok

        XCTAssertTrue(model.imageReady, "本地文件本来就在,不该等缓存")
        XCTAssertTrue(model.readyToBurn, "选了本地文件 + 盘,刻录按钮必须是能按的")
        XCTAssertNil(model.notReadyReason)
    }

    /// 镜像还没下好 —— 按钮不该能按,而且**要说清楚为什么**。
    @MainActor
    func testUndownloadedCatalogImageBlocksTheButtonWithAReason() {
        let model = FlasherModel()
        model.devices = [makeDevice(id: 0)]
        model.deviceIndex = 0
        model.chosen = ChosenImage(
            id: "debian/x", displayName: "x.iso", detail: "",
            fileName: "x.iso", size: 1000, sha256: nil,
            urls: [URL(string: "https://example.com/x.iso")!], origin: .catalog)
        model.check = .ok

        XCTAssertFalse(model.imageReady, "没下好的镜像不算准备好")
        XCTAssertFalse(model.readyToBurn)
        XCTAssertNotNil(model.notReadyReason, "不能让人对着一个按不动的按钮发呆")
    }

    // MARK: - 枚举不许卡死

    /// **枚举设备必须在有限时间内回来。**
    ///
    /// 曾经卡死过:`diskutil info` 在某些盘上(带 APFS 容器的 USB 盘)
    /// 会**永远不返回**,而枚举是在主线程上等的 ——
    /// 于是应用起不来,界面测试的宿主都连不上
    /// ("The test runner hung before establishing connection")。
    ///
    /// 现在的做法:枚举只用 `diskutil list -plist` 一次,其余问 DiskArbitration;
    /// 读管道还有看门狗。这个测试就是防它再犯。
    func testEnumerationCompletesPromptly() {
        let start = Date()
        let list = Disk.list()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 10, "枚举设备不该超过 10 秒(曾经卡死)")
        // 列出来的都该是能烧的盘 —— 不该有内置盘混进来。
        for d in list {
            XCTAssertFalse(d.isInternal, "\(d.identifier) 是内置盘,不该列出来")
        }
    }

    // MARK: - 目标盘的最后一道检查

    /// **绝不写分区** —— 契约里最硬的一条。
    /// 写分区会留下半张盘:前面是新的,后面是旧的,机器起不来也修不好。
    func testPartitionTargetsAreRefused() {
        for path in ["/dev/disk6s1", "/dev/disk3s1s1", "/dev/disk0s2"] {
            XCTAssertThrowsError(try Disk.assertSafeTarget(path), "\(path) 是分区,不该被接受") { error in
                XCTAssertEqual((error as? DiskError)?.code, "partitionTarget")
            }
        }
    }

    /// 整盘就该放行 —— 别把这道闸门做成"什么都拦"。
    func testWholeDiskNameIsAccepted() {
        // /dev/disk9 在这台机器上不存在 —— 查不到就放行(开写那步会自己失败)。
        XCTAssertNoThrow(try Disk.assertSafeTarget("/dev/disk9"))
    }
}
