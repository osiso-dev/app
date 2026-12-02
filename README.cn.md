# osiso(Slint 版)—— 已归档

> **这一版退役了。** 项目改用 macOS 原生的 Swift 版
> ([`osiso-dev/app-swift`](https://github.com/osiso-dev/app-swift)),Windows 与
> Linux 用 Tauri 版([`osiso-dev/app-tauri`](https://github.com/osiso-dev/app-tauri))。
>
> **代码留在这里** —— 它是"怎么写盘"这份契约的参考实现(只写整盘、绝不写系统盘、
> 拔盘前 sync、写完读回来比对),也是 Tauri 哪天在某个 Linux 发行版上不合用时
> 的退路。
>
> 别在这里开新工作。决定的过程记在
> [`osiso-dev/mneme`](https://github.com/osiso-dev/mneme)。

# osiso

**把系统镜像写进 U 盘。** 一个小的桌面烧录器 —— 三步：选镜像、选盘、写入。

Rust + Slint 写的。macOS、Windows、Linux 都能跑。

> **第一版。** 写入是真的；有几件事是**故意没做**的，见
> [还没做的事](#还没做的事)。

## 构建

```sh
cargo build --release
./target/release/osiso
```

release profile 是按体积调的：`opt-level = "z"`、LTO、单编译单元、
`panic = "abort"`、剥符号。macOS 上二进制约 **6.3 MB**（macOS 自带的 TLS
在系统里，rustls 那份会再多个几 MB）。

## 它怎么工作

| 步骤 | 发生了什么 |
| --- | --- |
| **1. 选镜像** | 原生文件对话框（Finder / Explorer / GTK） |
| **2. 选目标盘** | 按平台枚举：macOS 用 `diskutil`，Linux 用 `lsblk`，Windows 用 `Get-Disk`。内置盘不列；挂成系统盘的会标出来并拒绝写 |
| **3. 写入** | 往**原始块设备**写，8 MiB 一块，然后 flush + `sync`。写完读回第一个 MB 比对 |

### 这个程序守的规矩

这些是契约，不打折：

- **只写整盘。** `/dev/sdb`、`/dev/disk2`、`\\.\PhysicalDrive2` —— 绝不写分区
  （`/dev/sdb1`）。
- **系统盘永远不做目标。** 写它等于把正在跑的系統写坏。
- **拔盘之前要 `sync`。** 程序会等写入和 flush 都完成为止。"安全弹出"跟
  "写完了"不是一回事。
- **写完读回来比。** 报了成功但其实没写进去，比报错更糟。

## 镜像目录

发行版清单从 [`x-cmd/osiso`](https://github.com/x-cmd/osiso) 读 —— 跟 `x osiso`
命令行和 <https://x-cmd.com/osiso/> 站点读的是同一份。**本程序不自带任何
发行版清单。**

选择器把下载交给浏览器。**不做内置下载器** —— 断点续传、多源回退、边下边写
是成熟产品的领域，做一半比不做更糟。

有中国区镜像时，默认走中国区。

## 还没做的事

- **Windows 的原始块设备写入。** `\\.\PhysicalDriveN` 需要独占句柄与管理员
  权限；程序会直说没实现，不装样子。Windows 上先用 balenaEtcher 或 Rufus。
- **不做内置下载器**，是刻意的 —— 见上。
- **不做全盘写后校验。** 只比对第一个 MB；全盘校验意味着再读几个 GB 回来。

## 路线：先用 Slint，macOS 再转 Swift

macOS 版会改用 Swift + SwiftUI 重写，换原生手感与 1 MB 级的体积。
**契约是磁盘内核，不是界面** —— Swift 版的行为必须一模一样：同样的选盘逻辑、
同样的写入语义、同样的校验策略。

理由记在总工部（私有）：[osiso-dev/mneme](https://github.com/osiso-dev/mneme)。

## 目录

```
ui/appwindow.slint     界面
src/main.rs            接线：对话框、设备列表、写入线程
src/disk.rs            按平台枚举设备
src/flasher.rs         写入、flush、读回校验
src/catalog.rs         从 x-cmd/osiso 读目录
build.rs               编译 .slint
```

## 许可

MIT，见 [LICENSE](LICENSE)。

**本程序不含发行版镜像文件。** 各发行版与商标归各自权利人；去哪下、校验和是
多少，目录里都有。

## 相关

- 站点：<https://x-cmd.com/osiso/>
- 数据：<https://github.com/x-cmd/osiso>
- 总工部（私有）：<https://github.com/osiso-dev/mneme>
