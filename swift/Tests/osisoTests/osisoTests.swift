//  osiso 的单元测试。
//
//  这里测的是**算得对不对**,不是界面长什么样 ——
//  界面那部分归 XCUITest(Tests/osisoUITests)。
//
//  跑:swift test   或   xcodebuild test -only-testing:osisoTests

import XCTest
@testable import osiso

final class osisoTests: XCTestCase {

    // MARK: - 下载地址怎么算出来的
    //
    // 这一段是有来历的:目录的生成器曾经把**首个文件**的 URL 套给整个发行版,
    // 于是 cd-amd64 指向了 install80.iso。所以"地址是逐文件算出来的"这条规矩,
    // 得有测试守着。

    /// 造一份目录数据。
    private func makeRelease() -> CatalogRelease {
        CatalogRelease(
            id: "openbsd-8", distro: "openbsd", release: "8.0",
            name: LText(en: "OpenBSD 8.0", cn: "OpenBSD 8.0"),
            codename: nil, released: nil, eol: nil,
            homepage: nil, arch: ["amd64"],
            default: "official", cnDefault: "tuna",
            sources: [
                CatalogSource(
                    id: "official", region: "global",
                    name: LText(en: "OpenBSD CDN", cn: "OpenBSD CDN"),
                    base: "https://cdn.openbsd.org/pub/OpenBSD/%{release}/",
                    bases: nil, note: nil),
                CatalogSource(
                    id: "tuna", region: "cn",
                    name: LText(en: "TUNA", cn: "TUNA"),
                    base: "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/%{release}/",
                    bases: nil, note: nil),
            ],
            files: [
                CatalogFile(
                    id: "install-amd64", name: LText(en: "Install", cn: "安装"),
                    version: "8.0", arch: ["amd64"], path: "amd64/install80.iso",
                    size: 832_565_248,
                    sha256: String(repeating: "a", count: 64),
                    carriedBy: ["official", "tuna"],
                    urls: [:], url: nil, urlCN: nil),
                CatalogFile(
                    id: "cd-amd64", name: LText(en: "CD", cn: "CD"),
                    version: "8.0", arch: ["amd64"], path: "amd64/cd80.iso",
                    size: 12_034_048,
                    sha256: String(repeating: "b", count: 64),
                    carriedBy: ["official", "tuna"],
                    urls: [:], url: nil, urlCN: nil),
            ]
        )
    }

    func testEachFileGetsItsOwnURL() {
        let release = makeRelease()
        let install = release.files[0]
        let cd = release.files[1]

        let installURLs = release.urls(for: install, preferCN: true)
        let cdURLs = release.urls(for: cd, preferCN: true)

        XCTAssertEqual(installURLs.first,
                       "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/8.0/amd64/install80.iso")
        XCTAssertEqual(cdURLs.first,
                       "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/8.0/amd64/cd80.iso",
                       "cd80.iso 不能指向 install80.iso")
    }

    func testEveryURLEndsWithTheFilesOwnPath() {
        let release = makeRelease()
        for file in release.files {
            for u in release.urls(for: file, preferCN: true) {
                XCTAssertTrue(u.hasSuffix("/" + file.path),
                              "\(file.id) 的地址 \(u) 应以 /\(file.path) 结尾")
            }
        }
    }

    func testChinaRegionPrefersTheChineseMirror() {
        let release = makeRelease()
        let cd = release.files[1]
        XCTAssertTrue(release.urls(for: cd, preferCN: true)[0].contains("tuna.tsinghua"))
        XCTAssertTrue(release.urls(for: cd, preferCN: false)[0].contains("cdn.openbsd.org"))
    }

    func testTemplatePlaceholdersAreExpanded() {
        let release = makeRelease()
        let u = release.urls(for: release.files[0], preferCN: false)[0]
        XCTAssertFalse(u.contains("%{"), "占位符要展开:\(u)")
        XCTAssertTrue(u.contains("/8.0/"))
    }

    func testFileNameIsTheLastPathComponent() {
        let release = makeRelease()
        XCTAssertEqual(release.files[0].fileName, "install80.iso")
        XCTAssertEqual(release.files[1].fileName, "cd80.iso")
    }

    // MARK: - 搜索

