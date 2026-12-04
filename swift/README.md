# osiso — Swift 版(macOS)

**把系统镜像写进 U 盘。** macOS 原生版:SwiftUI 界面 + Darwin 的原始块设备写入。

macOS 上的正式版 —— Windows/Linux 走 [Tauri 版](../app-tauri);
[Slint 版](../app)已退役,留作"写盘契约"的参考实现。

## 宣言

> **osiso 不做任何遥测。**
>
> 不上报你烧了什么盘、什么系统、多大、多久。
> 应用**不联网**,除非你让它去下载镜像或目录。
>
> **但我们不藏事**:出了错,应用把该说的都**记在本地**,
> 你随时能一键拿走 —— 拿去提 issue、拿去问人、拿去自己分析,都可以。

烧盘工具碰的是**能抹掉别人东西**的软件。
「它在你机器上干了什么」必须**可查、可带走、只在你手里**。
遥测会让这个工具变成黑盒,而黑盒是极客不信任的根源。

## 界面

顶栏上三个**页签**,内容分**两栏**。

```
┌ ◆ osiso   │ 直出 │ 多镜像 │ 镜像库 │        🌐 ┐
├─────────────────────┬──────────────────────────┤
│ ① 镜像               │  刻录                    │
│ ② 磁盘               │  目标 → 进度 → 阶段 → 按钮  │
└─────────────────────┴──────────────────────────┘
```

| 页签 | 干什么 |
| --- | --- |
| **直出** | 选一个镜像 → 选一块盘 → 烧。像 Etcher,进来就在这条路上 |
| **多镜像** | 一次把多个镜像烧到多块盘上(批量装机)。**一次授权,问一次密码** |
| **镜像库** | 找镜像、看下载情况、管缓存与历史 |

**两栏的意义**:左边「选什么」,右边「要做什么 / 正在做什么」。
**动作面板常驻右边** —— 不用滚动就能看见那个唯一会毁掉东西的按钮,
也一直看得见「现在写到哪一步了」。

**下载发生在「直出」的第一步**:先判断 U 盘**装不装得下**(体积在下载之前
就知道,装不下就不下),再下载、再校验 SHA-256,全过了才让开写。

## 内核契约

换界面不换行为 —— 三版共用同一份规矩:

| 行为 | 规矩 |
| --- | --- |
| 哪些盘可选 | 内置盘不列;挂成系统盘的标出来并拒写 |
| 写什么 | **原始块设备**(`/dev/disk2`),绝不写分区 |
| 写入语义 | 分块写 → 独占锁 → 不走缓存 → `F_FULLFSYNC`;落盘回来之前不算写完 |
| 校验 | **整段读回来**算 SHA-256,和镜像比对;字节数也要对得上 |
| 失败 | 绝不能把没写成功的盘报成成功 |

## 防呆策略

**烧录是不可逆的。** 盘上的东西擦掉就没了,而且用户常常是在**插错盘的那一秒**才决定要烧什么。
所以这个应用从头到尾只在回答一个问题:

> **怎么让"插错盘"这件事不成立 —— 或者至少,来得及被拦下来。**

规矩按"从早到晚"排。**用户越早被拦住,代价越小** —— 一块还没下过东西的 U 盘
和一整年的照片,不是一个量级的事。

| # | 关卡 | 在哪 | 拦住什么 |
| --- | --- | --- | --- |
| 1 | **不列** | `Disk.list()` | 内置盘、磁盘映像、APFS 合成容器 —— 根本不出现在列表里 |
| 2 | **标出来** | `FlowDriveRow` | 只读、源在此盘、大盘 —— 徽章直接写在盘上 |
| 3 | **不选** | `FlasherModel.selectDevice` | 系统盘、内置盘、只读、虚拟盘 —— 点了会说明为什么 |
| 4 | **不下** | `FlasherModel.fit` | 装不下就别下载 —— 省几个 GB,也省一次白折腾 |
| 5 | **确认** | `ConfirmBurnSheet` | 破坏性写入前,把"要擦的是哪一块盘"原样摆出来 |
| 6 | **写入时** | `Disk.write` | 再查一遍目标盘、只写整盘、独占锁、不走缓存、真落盘 |
| 7 | **写入后** | `Disk.write` | 整段读回来算 SHA-256 比对 + 字节数核对 |

