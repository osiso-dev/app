# osiso — Tauri 版

**把系统镜像写进 U 盘。** Tauri v2:前端是纯静态 HTML/CSS/JS,后端是 Rust。
**Windows / Linux 的正式形态**(macOS 走 [Swift 版](../app-swift),原生得不一样)。

## 它能干什么

1. **选镜像** —— 从 [x-cmd/osiso](https://github.com/x-cmd/osiso) 的目录里搜
   (发行版、版本、文件名、架构、版本类型都能搜),挑中的镜像**直接下载**到本机,
   不用开浏览器。
2. **选设备** —— 只列外接盘;系统盘标出来并且拒写。
3. **检查** —— 先判断 **U 盘装不装得下**(装不下就不下载,白下几十 GB 没意义),
   然后分段并发下载(1/2/4 路可调)、断点续传、多源回退、下载完算 SHA-256 对账。
4. **刻录** —— 分块写 → flush → `sync`,再读回设备头部 1 MiB 比对。

## 内核契约

跟 macOS 版**行为完全一致** —— 换界面不换行为。

| 行为 | 规矩 |
| --- | --- |
| 哪些盘可选 | 内置盘不列;挂成系统盘的标出来并拒写 |
| 写什么 | **原始块设备**(`/dev/sdb`、`\\.\PhysicalDrive2`),绝不写分区 |
| 写入语义 | 分块写 → flush → `sync`;`sync` 回来之前不算写完 |
| 校验 | 读回设备头部 1 MiB,和镜像比对 |
| 失败 | 绝不能把没写成功的盘报成成功 |

## 下载源

**默认走中国区的镜像站**(TUNA、中科大),每个文件都列出了它能从哪些源下,
**点一下就把它排到最前面** —— 你挑的那个先用,它挂了再自动换下一个。
「自动挑最快源」是后面的事。

下载地址是**按「源的 base + 文件自己的 path」算出来的**,不是抄目录里的 `urls`
—— 目录那份曾经整个发行版都用错了同一个地址。

## 缓存

全在 `~/.local/cache/osiso/`:

```
image/        已经下载好的镜像
state/        下载断点(哪些字节段下好了)
catalog.json  目录的本地副本(断网时用)
history.json  烧录历史
```

**与 macOS 版共用同一份** —— 换版不用重下几十 GB。放在 `~/.local/cache` 而不是
`~/Library/Caches`,是因为后者会被系统定期清掉。
可以用 `OSISO_HOME` 改。

## 体积

| | |
| --- | --- |
| 二进制 | **3.1 MB** |
| `tar.xz` 打包 | **1.4 MB** |

macOS 上剩下的 3.1 MB 大头是 `objc2-web-kit` —— 大量生成的 WebKit 绑定。
`tauri` 的 default feature 里我们用不上的那几项
(`compression` / `common-controls-v6` / `dynamic-acl` / `x11` / `dbus`)
已经关掉,省了 165 KB。

## 装起来

macOS:

```sh
tar -xf pack/osiso-0.2.0-arm64.app.tar.xz
open osiso.app
```

Windows / Linux 用 `npx tauri build` 出来的安装包(`msi` / `deb` / `AppImage`)。
**没签名也没公证** —— macOS 上从浏览器下载的话要先去隔离标记:

```sh
xattr -dr com.apple.quarantine osiso.app
```

## 构建

```sh
npm install
npx tauri build            # 出 .app / .exe / .deb
./scripts/package.sh       # macOS 上打成 tar.xz
```

开发模式:`npm run dev`。

### Windows 上的写盘

`\\.\PhysicalDriveN` 要用 `GENERIC_READ|GENERIC_WRITE` +
`FILE_SHARE_READ|FILE_SHARE_WRITE` 打开(不加共享模式,别的进程占着这个盘就开不了),
写之前用 `mountvol /D` 摘掉盘符。**需要管理员权限的终端** ——
普通 PowerShell 打不开这个句柄,程序会直说,不装样子。

> 这段代码**没有在 Windows 上验证过** —— 本机是 macOS。要用 Windows 版请先
> 在 Windows 机器上试。

## 应用内置 MCP

```sh
./src-tauri/target/release/osiso --mcp
```

13 个工具,与 macOS 版对齐:`search_images` `select_image` `download_image`
`download_status` `list_cached` `list_history` `check_fit` `list_devices`
`select_device` `pick_image` `start_flash` `flash_status` `render_ui`。

**为什么应用自己带 MCP,而不是让 agent 去"点屏幕":**

- agent 跟应用的状态机说话,走的是**应用自己的逻辑** —— 不是模拟点击,
  所以"系统盘不能写""U 盘装不下"这类判定也一并生效;
- 界面是静态 HTML/CSS,agent 想看版式,自己用无头浏览器渲染就行
  (见 `scripts/preview.mjs`)—— 也不需要屏幕录制权限;
- 给人用的那个应用,一行 MCP 代码都不受影响:MCP 只在 `--mcp` 启动时开。

## 不用打包器

前端就是静态文件,`dist/` 直接就是最终产物。`tauri.conf.json` 里
`frontendDist: "../dist"`,没有 npm build 这一步。

```
dist/
  index.html      外壳
  style.css
  main.js         启动:装配 + 事件
  ui.js           外壳:导轨 + 内容切换
  i18n.js         文案(中英)
  dom.js          建 DOM 的小工具 + 格式化
  state.js        状态与动作
  bus.js          改状态 → 通知重画
  pages/          每个页面一个模块
  mock.js         没有 Tauri 时的替身(给无头浏览器用)
```

**页面之间互不认识** —— 改一个不影响别的。

## 测试

```sh
node scripts/preview.mjs              # 无头浏览器点一遍完整流程 + 断言 13 项 + 8 张截图
python3 scripts/mcp_test.py openbsd   # 走真后端:搜 → 选 → 下 → 算 sha256 对账
cd src-tauri && cargo test            # 7 个 Rust 单元测试
```

`scripts/preview.mjs` 是这个版的界面测试:**界面是网页,所以 AI 用浏览器就能看到、
能交互、能断言** —— 不用开窗口、不用截屏、不用 GUI 自动化框架。

## 目录

```
src-tauri/src/
  lib.rs         命令与状态
  catalog.rs     目录类型、搜索、算下载地址
  download.rs    分段并发下载
  cache.rs       缓存目录与历史
  disk.rs        设备枚举(要精确字节数)
  flasher.rs     写盘(含 Windows 原始设备)
  mcp.rs         内置 MCP 服务
dist/            前端(纯静态)
```

## 镜像目录

发行版清单从 [x-cmd/osiso](https://github.com/x-cmd/osiso) 读 —— 跟 `x osiso`
命令行和 <https://x-cmd.com/osiso/> 站点读的是同一份。**本仓不存任何清单。**

## 许可

MIT。发行版镜像不在本仓,各发行版与商标归各自权利人。
