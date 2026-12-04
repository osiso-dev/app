import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 刻录主流程 —— **三步:选镜像 → 选磁盘 → 刻录**。
///
/// 照 Etcher 的样子:一屏之内三块,每块一件事,底下一个大按钮。
/// 不给侧边导轨、不给别的岔路 —— **主流程只管把盘写出来**。
///
/// 镜像库里那些事(找镜像、看下载情况、调并发、管缓存)都在另一页,
/// 这里不掺和。
struct FlashFlowView: View {
    let model: FlasherModel
    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        // **两栏** —— 左边「选什么」,右边「要做什么 / 正在做什么」。
        //
        // 之前是三步竖着堆在一条 860 宽的窄列里:横向空着,纵向却要滚动,
        // 而唯一会毁掉东西的按钮偏偏在最底下,得滚才看得见。
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    FlowStepImage(model: model, onPick: {
                        model.pickingLibrary = true
                    })
                    FlowStepDrive(model: model)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().overlay(Color.line)

            // 动作面板**常驻右侧** —— 不用滚。
            BurnPanel(model: model)
                .frame(width: 372)
                .background(Color.panel.opacity(0.45))
        }
        .background(Color.bg)
        .sheet(isPresented: Binding(
            get: { model.pickingLibrary },
            set: { model.pickingLibrary = $0 }
        )) {
            LibraryView(model: model, mode: .picker)
                .frame(minWidth: 900, minHeight: 620)
        }
        .onAppear { model.downloads = downloads }
    }
}

// MARK: - ① 选镜像

/// 第一步:挑一个镜像。
///
/// 挑中的镜像**立刻开始下载**(Etcher 也是这样)—— 进度就显示在这一块下面,
/// 用户可以一边下、一边去选磁盘。
struct FlowStepImage: View {
    let model: FlasherModel
    let onPick: () -> Void
    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        FlowStep(number: 1, title: L.t("flow.step.image"), hint: L.t("flow.step.image.hint")) {
            if let image = model.chosen {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "opticaldiscdrive")
                            .font(.system(size: 20))
                            .foregroundColor(Color.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(image.displayName)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundColor(Color.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(image.detail) · \(Fmt.size(image.size))")
                                .font(.system(size: 11))
                                .foregroundColor(Color.ink3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button {
                            onPick()
                        } label: {
                            Text(L.t("flow.change"))
                        }
                        .buttonStyle(SoftStyle(tint: .ink))
                        .accessibilityIdentifier("flow.pick")
                    }

                    if let item = downloads.item(image.fileName), item.phase.isBusy {
                        FlowDownloadProgress(item: item) {
                            downloads.cancel(item.id)
                        }
                    } else if model.chosen?.origin == .catalog && !model.cachedNames.contains(image.fileName) {
                        FlowDownloadProgress(item: nil) {}
                    }
                }
                // 下载状态变了 —— 让"检查"跟着走:
                // 下完了 → 校验 → 可以烧。
                .onChange(of: downloads.item(image.fileName)?.phase) { _, _ in
                    model.syncCheck(with: downloads)
                }
            } else {
                HStack(spacing: 12) {
                    Button {
                        onPick()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "square.grid.2x2")
                            Text(L.t("flow.pick.fromLibrary"))
                        }
                    }
                    .buttonStyle(PrimaryStyle())
                    .accessibilityIdentifier("flow.pick")

                    Button {
                        model.chooseLocal(url: pickLocalFile())
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "folder")
                            Text(L.t("local.browse"))
                        }
                    }
                    .buttonStyle(SoftStyle(tint: .ink))
                }
            }
        }
    }

    private func pickLocalFile() -> URL {
        let panel = NSOpenPanel()
        var types: [UTType] = [.data, .diskImage]
        for ext in ["iso", "img", "raw", "dmg"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else {
            return URL(fileURLWithPath: "/dev/null")
        }
        return url
    }
}

/// 下载进度条 —— 下载中显示,没开始显示"正在准备"。
struct FlowDownloadProgress: View {
    let item: DownloadCenter.Item?
    let onCancel: () -> Void

    var body: some View {
        if let item {
            let pct = Fmt.percent(item.received, item.total)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L.t("chk.downloading"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.accent)
                    Spacer()
                    Text("\(pct)%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color.ink)
                }
                Bar(fraction: item.fraction, height: 8)
                HStack(spacing: 12) {
                    Text("\(Fmt.size(item.received)) / \(Fmt.size(item.total))")
                    Text(L.t("chk.speed", Fmt.rate(item.speed)))
                    Spacer()
                    Text(L.t("chk.connections", max(item.peakActive, 1)))
                    Button {
                        onCancel()
                    } label: {
                        Text(L.t("nav.cancel"))
                    }
                    .buttonStyle(SoftStyle(tint: .danger))
                }
                .font(.system(size: 11))
                .foregroundColor(Color.ink3)
            }
        } else {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(L.t("flow.preparing"))
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink3)
            }
        }
    }
}

// MARK: - ② 选磁盘

/// 第二步:挑目标盘。
struct FlowStepDrive: View {
    let model: FlasherModel