### 一、不列:让"插错盘"不成立

最有效的防呆不是"警告你别选错",而是**让错的根本不存在**。

列表只收 `diskutil list -plist external physical` 给的盘 ——
diskutil 自己就懂:内置的、磁盘映像(`disk4`)、APFS 合成容器(`disk7`)
都不算"外接的物理盘"。自己再实现一遍这套判断,只会抄错。

补充信息走 **DiskArbitration**(系统的设备仲裁框架,在进程里查,不花进程钱):
能不能写、是不是内置、是不是可移动、总线是什么、挂载点有哪些。

**插拔不用手动刷新** —— DiskArbitration 有事件,插上盘列表自己就更新了。

### 二、标出来:每一条都说清楚为什么

盘上有徽章,写明**为什么这块盘有风险**:

| 徽章 | 含义 |
| --- | --- |
| `只读` | 写不进去 |
| `源在此盘` | 镜像文件就在这块盘上 —— 烧它等于自毁 |
| `大盘` | 超过 128 GB,像是有数据的盘,不是 U 盘 |

「大盘」这个启发式跟 Etcher 一个路子:**128 GB 以上的盘更可能是数据盘,不是介质**。
它不拦你,但会在确认那一步多问你一句。

**卷名也要显示出来** —— 两个一样的 U 盘,型号一模一样,
只有卷名("新加卷""我的备份")才分得开。Etcher 显示的就是这个。

> **认盘靠的是卷名,不是型号。**
> 防呆的一半不在"拦住你",在"让你认得出"。

### 三、不选:判定在模型层,不在界面层

这一条比 Etcher 严。

Etcher 的 `isSystem` **只是一个警告** —— 它的模型层会老老实实接受系统盘,
拦人的只有 React 组件(`store.ts` 的 `SELECT_TARGET` 只对"盘不存在/只读/装不下"
抛错)。只要界面那层被绕过,系统盘就写进去了。

osiso 不一样:

- **内置盘、磁盘映像、合成容器 —— 界面上根本列不出来**;
- **系统盘也不列** —— 它是内置的,压根不在列表里;
- **只读盘会列出来**(用户看得见才心里有数),但模型层不让选;
- 就算绕过了界面,**模型层还有一道**(`FlasherModel.targetIssue`),
  MCP 的 `start_flash` 走的是同一份判定。

> **判定在模型层,界面只是把这句话显示出来。**
> 界面可以重写,这里的规矩不能变。

### 四、不下:装不下就别下载

镜像多大在**下载之前**就知道,盘的字节数也知道。
装不下就当场说装不下,而不是下几个 GB 再说。

### 五、确认:把"要擦哪块盘"原样摆出来

刻录是不可逆的,所以**每一次**破坏性写入前都要确认一次 —— 不看盘的大小,
不看型号,一次都不例外。

确认框里摆的是:型号、路径(`/dev/disk6`)、容量、镜像名、镜像大小。

**按 Etcher 的做法:危险的方向要弱化。**
"取消"是实的那个按钮,"确认刻录"只有一圈描边 ——
人的直觉是点最显眼的按钮,所以显眼的那个应该是安全的那个。

**回车键不绑在"确认刻录"上** —— 不可逆的操作不该一个回车就触发。
Esc 取消,回车什么也不做。

### 六、写入时:六道技术保险

**先说目标盘本身** —— 开写之前 helper **自己再查一遍**
(`Disk.assertSafeTarget`):这是系统盘吗?是分区吗?

界面那一遍是"刚才"的判断;这一遍是"此刻"的 ——
中间盘可能已经被拔掉换上了(TOCTOU)。**不信任界面的结论。**

| 检查 | 为什么 |
| --- | --- |
| 不是系统盘 | 烧它等于毁掉正在跑的��统 |
| 是整盘(`disk6`),不是分区(`disk6s1`) | 写分区会留下半张盘 —— 前面新、后面旧,机器起不来也修不好 |

