#if DEBUG
import SwiftUI

// 各页的预览 —— 用 `#Preview` 就能在 Xcode 里看到,也能用
// `xcrun mcpbridge` 的 `RenderPreview` 渲成图(**不需要屏幕录制权限**)。
//
// 数据是造出来的:不联网、不碰真设备、不下东西。

@MainActor
private func previewModel(page: FlasherModel.Page = .direct) -> FlasherModel {
    let model = FlasherModel()
    model.isUITest = true
    model.loadDemoFlow()
    model.page = page
    return model
}

@MainActor
private func previewShell(_ page: FlasherModel.Page) -> some View {
    RootView(model: previewModel(page: page))
        .environment(DownloadCenter())
        .frame(width: 1080, height: 700)
        .background(Color.bg)
        .environment(\.colorScheme, .dark)
}

#Preview("刻录主流程") { previewShell(.direct) }

#Preview("镜像库") { previewShell(.library) }

#Preview("镜像库·下载") {
    let model = previewModel(page: .library)
    model.libraryTab = .downloads
    return RootView(model: model)
        .environment(DownloadCenter())
        .frame(width: 1080, height: 700)
        .background(Color.bg)
        .environment(\.colorScheme, .dark)
}

#Preview("镜像库·历史") {
    let model = previewModel(page: .library)
    model.libraryTab = .history
    return RootView(model: model)
        .environment(DownloadCenter())
        .frame(width: 1080, height: 700)
        .background(Color.bg)
        .environment(\.colorScheme, .dark)
}
#endif
