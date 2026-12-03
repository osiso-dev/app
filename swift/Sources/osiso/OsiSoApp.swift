import SwiftUI
import AppKit

/// 启动时传进来的参数(比如 `--page library`)。
enum AppLaunch {
    @MainActor static var page: FlasherModel.Page = .direct
    /// 塞演示数据 —— 给截图和文档用。
    @MainActor static var demo = false
    /// UI 测试模式:不联网、不碰真设备,状态全是定死的。
    @MainActor static var uitest = false
}

/// macOS 应用。
///
/// 入口在 `main.swift`:带 `--mcp` 就只跑 MCP 服务(无窗口),
/// 带 `--snapshot` 就渲染一张 PNG 就退出,否则是正常的图形界面。
struct OsiSoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @State private var downloads = DownloadCenter()
    @State private var model = FlasherModel()
    let langBox = LangBox.shared

    var body: some Scene {
        WindowGroup("osiso") {
            RootView(model: model)
                .environment(downloads)
                .frame(minWidth: 980, minHeight: 640)
                .preferredColorScheme(.dark)
                // 换语言就把整棵树重建一次 —— 不用给每个视图挂观察者。
                .id(langBox.lang)
                .task {
                    // 先切页,再拉数据 —— 目录从网上来,可能慢好几秒,
                    // 界面不能干等着。
                    if AppLaunch.page != .direct { model.go(AppLaunch.page) }
                    if AppLaunch.uitest {
                        // UI 测试:状态定死 —— 不联网、不碰真设备、不下东西。
                        model.isUITest = true
                        model.loadUITestFlow()
                    } else {
                        await model.bootstrap()
                        // 听设备的插拔 —— 插上盘不用手动点刷新。
                        model.watchDevices()
                        // 演示数据放在 bootstrap 之后 —— 否则真设备列表会把演示设备冲掉。
                        if AppLaunch.demo {
                            model.loadDemo()
                            downloads.injectDemo(
                                id: model.chosen?.fileName ?? "demo.iso",
                                received: 3_180_000_000, total: 6_250_332_160,
                                active: 4, speed: 18_400_000
                            )
                            // 正在下,就不能同时显示"校验通过"。
                            model.check = .downloading
                        }
                    }
                    // 直接开到镜像库的话,先选上第一条 —— 右边详情栏空着不好看。
                    if AppLaunch.page == .library, model.selectedFileID == nil,
                       let r = model.catalog.releases.first, let f = r.files.first {
                        model.selectedReleaseID = r.id
                        model.selectedFileID = f.id
                    }
                }
        }
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .defaultSize(width: 1120, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

/// 把窗口放到当前屏幕中间。
///
/// SwiftUI 自己摆的窗口有时会落在负坐标(屏幕外)—— 多显示器 + 无焦点上下文时
/// 会这样。烧录工具的窗口跑在屏幕外是很糟的体验,所以自己摆。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { Self.bringToFront() }
        // SwiftUI 的窗口是**稍后**才建的 —— 那一刻 `NSApp.windows` 里可能
        // 一个都没有。所以盯着前几秒,窗口一出现就把它挪到主屏。
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
            tries += 1
            DispatchQueue.main.async { Self.bringToFront() }
            if tries > 30 { timer.invalidate() }
        }
    }

    /// 窗口是 SwiftUI 建的,`applicationDidFinishLaunching` 那会儿可能还不存在 ——
    /// 所以再等一次「变成活动」的时候收拾一遍。
    func applicationDidBecomeActive(_ notification: Notification) {
        DispatchQueue.main.async { Self.bringToFront() }
    }

    /// 把窗口挪到主屏幕中间,并让它成为前台。
    ///
    /// **别让它开在屏幕外** —— 多显示器机器上,系统记住的窗口坐标可能属于
    /// 另一块屏(本机实测窗口开在 y = -921,整个在屏幕外)。
    /// 窗口在屏幕外的话,人看不见,自动化的按键也送不到它那儿。
    private static func bringToFront() {
        guard let screen = targetScreen() else { return }
        let visible = screen.visibleFrame
        for window in NSApp.windows {
            // **别记住窗口位置** —— macOS 会在启动后把上次的位置恢复回来,
            // 把我挪好的地方又覆盖掉(本机实测窗口被恢复到 y = -921 的屏幕外)。
            window.setFrameAutosaveName("")
            let frame = window.frame
            let offscreen = !visible.intersects(frame)
                || frame.origin.x < visible.minX - 1
                || frame.origin.y < visible.minY - 1
            if offscreen {
                let to = NSPoint(x: visible.midX - frame.width / 2,
                                 y: visible.midY - frame.height / 2)
                window.setFrameOrigin(to)
            }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 该把窗口放在哪块屏上。
    ///
    /// **不能用 `NSScreen.main`** —— 它跟着 key window 走,
    /// 而 key window 恰恰就在那块"屏外"的屏上,于是永远判成"没出界"。
    /// 用鼠标所在的那块屏,没有就退回主屏。
    private static func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let s = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return s
        }
        return NSScreen.screens.first ?? NSScreen.main
    }
}