然后是写本身。macOS 有几个特有的坑,每一个都要处理:

| 做法 | 为什么 |
| --- | --- |
| `O_EXLOCK` 独占锁 | 不然 macOS 会往正在写的盘上自动挂载,写到一半设备被抢走 |
| `F_NOCACHE` | 关掉统一缓冲区缓存 —— 写直达设备,后面读回来验的才是盘上的东西 |
| `F_FULLFSYNC` | macOS 上 `fsync` **只到驱动**,要到盘得用这个。数据没真落盘就拔盘 = 白烧 |
| 卸载挂载点 + 写完再卸一次 | 关掉 fd 会让 macOS 把盘重新挂上,得等 2 秒让它安顿下来再卸 |
| 瞬时错误有限次重试 | 盘忙 / 刚插上还没认出来 —— 等一下再试,**但有上限**,不然能把写盘挂死 |

### 七、写入后:整段读回来验

> **「写成功了」这句话的唯一依据,是读回来对得上。**

写完之后把**刚写进去的那一整段**从设备上读回来,算 SHA-256,跟源比。
不是比开头 1 MiB —— 开头对上了不代表中间没坏。

**为什么必须是整段**:契约自己的最后一条写着"绝不能把没写成功的盘报成成功"。
而**写了一半**(拔线、盘写到中途死掉)是最常见的事故 —— 这种情况下
**盘开头是对的**,只比 1 MiB 会把它当成成功。整段比才拦得住。

校验期间还额外核对**字节数**:写了多少 == 镜像多大。
少一个字节都不算写完。

Etcher 有两个我们**故意不做**的地方:

- 它的校验可以被用户点「跳过」,跳过了照样报成功 ——
  我们可以关校验(设置里),但**关掉之后最后说的是"写完了,但没有校验",
  不是"成功"**。绿勾只给真的验过的结果。
- 它的 `bytesWritten` **从来不跟期望大小比对**,截断的写有可能被报成成功 ——
  我们把这条补上了。

> **跟别的版本还没对齐**:`app-tauri` 目前还是只校验头部 1 MiB。
> 契约已经改成整段,那一版还没跟上 —— 详见 `AGENTS.md`。

### 八、提权:为什么要管理员密码

`/dev/diskN` 是 `root:operator` 0640 —— **普通用户打开就是 `EACCES`**。
系统自带的 `diskutil` 后面有 diskarbitrationd 撑着,我们没有。

没签名的应用拿不到 `SMJobBless` 的特权助手(那要签名 + 用户到「系统设置」里批准),
唯一走得通的路是 `osascript` 的
`do shell script "…" with administrator privileges` —— 系统弹标准的管理员授权框。

**提权的是我们自己这个二进制的一个子命令**(`--write-helper`),它只做一件事:
把一个镜像写进一个指定的设备。

- 界面上的所有判定都在提权**之前**做完;
- 提权之后 helper **自己再查一遍** —— 是不是系统盘、是不是分区,
  不信任界面的结论(界面那一遍是"刚才"的判断,这一遍是"此刻"的);
- helper 只报**错误码**,文案由父进程用**用户当前的界面语言**翻
  (helper 跑在 root 环境下,读不到用户的设置)。

### 我们不做的事

| 不做 | 为什么 |
| --- | --- |
| 自动选中唯一的一块盘 | 插错盘的时候,"自动选中"就是自动选错 |
| 大盘自动选中 | 同上 |
| 「跳过校验」按钮 | 校验是唯一能证明"写成功了"的东西(可以关,但结果会明说"没校验") |
| 写分区 | 契约写死了:只写整盘。写分区会留下半张盘 |
| 解压压缩镜像 | 本应用不解压 —— 压缩包会被原样写进去,盘起不来。所以**直接拒绝**,而不是"写成功"了事 |

### 刻录途中

**正在写什么、写到哪,一直摆在眼前** —— 用户中途才发现自己插错盘,
这一行就是他的救命稻草:看得见才喊得停。

