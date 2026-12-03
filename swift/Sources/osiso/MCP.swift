import Foundation
import SwiftUI
import AppKit

/// 应用内置的 MCP 服务(stdio 传输)。
///
/// **为什么应用自己带 MCP,而不是让 agent 去"点屏幕":**
///
/// - agent 跟应用的状态机说话,走的是**应用自己的逻辑** —— 不是模拟点击,
///   所以按钮的判定(比如"系统盘不能写"、"U 盘装不下")也一并生效;
/// - 要看界面长什么样,是**应用自己**把视图离屏渲染成 PNG(`render_ui`),
///   走应用自己的渲染路径 —— **不需要屏幕录制权限**;
/// - 给人用的那个应用,一行 MCP 代码都不受影响:MCP 只在 `--mcp` 启动时开。
///
/// **它测的是模型,不是界面** —— 真界面测试是苹果自己那套(XCUITest)。
///
/// 协议:MCP over stdio = 换行分隔的 JSON-RPC 2.0。
struct MCPServer {

    let model: FlasherModel
    let downloads: DownloadCenter

    // MARK: - 入口

    /// 无 GUI 模式:跑一个不带窗口的 NSApplication(要主 run loop 喂
    /// URLSession 与主 actor),MCP 的读循环放后台线程。
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)   // 不进 Dock、不抢焦点

        let model = MainActor.assumeIsolated { FlasherModel() }
        let downloads = MainActor.assumeIsolated { DownloadCenter() }
        // **模型得知道下载中心是谁** —— 检查(选完镜像跑一遍)要用它。
        // 以前没给,于是 MCP 这条路上的检查从来跑不起来。
        MainActor.assumeIsolated { model.downloads = downloads }

        let server = MCPServer(model: model, downloads: downloads)
        DispatchQueue.global(qos: .userInitiated).async {
            server.readLoop()
        }
        // 目录得先拉下来,不然 search_images 永远是空的。
        Task { @MainActor in
            await model.bootstrap()
        }
        app.run()
    }

    // MARK: - 主循环

    private func readLoop() {
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = message["method"] as? String
            else { continue }

            let id = message["id"]

            switch method {
            case "initialize":
                reply(id, result: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "osiso", "version": "0.2.0"],
                ])

            case "notifications/initialized":
                break  // 通知,不用回

            case "tools/list":
                reply(id, result: ["tools": toolDefinitions()])

            case "tools/call":
                let params = message["params"] as? [String: Any] ?? [:]
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let (text, isError) = call(name: name, args: args)
                reply(id, result: [
                    "content": [["type": "text", "text": text]],
                    "isError": isError,
                ])

            case "ping":
                reply(id, result: [:])

            default:
                if id != nil {
                    replyError(id, code: -32601, message: "未知方法 \(method)")
                }
            }
        }
    }

    // MARK: - 主 actor 跳转

    /// 把一段代码丢到主 actor 上同步执行。
    ///
    /// 模型是 `@MainActor` 的,而 MCP 的读循环在后台线程 —— 工具调用必须
    /// 回到主线程,否则改的是另一份状态。
    private func onMain<T>(_ body: @escaping @MainActor () -> T) -> T {
        var result: T!
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            result = body()
            sem.signal()
        }
        sem.wait()
        return result
    }

    /// 等镜像目录拉下来 —— 目录是异步拉的,工具调用可能比它先到。
    private func waitForCatalog(_ timeout: Double = 30) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if onMain({ !model.catalog.releases.isEmpty }) { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    // MARK: - 工具

    private func toolDefinitions() -> [[String: Any]] {
        func tool(_ name: String, _ desc: String, _ props: [String: Any] = [:]) -> [String: Any] {
            [
                "name": name,
                "description": desc,
                "inputSchema": ["type": "object", "properties": props],
            ]
        }
        let indexProp: [String: Any] = ["type": "integer", "description": "下标"]
        return [
            tool("list_devices", "列出可写的块设备(内置盘不列;系统盘会标出来且不可选)"),
            tool("select_device", "选中一个设备(下标来自 list_devices)", ["index": indexProp]),
            tool("pick_image", "设定一个本地镜像文件(给绝对路径)", [
                "path": ["type": "string", "description": "镜像文件的绝对路径"],
            ]),
            tool("search_images", "搜镜像目录:关键词、发行版、架构、地区", [
                "query": ["type": "string", "description": "关键词,例如 ubuntu / 24.04 / server"],
                "distro": ["type": "string", "description": "发行版,例如 ubuntu / debian"],
                "arch": ["type": "string", "description": "架构,例如 amd64 / arm64"],
                "region": ["type": "string", "description": "cn 或 global,决定优先用哪个源"],
                "limit": ["type": "integer", "description": "最多返回几条,默认 30"],
            ]),
            tool("select_image", "从镜像目录里选一个(用 search_images 返回的 id)", [
                "id": ["type": "string", "description": "形如 ubuntu-24.04/desktop-amd64"],
            ]),
            tool("download_image", "把选中的镜像下载到缓存(立刻返回;进度用 download_status 查)"),
            tool("download_status", "下载状态:进度、速度、错误"),
            tool("list_cached", "列出缓存里已经下载好的镜像"),
            tool("list_history", "列出烧录历史"),
            tool("check_fit", "看镜像装不装得下选中的设备"),
            tool("start_flash", "开始把镜像写进选中的设备(立刻返回;进度用 flash_status 查)"),
            tool("cancel_flash", "喊停正在进行的写入 —— 插错盘时的补救"),
            tool("flash_status", "写入状态:进度百分比、当前状态、错误、有没有校验过"),
            tool("render_ui", "把当前界面离屏渲染成 PNG(应用自己渲染,不需要屏幕权限)", [
                "path": ["type": "string", "description": "输出路径,默认 /tmp/osiso-ui.png"],
                "page": ["type": "string", "description": "home / library / local / history / device / check / flash"],
            ]),
        ]
    }

    private func call(name: String, args: [String: Any]) -> (String, Bool) {
        switch name {
        case "list_devices":
            let list = onMain { () -> [[String: Any]] in
                model.refreshDevicesNow()
                return model.devices.map {
                    ["id": $0.id, "path": $0.path, "model": $0.model,
                     "size": $0.sizeBytes, "size_text": $0.sizeText,
                     "bus": $0.bus, "is_system": $0.isSystem,
                     // 防呆的判定也报出来 —— agent 看到的跟界面看到的是同一份。
                     "writable": $0.writable, "is_read_only": $0.isReadOnly,
                     "is_removable": $0.isRemovable, "is_virtual": $0.isVirtual,
                     "is_large": $0.isLarge, "mountpoints": $0.mountpoints]
                }
            }
            return (json(list), false)

        case "select_device":
            guard let i = args["index"] as? Int else { return ("缺少 index", true) }
            let err = onMain { () -> String in
                model.selectDevice(i)
                return model.errorText
            }
            return (err.isEmpty ? "已选中 \(i)" : err, !err.isEmpty)

        case "pick_image":
            guard let path = args["path"] as? String else { return ("缺少 path", true) }
            let (ok, err) = onMain { () -> (Bool, String) in
                model.chooseLocal(url: URL(fileURLWithPath: path))
                return (model.chosen != nil, model.errorText)
            }
            return (ok ? "已设定 \(path)" : (err.isEmpty ? "没选成" : err), !ok)

        case "search_images":
            waitForCatalog()
            let list = onMain { () -> [[String: Any]] in
                var q = CatalogQuery()
                q.text = args["query"] as? String ?? ""
                if let d = args["distro"] as? String, !d.isEmpty { q.distros = [d] }
                if let a = args["arch"] as? String, !a.isEmpty { q.arch = a }
                if let r = args["region"] as? String { q.region = Region(rawValue: r) ?? .china }
                let limit = args["limit"] as? Int ?? 30
                let groups = model.catalog.search(q, cached: Cache.cachedNames(), lang: L.catalogLang)
                var out: [[String: Any]] = []
                for g in groups {
                    for f in g.files {
                        if out.count >= limit { break }
                        out.append([
                            "id": "\(g.release.id)/\(f.id)",
                            "distro": g.release.distro,
                            "release": g.release.release,
                            "name": f.name.text(L.catalogLang),
                            "file": f.fileName,
                            "size": f.size,
                            "size_text": Fmt.size(f.size),
                            "arch": f.arch,
                            "sha256": f.sha256,
                            "urls": g.release.urls(for: f, preferCN: q.region == .china),
                        ])
                    }
                }
                return out
            }
            return (json(list), false)

        case "select_image":
            guard let id = args["id"] as? String else { return ("缺少 id", true) }
            waitForCatalog()
            let (ok, err) = onMain { () -> (Bool, String) in
                let parts = id.split(separator: "/").map(String.init)
                guard parts.count == 2,
                      let r = model.catalog.releases.first(where: { $0.id == parts[0] }),
                      let f = r.files.first(where: { $0.id == parts[1] }) else {
                    return (false, "目录里没有 \(id)")
                }
                model.choose(release: r, file: f)
                return (true, "")
            }
            return (ok ? "已选中 \(id)" : err, !ok)

        case "download_image":
            let (ok, msg) = onMain { () -> (Bool, String) in
                guard let img = model.chosen else { return (false, "先选一个镜像") }
                model.runCheck(downloads: downloads)
                return (true, "已排队:\(img.displayName)")
            }
            return (ok ? msg : msg, !ok)

        case "download_status":
            let st = onMain { () -> [String: Any] in
                guard let img = model.chosen, let item = downloads.item(img.fileName) else {
                    return ["state": "idle"]
                }
                return [
                    "state": "\(item.phase)",
                    "received": item.received,
                    "total": item.total,
                    "percent": Fmt.percent(item.received, item.total),
                    "speed": Int(item.speed),
                    "active": item.active,
                    "peak_active": item.peakActive,
                    "error": item.error ?? "",
                ]
            }
            return (json(st), false)

        case "list_cached":
            let list = onMain { () -> [[String: Any]] in
                model.refreshCached()
                return model.cached.map {
                    ["file": $0.name, "size": $0.size, "path": $0.url.path]
                }
            }
            return (json(list), false)

        case "list_history":
            let list = onMain { () -> [[String: Any]] in
                model.history.map {
                    ["date": Fmt.date($0.date), "image": $0.image,
                     "device": $0.device, "ok": $0.ok, "note": $0.note ?? ""]
                }
            }
            return (json(list), false)

        case "check_fit":
            let st = onMain { () -> [String: Any] in
                guard let img = model.chosen else { return ["error": "先选一个镜像"] }
                guard let dev = model.selectedDevice else { return ["error": "先选一个设备"] }
                return [
                    "image": img.fileName,
                    "image_size": img.size,
                    "device": dev.path,
                    "device_size": dev.sizeBytes,
                    "fits": model.fits,
                    "shortfall": model.shortfall,
                ]
            }
            return (json(st), false)

        case "start_flash":
            let (ok, err) = onMain { () -> (Bool, String) in
                let r = model.startFlash()
                return (r, model.errorText)
            }
            return (ok ? "开始写入" : err, !ok)

        case "cancel_flash":
            let msg = onMain { () -> String in
                guard model.flashing else { return "没有正在进行的写入" }
                model.cancelFlash()
                return "已喊停"
            }
            return (msg, false)

        case "flash_status":
            let st = onMain { model.flashStatus() }
            return (json(st), false)

        case "render_ui":
            let path = (args["path"] as? String) ?? "/tmp/osiso-ui.png"
            let pageName = (args["page"] as? String) ?? "home"
            let ok = onMain { () -> Bool in
                let page: FlasherModel.Page = {
                    switch pageName {
                    case "library": return .library
                    default: return .direct
                    }
                }()
                return renderUI(model: model, downloads: downloads, page: page, to: path)
            }
            return (ok ? "已渲染到 \(path)" : "渲染失败", !ok)

        default:
            return ("未知工具 \(name)", true)
        }
    }

    // MARK: - JSON-RPC

    private func reply(_ id: Any?, result: [String: Any]) {
        guard let id else { return }
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func replyError(_ id: Any?, code: Int, message: String) {
        guard let id else { return }
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func write(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let line = String(data: data, encoding: .utf8)
        else { return }
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let s = String(data: data, encoding: .utf8)
        else { return "[]" }
        return s
    }
}