    var body: some View {
        FlowStep(number: 2, title: L.t("flow.step.drive"), hint: L.t("flow.step.drive.hint")) {
            VStack(alignment: .leading, spacing: 10) {
                if model.devices.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.badge.xmark")
                            .foregroundColor(Color.ink3)
                        Text(L.t("dev.empty"))
                            .font(.system(size: 12))
                            .foregroundColor(Color.ink3)
                        Spacer()
                        Button {
                            model.refreshDevices()
                        } label: {
                            Text(L.t("dev.refresh"))
                        }
                        .buttonStyle(SoftStyle(tint: .ink))
                    }
                    .padding(.vertical, 8)
                } else {
                    ForEach(model.devices) { device in
                        FlowDriveRow(
                            device: device,
                            selected: model.selectedDevice?.id == device.id,
                            fits: model.fit,
                            containsSource: model.sourceIsOnDevice(device),
                            onSelect: { model.selectDevice(device.id) }
                        )
                    }
                }

                if let image = model.chosen, model.selectedDevice != nil, model.fit == false {
                    // 装不下 —— 明确告诉用户差多少,而不是让他烧完才发现。
                    HStack(spacing: 7) {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundColor(Color.danger)
                        Text(L.t("chk.fit.short", Fmt.size(model.shortfall)))
                            .font(.system(size: 11))
                            .foregroundColor(Color.ink2)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}

/// 一个设备行。
struct FlowDriveRow: View {
    let device: Device
    let selected: Bool
    let fits: Bool?
    /// 镜像是不是就在这块盘上 —— 烧它等于自毁。
    let containsSource: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 11) {
                Circle()
                    .fill(selected ? Color.accent : Color.line)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        Text(device.model)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color.ink)
                            .lineLimit(1)
                        // **卷名** —— 两个一样的 U 盘靠它才分得开。
                        if let vol = device.volumeName {
                            Badge(text: vol, tint: .ink2)
                        }
                        if !device.bus.isEmpty {
                            Badge(text: device.bus, tint: .ink3)
                        }
                        // 每一条都说明"为什么这块盘有风险" —— 不让用户猜。
                        if device.isSystem {
                            Badge(text: L.t("dev.system"), tint: .danger)
                        }
                        if device.isReadOnly {
                            Badge(text: L.t("dev.readonly"), tint: .warn)
                        }
                        if containsSource {
                            Badge(text: L.t("dev.sourceHere"), tint: .warn)
                        }
                        if device.isLarge {
                            Badge(text: L.t("dev.large"), tint: .warn)
                        }
                    }
                    Text("\(device.path) · \(Fmt.size(device.sizeBytes))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Color.ink3)
                }
                Spacer(minLength: 8)
                if selected {
                    Badge(text: L.t("dev.selected"), tint: .accent, filled: true)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(selected ? Color.cardActive : Color.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(selected ? Color.accent : Color.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 选中的那一行换一个标识 —— 这样"选中了没有"是可以测的。
        .accessibilityIdentifier(selected ? "drive.sel.\(device.path)" : "drive.row.\(device.path)")
    }
}

// MARK: - ③ 刻录(右侧的动作面板)

/// 右侧常驻的动作面板 —— **要做什么 / 正在做什么**。
///
/// 之前这三步是竖着堆的,刻录在最底下。现在它固定在右边,
/// 选镜像、选盘的时候它就在那儿看着,不用滚。
struct BurnPanel: View {
    let model: FlasherModel
    /// 刚复制过 —— 按钮上给个反馈。
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            // **出了什么事要说出来** —— 以前 errorText 只设不显示,
            // 用户对着一个按不动的按钮,什么都不知道。
            if !model.errorText.isEmpty, model.flash != .running {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(Color.danger)
                        // **能选中、能复制** —— 用户要自己把错误文本拿走。
                        Text(model.errorText)
                            .font(.system(size: 12))
                            .foregroundColor(Color.danger)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // **一键复制诊断信息** —— 拿去报 bug,或者自己分析。
                    Button {
                        copyDiagnostics()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                            Text(copied ? L.t("diag.copied") : L.t("diag.copy"))
                                .font(.system(size: 11))
                        }
                    }
                    .buttonStyle(GhostStyle(tint: .ink2))
                    .accessibilityIdentifier("diag.copy")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.danger.opacity(0.12)))
            }

            switch model.flash {
            case .done:
                finished
            case .failed(let message):
                failed(message)
            default:
                BurnAction(model: model)
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: 头

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L.t("flow.step.burn"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Color.ink)
            Text(L.t("flow.step.burn.hint"))
                .font(.system(size: 12))
                .foregroundColor(Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 要烧的是什么

    /// **写之前把目标摆出来** —— 型号、路径、容量。
    /// 认盘靠的是这些,不是型号那一个词。
    @ViewBuilder
    private var target: some View {
        if let dev = model.selectedDevice {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color.accent)
                    Text(dev.model)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color.ink)
                        .lineLimit(1)
                }
                Text("\(dev.path) · \(dev.sizeText)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.ink3)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.card))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
        } else {
            Text(L.t("flow.need.drive"))
                .font(.system(size: 12))
                .foregroundColor(Color.ink3)
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
        }
    }