**「喊停」按钮在进度条旁边。** 写了一半的盘比不写更麻烦,
所以喊停之后会明说:**盘只写了一部分,它现在是坏的,别拿它启动机器。**

## 镜像目录

发行版清单从 [`x-cmd/osiso`](https://github.com/x-cmd/osiso) 读 —— 跟 `x osiso`
命令行和 <https://x-cmd.com/osiso/> 站点读的是同一份。**本仓不存任何清单。**

**下载地址是应用自己算的**:按「源的 base(按架构取 `bases`) + 展开 `%{release}`
等占位符 + 文件自己的 path」拼出来,不抄目录里的 `urls` —— 目录那份曾经整个
发行版都用错了同一个地址(见 `x-cmd/osiso` 的提交记录)。

有中国区镜像时默认走中国区。

## 下载

缓存目录 `~/.local/cache/osiso/image/`(可以用 `OSISO_HOME` 改):

```
~/.local/cache/osiso/
  image/        已经下好的镜像
  state/        断点信息(哪些字节段下好了)
  catalog.json  目录的本地副本(断网时用)
  history.json  烧录历史
```

下载是**分段并发**的(1 / 2 / 4 路,设置里可改,默认 4):探测源 → 按并发切段 →
每段一个 `FileHandle` 写自己的区间 → 下完算 SHA-256 对账 → 挪进缓存。
断了能续;一个源挂了自动换下一个源。

界面上的「N 路并发」是**量出来的**,不是照着设置念的。

## 装起来

```sh
tar -xf pack/osiso-0.2.0-arm64.app.tar.xz
open osiso.app
```

**没签名也没公证** —— 从浏览器下载的话 macOS 会拦:

```sh
xattr -dr com.apple.quarantine osiso.app     # 去掉隔离标记
```

拦的时候右键点「打开」也能过。

**刻录时会问一次管理员密码** —— 写裸设备要 root(`/dev/diskN` 是 `root:operator`
0640)。系统弹标准授权框,输完密码才开写。见上面「防呆策略 · 八、提权」。

## 体积

| | |
| --- | --- |
| 二进制 | **2.3 MB** |
| `tar.xz` 打包 | **522 KB** |

## 构建

```sh
swift build -c release
./.build/release/osiso
```

**两套构建**:SwiftPM(日常迭代快,`swift build` 6 秒)与 Xcode 工程
(`osiso.xcodeproj`,界面测试与预览用)。两者编译同一份源码,
Swift 设置保持一致(部署目标 14.0、语言模式 Swift 5、默认 actor 隔离 nonisolated)——
**两边语义必须一样**,不然"测的和发的不是一个东西"。

打包成 `.app` 与 `tar.xz`:

```sh
./scripts/package.sh              # 当前架构
./scripts/package.sh universal    # arm64 + x86_64(SPM 直接出)
```

产物在 `pack/osiso-<版本>-<架构>.app.tar.xz`。

macOS 打包的两个坑,脚本里都处理了:`COPYFILE_DISABLE=1` + `--no-xattrs`
(否则 tar 里会混进 `._` AppleDouble 文件),以及打包前 `xattr -cr` 清扩展属性。

## 测试

```sh
# 单元测试(31 个)—— 测"算得对不对":下载地址逐文件算、模板占位符展开、
# 搜索的各种命中、容量判断是三态(没选设备是"还不知道",不是"装不下"),
# 以及**防呆的判定**:哪些盘不能选、分区为什么被拒、
# 源在目标盘上为什么被拒、写进去的字节跟镜像一模一样。
xcodebuild test -project osiso.xcodeproj -scheme osiso \
  -destination 'platform=macOS' -only-testing:osisoTests

# 界面测试(6 个 XCUITest)—— 驱动真实的界面:顶栏两页 / 列出镜像 /
# 搜索收窄 / 流程里列出设备 / 选设备会变选中 / **点刻录先弹确认框**。
# 应用以 --uitest 启动:不联网、不碰真设备、不下东西;
# 缓存目录指到临时目录(OSISO_HOME),不碰用户真的缓存。
xcodebuild test -project osiso.xcodeproj -scheme osiso \
  -destination 'platform=macOS' -only-testing:osisoUITests

# 端到端(走内置 MCP):搜 → 选 → 4 路并发下载 → 算 sha256 对账
python3 scripts/mcp_test.py openbsd 4
```

> **XCUITest 在 macOS 27 上要管理员密码**:系统会弹「XCTTest 正在尝试
> Enable UI Automation」,输一次密码之后才能启用自动化模式。单元测试不需要。

## 核对界面

```sh
./scripts/shot.sh library /tmp/lib.png    # 真窗口截图(要屏幕录制权限的是截图工具)
./.build/release/osiso --snapshot         # 离屏渲染(画不出 ScrollView 与 AppKit 控件)
```

`--page <页面>` 可以直接开到某一页:`home library local history device check flash`。
`--demo` 塞演示数据(截图与文档用)。

## 应用内置 MCP

```sh
./.build/release/osiso --mcp        # 只跑 MCP 服务(stdio),不开窗口
```

**为什么应用自己带 MCP,而不是让 agent 去"点屏幕":**

- agent 跟应用的状态机说话 —— 走的是**应用自己的逻辑**,不是模拟点击,所以
  "系统盘不能写""U 盘装不下"这类判定也一并生效;
- 要看界面长什么样,是**应用自己**把视图离屏渲染成 PNG(`render_ui`),走应用
  自己的渲染路径 —— **不需要屏幕录制权限**;
- **给人用的那个应用一行 MCP 代码都不受影响** —— MCP 只在显式带 `--mcp` 时才开,
  界面用的是原生控件,没有截屏、没有录屏。

工具(13 个):`list_devices` `select_device` `pick_image` `search_images`
`select_image` `download_image` `download_status` `list_cached` `list_history`
`check_fit` `start_flash` `flash_status` `render_ui`。

试一下:

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"render_ui","arguments":{}}}' \
  | ./.build/release/osiso --mcp
