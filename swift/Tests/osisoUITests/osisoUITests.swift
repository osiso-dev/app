//  osiso 的界面测试(XCUITest)。
//
//  这套测试**不需要屏幕录制权限** —— XCUITest 驱动的是自己的进程,
//  不问系统"屏幕上现在长什么样"。所以它在 CI 与远程会话里都能跑。
//
//  应用以 `--uitest` 启动:状态定死 —— 不联网、不碰真设备、不下东西。
//  于是测试跑的是真实的界面与真实的代码路径,只是把外部世界固定住了。
//
//  **缓存目录指到临时目录**(OSISO_HOME)—— 测试不该碰用户真的缓存。

import XCTest

final class osisoUITests: XCTestCase {

    /// 测试专用的缓存根目录 —— 每个测试一个,跑完就删。
    private var home: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("osiso-uitest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment["OSISO_HOME"] = home.path
        app.launch()
        app.activate()          // 让应用成为前台 —— 否则按键进不了它的文本框
        return app
    }

    // MARK: 顶栏

    func testTopBarHasFlowAndLibrary() {
        let app = launch()
        XCTAssertTrue(app.buttons["tab.library"].waitForExistence(timeout: 10),
                      "顶栏要有「镜像库」")

        // 进到镜像库之后,顶栏要有一个「回流程」的入口。
        app.buttons["tab.library"].click()
        XCTAssertTrue(app.buttons["tab.direct"].waitForExistence(timeout: 10),
                      "镜像库页顶栏要有回流程的入口")
    }

    // MARK: 镜像库

    func testLibraryListsImages() {
        let app = launch()
        app.buttons["tab.library"].click()

        let search = app.textFields["library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10), "镜像库要有搜索框")

        // 目录是定死的 —— 应该有这几个镜像
        XCTAssertTrue(app.buttons["library.row.desktop-amd64.iso"].waitForExistence(timeout: 10),
                      "列表里要有 Ubuntu 的桌面版")
        XCTAssertTrue(app.buttons["library.row.live-server-amd64.iso"].exists,
                      "列表里要有 Ubuntu 的服务器版")
    }

    func testFilterNarrowsResults() {
        let app = launch()
        app.buttons["tab.library"].click()

        let row = app.buttons["library.row.desktop-amd64.iso"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        // 点发行版 chip「Debian」→ 列表里不该再有 Ubuntu
        app.buttons["library.chip.debian"].click()

        XCTAssertTrue(app.buttons["library.row.netinst-amd64.iso"].waitForExistence(timeout: 10),
                      "筛到 Debian 就该看到 Debian 的镜像")
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.buttons["library.row.desktop-amd64.iso"])
        wait(for: [gone], timeout: 10)
    }

    // MARK: 整条流程

    func testFlowListsTheDevices() {
        let app = launch()
        // 演示流程默认选中了第一块盘 —— 它的标识是 "sel" 那个。
        XCTAssertTrue(app.buttons["drive.sel./dev/disk4"].waitForExistence(timeout: 10),
                      "流程里应该列出演示设备,并且默认选中第一块")
        XCTAssertTrue(app.buttons["drive.row./dev/disk2"].exists, "两块演示设备都要在")
    }

    func testPickingADeviceSelectsIt() {
        let app = launch()
        let row = app.buttons["drive.row./dev/disk2"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()

        // 选中的那一行换个标识 —— "选中了没有"是可以测的。
        XCTAssertTrue(app.buttons["drive.sel./dev/disk2"].waitForExistence(timeout: 5),
                      "点过的设备应该变成选中状态")
    }

    // MARK: 防呆 —— 破坏性写入之前一定要问一次

    func testBurnAsksForConfirmationBeforeWriting() {
        let app = launch()

        let burn = app.buttons["flow.burn"]
        XCTAssertTrue(burn.waitForExistence(timeout: 10), "流程里要有「刻录」按钮")
        XCTAssertTrue(burn.isEnabled, "条件都满足了,刻录按钮应该能点")

        burn.click()

        // **这是最要紧的一条:破坏性写入之前一定要确认。**
        XCTAssertTrue(app.buttons["cf.confirm"].waitForExistence(timeout: 5),
                      "点刻录必须先弹确认框")
        XCTAssertTrue(app.buttons["cf.cancel"].exists, "确认框里要有取消")

        // 取消 —— 什么都不该发生。
        app.buttons["cf.cancel"].click()
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.buttons["cf.confirm"])
        wait(for: [gone], timeout: 5)
    }
}