    // MARK: 复制诊断信息

    /// 把诊断信息放进剪贴板。
    ///
    /// **没有遥测** —— 只复制到本机剪贴板,发不发是用户自己的事。
    private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.diagnostics(), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
    }

    // MARK: 各种状态

    private var finished: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                // 没校验过就不给那个"打勾的章" —— 绿勾意味着"验过了"。
                Image(systemName: model.flashVerified ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(model.flashVerified ? Color.ok : Color.warn)
                Text(model.flashVerified ? L.t("fl.done") : L.t("fl.done.unverified"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.ink)
            }
            if !model.flashVerified {
                Text(L.t("fl.done.unverified.hint"))
                    .font(.system(size: 12))
                    .foregroundColor(Color.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Bar(fraction: 1, tint: model.flashVerified ? .ok : .warn, height: 8)
            Button {
                model.goHome()
            } label: {
                Text(L.t("fl.home"))
            }
            .buttonStyle(PrimaryStyle())
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "xmark.octagon.fill")
                    .font(.system(size: 20))
                    .foregroundColor(Color.danger)
                Text(L.t("fl.fail"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.ink)
            }
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.flash = .idle
                model.startFlash()
            } label: {
                Text(L.t("nav.retry"))
            }
            .buttonStyle(PrimaryStyle())
        }
    }
}

/// 那个大按钮 —— 条件不满足就灰着,并说清楚差什么。
struct BurnAction: View {
    let model: FlasherModel
    /// 破坏性写入之前要确认一次。
    @State private var confirming = false

    private var ready: Bool { model.readyToBurn }

    /// 为什么还不能烧 —— 说清楚差什么。
    private var reason: String? {
        if let r = model.notReadyReason { return r }
        if !model.cachedNames.contains(model.chosen?.fileName ?? "") { return L.t("flow.wait.download") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.flash == .running {
                BurnProgress(model: model)
            }
            Button {
                // 有硬伤就不给烧 —— 按钮已经灰了,这里再兜一道。
                if let issue = model.targetIssue {
                    model.errorText = L.t(issue.key)
                    return
                }
                // **破坏性写入 —— 先确认一次。**
                confirming = true
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "flame")
                    Text(L.t("flow.burn"))
                }
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(PrimaryStyle())
            .disabled(!ready)
            .accessibilityIdentifier("flow.burn")

            if let reason {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundColor(Color.ink3)
            }
        }
        .sheet(isPresented: $confirming) {
            if let dev = model.selectedDevice, let img = model.chosen {
                ConfirmBurnSheet(
                    device: dev,
                    image: img,
                    large: model.isLargeTarget,
                    onCancel: { confirming = false },
                    onConfirm: {
                        confirming = false
                        model.startFlash()
                    }
                )
            }
        }
    }
}

/// 写入中的进度。
struct BurnProgress: View {
    let model: FlasherModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // **正在写什么、写到哪** —— 一直摆在眼前。
            //
            // 用户中途才发现自己插错盘,这一行就是他的救命稻草:
            // 看得见才喊得停。Etcher 也这么做。
            HStack(spacing: 7) {
                Image(systemName: "flame")
                    .font(.system(size: 11))
                    .foregroundColor(Color.accent)
                Text(model.chosen?.displayName ?? "")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.ink)
                    .lineLimit(1)
                Image(systemName: "arrow.right")
                    .font(.system(size: 9))
                    .foregroundColor(Color.ink3)
                Text(targetLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(L.t("fl.writing"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.accent)
                Spacer()
                Text("\(Int(model.flashProgress * 100))%")
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.ink)
            }
            Bar(fraction: model.flashProgress, height: 10)
            HStack(spacing: 14) {
                Text(L.t("fl.written", Fmt.size(model.flashWritten), Fmt.size(model.flashTotal)))
                Text(L.t("chk.speed", Fmt.rate(model.flashSpeed)))
                Spacer()
                // **喊停** —— 插错盘的时候,这是唯一的补救。
                Button {
                    model.cancelFlash()
                } label: {
                    Text(L.t("fl.cancel"))
                }
                .buttonStyle(GhostStyle(tint: .danger))
                .accessibilityIdentifier("flow.cancel")
            }
            .font(.system(size: 11))
            .foregroundColor(Color.ink3)

            // 让用户看得见现在到哪一步了 —— 烧录是不可逆的,
            // 盯着一个不动的进度条会很慌。
            WritePhases(current: model.flashPhase.step, finished: model.flash == .done)
        }
    }

    /// 目标盘的标签 —— 卷名优先,没有就用型号。
    private var targetLabel: String {
        guard let dev = model.selectedDevice else { return "" }
        if let vol = dev.volumeName { return vol }
        return dev.model
    }
}

// MARK: - 步骤的外壳

/// 一步的外壳 —— 序号 + 标题 + 一句说明。
struct FlowStep<Content: View>: View {
    let number: Int
    let title: String
    let hint: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Text("\(number)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.accent))
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.ink)
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(Color.ink3)
                Spacer(minLength: 0)
            }
            content
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.panel))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line))
        }
    }
}
