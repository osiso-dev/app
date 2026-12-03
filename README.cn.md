# osiso —— 图形化烧录器

**把系统镜像写进 U 盘。** 选镜像、选盘、烧录。

本仓里有**两个应用**:

| 目录 | 技术栈 | 目标平台 | README |
| --- | --- | --- | --- |
| [`swift/`](swift/) | SwiftUI,原生 | **macOS** | [swift/README.md](swift/README.md) |
| [`tauri/`](tauri/) | Tauri v2(静态前端 + Rust 内核) | **Windows、Linux** | [tauri/README.md](tauri/README.md) |

两个是同一个产品、同一套行为 —— 写盘内核是**一份契约**,
不是两个碰巧长得一样的实现。契约见 [`AGENTS.md`](AGENTS.md)。

> 原来在这里的 Slint(Rust + Slint)版已退役。
> 代码保留在 tag **`slint-v0.1.0`**。

## 镜像目录

发行版清单从 [`x-cmd/osiso`](https://github.com/x-cmd/osiso) 读 ——
跟 `x osiso` 命令行和 <https://x-cmd.com/osiso/> 站点读的是同一份。
**本仓不存任何清单。**

下载地址是应用自己算出来的:按「源的 base(按架构取 `bases`)+ 展开 `%{release}`
等占位符 + 文件自己的 path」拼出来,不抄目录里的 `urls` ——
目录那份曾经整个发行版都用错了同一个地址。

## 防呆

烧录会抹掉一整块盘。macOS 版的
[swift/README.md](swift/README.md) 里有一整节 **「防呆策略」**:
哪些盘根本不列、哪些被拒以及在哪一层拒、破坏性写入前的那次确认,
以及"读回来验"——那是"写成功了"唯一的证据。

## 构建

两个目录各自是独立的项目:

```sh
cd swift && swift build -c release       # macOS
cd tauri && npm install && npm run build # Windows / Linux
```

## 其它几个仓

| 仓 | 是什么 |
| --- | --- |
| [`x-cmd/osiso`](https://github.com/x-cmd/osiso) | **数据** —— 发行版、镜像、镜像源。唯一事实源。 |
| [`osiso-dev/osiso`](https://github.com/osiso-dev/osiso) | **站点** —— 文章库与目录页。 |
| [`osiso-dev/mneme`](https://github.com/osiso-dev/mneme) | **总工部**(私有)—— 定位、决策、未决问题。 |

## 许可

MIT。发行版镜像不在本仓,各发行版与商标归各自权利人。