```

## 端到端测试

```sh
./scripts/mcp_test.py openbsd 4     # 搜 → 选 → 下 → 算 sha256 对账 → 列缓存
```

## 目录

```
Package.swift
Sources/osiso/
  main.swift            入口:正常 / --mcp / --snapshot / --page / --write-helper
  OsiSoApp.swift        应用外壳与导轨
  Support/L.swift       界面文案(从 String Catalog 取)
  Support/Fmt.swift     体积/速率/时间格式化
  Support/Safety.swift  防呆的两个小判定(路径包含、压缩包)
  Model/Catalog.swift   镜像目录:类型、搜索、算下载地址
  Model/ImageCache.swift 缓存目录与历史记录
  Model/Downloader.swift 分段并发下载引擎
  Model/DownloadCenter.swift 下载状态(界面与 MCP 共用)
  Model/FlasherModel.swift 状态与动作 —— 界面与 MCP 共用同一份
  Model/Disk.swift      设备枚举与写入(校验、落盘都在这)
  Model/DiskArbitration.swift 原生设备枚举与插拔事件
  Model/WriteHelper.swift 提权写盘(osascript 授权 → root helper)
  Views/MultiFlowView.swift 多镜像(批量刻录)那一条路
  Views/ConfirmBurn.swift 刻录前的确认框
  Views/                每个页面一个模块,每段一个 View 类型
  Resources/Localizable.xcstrings   文案的唯一来源(中/英)
  MCP.swift             内置 MCP 服务(stdio)
Tests/osisoTests/      单元测试
Tests/osisoUITests/    界面测试(XCUITest)
osiso.xcodeproj/       Xcode 工程
scripts/package.sh      组 .app → tar.xz
scripts/shot.sh         真窗口截图
scripts/mcp_test.py     端到端测试
scripts/winid.swift     找窗口号(截图用)
scripts/xcode-mcp.py    调 Xcode 自带的 54 个 agent 工具
assets/icon.svg         图标源
```

## 许可

MIT。发行版镜像不在本仓,各发行版与商标归各自权利人。
