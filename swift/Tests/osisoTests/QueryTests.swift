import XCTest
@testable import osiso

/// 搜索的行为 —— 改条件之后,结果要跟着变。
@MainActor
final class QueryTests: XCTestCase {

    /// 重算搜索结果是**延后**的(150ms)—— 别挡着用户打字。
    /// 所以测试要等一下。
    private func settle() async {
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    func testChangingTheQueryNarrowsTheResults() async {
        let model = FlasherModel()
        model.loadDemoCatalog()
        model.refreshCached()
        await settle()

        let all = model.groups.reduce(0) { $0 + $1.files.count }
        XCTAssertGreaterThan(all, 0, "演示目录里应该有东西")

        model.searchText = "openbsd"
        await settle()

        let hit = model.groups.reduce(0) { $0 + $1.files.count }
        XCTAssertGreaterThan(hit, 0, "搜 openbsd 应该有结果")
        XCTAssertLessThan(hit, all, "搜 openbsd 之后结果应该变少")
        XCTAssertTrue(
            model.groups.allSatisfy { $0.release.distro == "openbsd" },
            "剩下的应该全是 openbsd"
        )
    }

    func testDistroFilterWorks() async {
        let model = FlasherModel()
        model.loadDemoCatalog()
        model.distroFilter = ["debian"]
        await settle()
        XCTAssertTrue(model.groups.allSatisfy { $0.release.distro == "debian" })
    }
}
