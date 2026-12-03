---
name: osiso-app
description: The osiso desktop flasher — a native Swift build for macOS and a Tauri build for Windows and Linux, in one repository. Use when changing the interface, the drive enumeration, the image write path, the safety guards, or the way the app reads the osiso image catalog.
---

# osiso 应用

图形化镜像烧录器:选镜像 → 选目标盘 → 写入。

**本仓有两个应用:**

| 目录 | 技术栈 | 目标平台 |
| --- | --- | --- |
| `swift/` | SwiftUI,原生 | macOS |
| `tauri/` | Tauri v2(静态前端 + Rust 内核) | Windows / Linux |

- 本仓:`osiso-dev/app`
- 目录数据:[`x-cmd/osiso`](https://github.com/x-cmd/osiso)(唯一事实源)
- 决策与交接:`osiso-dev/mneme`(私有总工部)

## 改之前先读

- [`AGENTS.md`](AGENTS.md) —— **写盘内核契约**。两版行为必须一致。
- `swift/README.md` 的「防呆策略」一节 —— 每道关卡与理由。
- `mneme/story/` —— 为什么这么定,不只是定了什么。

## 最要紧的几条

1. **绝不写系统盘。** 判定在**模型层**,不只是界面变灰。
2. **绝不写分区。** `/dev/disk2` 是对的,`/dev/disk2s1` 是错的。
3. **校验要整段。** 只比开头 1 MiB 会把**写了一半**的盘报成成功
   —— 而写了一半是最常见的事故。契约已经改了,Tauri 版还没跟上。
4. **别把没写成功的盘报成成功。** 没校验的结果只能说「写完了,但没有校验」。
5. **写裸设备要 root/admin。** Swift 版用 `osascript` 拉起提权的
   `--write-helper` 子命令,helper **自己再查一遍**目标盘。
   Tauri 版目前没有提权机制。

## 两个目录各自独立

各自有构建、各自有测试、各自有 README。改一边不用动另一边 ——
但**行为必须一样**,那才是契约的意思。
