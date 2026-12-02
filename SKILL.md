---
name: osiso-app
description: The osiso desktop flasher — Rust and Slint today, a native Swift build for macOS later. Use when changing the interface, the drive enumeration, the image write path, or the way the app reads the osiso image catalog.
---

# osiso 应用

图形化镜像烧录器:选镜像 → 选目标盘 → 写入。
现在是 **Rust + Slint**,macOS 后续转 **Swift + SwiftUI**。

- 本仓:`osiso-dev/app`
- 目录数据:[`x-cmd/osiso`](https://github.com/x-cmd/osiso)(唯一事实源)
- 站点:<https://x-cmd.com/osiso/>

## 1. 契约 —— 改界面可以,改这个不行

Swift 版要替掉 macOS 的 Slint 版,行为必须一模一样:

| 行为 | 规矩 |
| --- | --- |
| 哪些盘可选 | 内置盘不列;挂成系统盘的标出来并拒写 |
| 写什么 | **原始块设备**,绝不写分区(`/dev/sdb`,不是 `/dev/sdb1`) |
| 写入语义 | 分块写 → flush → `sync`;`sync` 回来之前不算写完 |
| 校验 | 读回设备头部 1 MiB,和镜像比对 |
| 失败 | 绝不能把没写成功的盘报成成功 |

## 2. 跑起来

```sh
cd ~/.x-repo/github.com/osiso-dev/app
cargo build --release
./target/release/osiso
```

macOS release 二进制约 **6.8 MB**。

## 3. 改界面

`ui/appwindow.slint`。几个不查文档会踩的坑:

- Slint 没有 `Math.round()`,字符串也不支持 `\uXXXX` 转义 —— 百分比在 Rust 侧
  算好,绑成 `<int>`。
- 条件语法是 `if 条件 : 元素 { }`(冒号,不是大括号),而且条件里只能有**一个**
  元素;多个就套一层布局。
- **布局默认不会把子项撑满。** `HorizontalLayout` 按内容宽度摆子项 —— 三张
  步骤卡因此改成"容器 + 百分比定位",宽度才确定。
- `x` 不能用百分比(只有 `width`/`height`/`preferred-*` 可以),位置要写
  `parent.width * 0.34`。
- `Rectangle` 没有 `rotation` 属性。

## 4. 改写入路径

`src/flasher.rs` 与 `src/disk.rs` 是整个项目最容易毁数据的地方。规矩见
[CONTRIBUTING.md](CONTRIBUTING.md)。**动手前先读那一节。**

线程规矩(Slint 的硬约束):

- 跨线程只带 `Weak<AppWindow>` —— 组件本身不是 `Send`;
- `invoke_from_event_loop` 的闭包里再 `upgrade()`;
- 共享数据用 `Arc<Mutex<_>>`,不是 `Rc<RefCell<_>>`;
- release 是 `panic = "abort"` —— 后台线程里 panic 一样带走整个进程。

## 5. 目录数据

程序从 [`x-cmd/osiso`](https://github.com/x-cmd/osiso) 读 `catalog.json`。
**本仓不存任何发行版清单** —— 要加发行版或镜像源,去那个仓改。

有中国区镜像时默认走中国区(TUNA 优先)。

## 6. 什么时候找 owner

- 写入语义、选盘规则 —— 属于**契约**,改动要跟 Swift 版对齐,找 owner。
- 界面 —— 随便改。
- 目录数据 —— 改数据仓,不改这里。

## 7. 相关

- 站点:<https://x-cmd.com/osiso/>
- 总工部(私有):<https://github.com/osiso-dev/mneme>