    @MainActor
    func testSearchMatchesNameVersionAndArch() {
        let store = CatalogStore()
        store.loadDemo()

        let all = store.search(CatalogQuery(), cached: [], lang: "cn")
        XCTAssertFalse(all.isEmpty, "演示目录里应该有东西")

        // 关键词:发行版
        let ubuntu = store.search(CatalogQuery(text: "ubuntu"), cached: [], lang: "cn")
        XCTAssertTrue(ubuntu.allSatisfy { $0.release.distro == "ubuntu" })

        // 关键词:版本类型
        let server = store.search(CatalogQuery(text: "server"), cached: [], lang: "cn")
        XCTAssertFalse(server.isEmpty, "搜 server 应该有结果")

        // 关键词:代号
        let trixie = store.search(CatalogQuery(text: "trixie"), cached: [], lang: "cn")
        XCTAssertFalse(trixie.isEmpty, "搜 trixie 应该有结果")

        // 架构筛选
        let arm = store.search(CatalogQuery(arch: "arm64"), cached: [], lang: "cn")
        XCTAssertTrue(arm.flatMap(\.files).allSatisfy { $0.arch.contains("arm64") })

        // 多个词:每个都得命中
        let both = store.search(CatalogQuery(text: "ubuntu desktop"), cached: [], lang: "cn")
        XCTAssertTrue(both.allSatisfy { $0.release.distro == "ubuntu" })
    }

    @MainActor
    func testSearchWithNoMatchIsEmpty() {
        let store = CatalogStore()
        store.loadDemo()
        let none = store.search(CatalogQuery(text: "zzzz-不存在的东西"), cached: [], lang: "cn")
        XCTAssertTrue(none.isEmpty)
    }

    // MARK: - 格式化

    func testHumanSize() {
        XCTAssertEqual(Fmt.size(0), "0 B")
        XCTAssertEqual(Fmt.size(1024), "1.00 KB")
        XCTAssertEqual(Fmt.size(794_820_608), "758.00 MB")
        XCTAssertEqual(Fmt.size(6_250_332_160), "5.82 GB")
    }

    func testPercent() {
        XCTAssertEqual(Fmt.percent(0, 100), 0)
        XCTAssertEqual(Fmt.percent(50, 100), 50)
        XCTAssertEqual(Fmt.percent(100, 100), 100)
        XCTAssertEqual(Fmt.percent(5, 0), 0, "总量为 0 时不能除零")
    }

    // MARK: - 容量判断

    @MainActor
    func testFitNeedsThreeStates() {
        let model = FlasherModel()
        // 没选镜像、没选设备 —— "还不知道",不是"装不下"。
        XCTAssertNil(model.fit)
        XCTAssertFalse(model.fits)
        XCTAssertEqual(model.shortfall, 0)
    }

    @MainActor
    func testFitComparesExactBytes() {
        let model = FlasherModel()
        model.loadDemoDevices()
        model.deviceIndex = 0  // 64 GB 的 U 盘

        model.chosen = ChosenImage(
            id: "x", displayName: "x.iso", detail: "", fileName: "x.iso",
            size: 1_000_000_000, sha256: nil, urls: [], origin: .local)
        XCTAssertTrue(model.fits)
        XCTAssertEqual(model.shortfall, 0)

        model.chosen = ChosenImage(
            id: "y", displayName: "y.iso", detail: "", fileName: "y.iso",
            size: 100_000_000_000, sha256: nil, urls: [], origin: .local)
        XCTAssertFalse(model.fits)
        XCTAssertEqual(model.shortfall, 100_000_000_000 - 68_719_476_736)
    }

    // MARK: - 缓存目录

    func testCacheLivesUnderLocalCache() {
        let path = Cache.root.path
        XCTAssertTrue(path.contains(".local/cache/osiso"),
                      "缓存必须在 ~/.local/cache/osiso 下,实际是 \(path)")
        XCTAssertEqual(Cache.imageDir.lastPathComponent, "image")
        XCTAssertEqual(Cache.stateDir.lastPathComponent, "state")
    }

    func testCacheHonoursTheEnvironmentOverride() {
        // 这个测试只在有 OSISO_HOME 时有意义 —— 它读的是进程的环境。
        XCTAssertTrue(Cache.root.path.hasPrefix(
            ProcessInfo.processInfo.environment["OSISO_HOME"] ?? Cache.root.path))
    }
}