// MARK: - 根视图

/// 应用外壳 —— **一条顶栏 + 一块内容**。
///
/// 原来那条 208px 的侧边导轨拿掉了:主流程(Etcher 式三步)是应用的主体,
/// 不该被一列导航占着半边屏幕。导航改成**顶栏上的页签** ——
///
/// - 页签紧挨着 logo:那是主导航该在的位置,而不是右上角一个不起眼的按钮;
/// - 三个页签:直出 / 多镜像 / 镜像库。
struct RootView: View {
    let model: FlasherModel
    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            Divider().overlay(Color.line)
            switch model.page {
            case .direct:
                FlashFlowView(model: model)
            case .multi:
                MultiFlowView(model: model)
            case .library:
                LibraryView(model: model, mode: .page)
            }
        }
        .frame(minWidth: 1000, minHeight: 660)
        .background(Color.bg)
        .onAppear { model.downloads = downloads }
    }
}

/// 顶栏 —— logo + **页签** + 语言。
struct TopBar: View {
    let model: FlasherModel

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 7) {
                Text("◆").font(.system(size: 13)).foregroundColor(Color.accent)
                Text("osiso").font(.system(size: 15, weight: .bold)).foregroundColor(Color.ink)
            }

            // 页签 —— 紧挨着 logo。主导航就该在这儿。
            HStack(spacing: 4) {
                ForEach(FlasherModel.Page.allCases.sorted { $0.order < $1.order }, id: \.self) { page in
                    TabButton(
                        title: L.t(page.key),
                        icon: page.icon,
                        active: model.page == page
                    ) {
                        model.go(page)
                    }
                    .accessibilityIdentifier("tab.\(page)")
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.bg.opacity(0.6)))

            Spacer()

            Menu {
                ForEach(L.available, id: \.0) { code, name in
                    Button {
                        LangBox.shared.lang = code
                    } label: {
                        if LangBox.shared.lang == code {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            } label: {
                Image(systemName: "globe")
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink2)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("top.language")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Color.panel)
    }
}

/// 一个页签。
struct TabButton: View {
    let title: String
    let icon: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
            }
            .foregroundColor(active ? Color.ink : Color.ink3)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(active ? Color.cardActive : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(active ? Color.line : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 离屏渲染

/// 把界面渲染成 PNG。
///
/// `ImageRenderer` 走 SwiftUI 自己的渲染路径 —— 不开窗口、不截屏、
/// **不需要屏幕录制权限**。
///
/// 注意:它**画不出 ScrollView 的内容**,AppKit 控件(文本框、下拉、开关)
/// 会变成黄底 🚫 —— 所以离屏快照只能看个大概,真验收用 `scripts/shot.sh`。
@MainActor
func renderUI(model: FlasherModel, downloads: DownloadCenter, page: FlasherModel.Page, to path: String) -> Bool {
    model.page = page
    let view = RootView(model: model)
        .environment(downloads)
        .frame(width: 1080, height: 700)
        .background(Color.bg)
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage else { return false }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    do {
        try data.write(to: URL(fileURLWithPath: path))
        return true
    } catch {
        return false
    }
}
