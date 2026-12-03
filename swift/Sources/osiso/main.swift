// osiso —— 入口。
//
//   osiso              正常启动(图形界面)
//   osiso --mcp        只跑 MCP 服务(stdio),不开窗口 —— 给 agent 用
//   osiso --snapshot   离屏渲染一张 PNG 就退出
//   osiso --page 库    直接开到某一页(home/library/local/history/device/check/flash)
//   osiso --uitest     UI 测试模式:状态定死,不联网、不碰真设备
//   osiso --write-helper ...  提权之后跑的那一段(见 WriteHelper)
//
// **给人用的那个应用不需要任何屏幕权限** —— MCP 只在显式带 `--mcp` 时才开,
// 界面用的是原生控件,没有截屏、没有录屏。

import Foundation
import AppKit
import SwiftUI

let arguments = CommandLine.arguments

// 提权之后的那个子命令 —— 只做一件事:把镜像写进一个指定的设备。
//
// 由 `WriteHelper` 用 `osascript do shell script ... with administrator
// privileges` 拉起来,所以它跑在 root 环境下。
// **不开窗口、不联网、不碰别的设备。**
//
// 这个分支必须在碰 AppKit 之前 —— 它是一个纯命令行子命令。
if let helperAt = arguments.firstIndex(of: "--write-helper") {
    var image = "", device = "", progress = "", result = "", cancel = ""
    var verify = true

    var i = helperAt + 1
    while i < arguments.count {
        let flag = arguments[i]
        let value = i + 1 < arguments.count ? arguments[i + 1] : ""
        switch flag {
        case "--image": image = value; i += 1
        case "--device": device = value; i += 1
        case "--progress": progress = value; i += 1
        case "--result": result = value; i += 1
        case "--cancel": cancel = value; i += 1
        case "--verify": verify = value != "0"; i += 1
        default: break
        }
        i += 1
    }

    exit(WriteHelper.runHelper(
        image: image, device: device,
        progressPath: progress, resultPath: result, cancelPath: cancel, verify: verify
    ))
}

/// 页面名 → 页面。只有两个大模块。
func pageFromName(_ name: String) -> FlasherModel.Page {
    switch name {
    case "library": return .library
    default: return .flow
    }
}

if arguments.contains("--mcp") {
    // 无 GUI 模式:只有 MCP 服务,状态机跑在后台。
    MCPServer.run()
    exit(0)
}

if arguments.contains("--snapshot") {
    // 顶层代码不在 main actor 上,但我们确实在主线程 —— assumeIsolated 说清楚这一点。
    let path = arguments.firstIndex(of: "--snapshot-out").map { i -> String in
        arguments.count > i + 1 ? arguments[i + 1] : "/tmp/osiso-swift.png"
    } ?? "/tmp/osiso-swift.png"

    let pageName = arguments.firstIndex(of: "--snapshot-page").map { i -> String in
        arguments.count > i + 1 ? arguments[i + 1] : "home"
    } ?? "home"

    let ok = MainActor.assumeIsolated {
        let model = FlasherModel()
        let downloads = DownloadCenter()
        model.catalog.loadDemo()
        model.loadDemo()
        return renderUI(model: model, downloads: downloads, page: pageFromName(pageName), to: path)
    }
    print(ok ? "wrote \(path)" : "渲染失败")
    exit(ok ? 0 : 1)
}

// 图形界面:--page 直接开到某一页,方便调试和截图。
if let i = arguments.firstIndex(of: "--page"), arguments.count > i + 1 {
    let target = pageFromName(arguments[i + 1])
    MainActor.assumeIsolated {
        AppLaunch.page = target
    }
}
if arguments.contains("--demo") {
    MainActor.assumeIsolated { AppLaunch.demo = true }
}
if arguments.contains("--uitest") {
    MainActor.assumeIsolated { AppLaunch.uitest = true }
}

OsiSoApp.main()
