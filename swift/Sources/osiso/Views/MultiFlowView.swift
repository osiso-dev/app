import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 多镜像 —— **一次把多个镜像烧到多块盘上**。
///
/// 批量装机的场景:同一批机器,一批 U 盘,一个个来太慢。
///
/// **跟「直出」的关系**:直出是「一个镜像 → 一块盘」,这里是「N 个镜像 → N 块盘」,
/// 镜像跟盘**一一配对**。界面上还是两栏:左边选什么,右边做什么。
///
/// 将来「一块盘上装多个系统」(GRUB2 多系统)也归这个页签 —— 见 mneme #15。
struct MultiFlowView: View {
    let model: FlasherModel
    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    imageList
                    driveList
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().overlay(Color.line)

            MultiPanel(model: model)
                .frame(width: 372)
                .background(Color.panel.opacity(0.45))
        }
        .background(Color.bg)
        .onAppear { model.downloads = downloads }
    }

    // MARK: 镜像

    private var imageList: some View {
        FlowStep(number: 1, title: L.t("multi.images"), hint: L.t("multi.hint")) {
            VStack(alignment: .leading, spacing: 7) {
                if model.cached.isEmpty {
                    Text(L.t("multi.noImages"))
                        .font(.system(size: 12))
                        .foregroundColor(Color.ink3)
                }
                ForEach(model.cached, id: \.name) { item in
                    BatchRow(
                        title: item.name,
                        subtitle: Fmt.size(item.size),
                        picked: model.batchImages.contains { $0.fileName == item.name },
                        enabled: true
                    ) {
                        model.toggleBatchImage(ChosenImage(
                            id: "cache:" + item.name,
                            displayName: item.name,
                            detail: item.url.deletingLastPathComponent().path,
                            fileName: item.name,
                            size: item.size,
                            sha256: nil,
                            urls: [],
                            origin: .cache
                        ))
                    }
                }
                Button {
                    model.chooseLocal(url: pickLocalFile())
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "folder")
                        Text(L.t("local.browse"))
                    }
                }
                .buttonStyle(SoftStyle(tint: .ink))
                .accessibilityIdentifier("multi.pickLocal")
            }
        }
    }

    // MARK: 磁盘

    private var driveList: some View {
        FlowStep(number: 2, title: L.t("multi.devices"), hint: "") {
            VStack(alignment: .leading, spacing: 7) {
                if model.devices.isEmpty {
                    Text(L.t("dev.empty"))
                        .font(.system(size: 12))
                        .foregroundColor(Color.ink3)
                }
                ForEach(model.devices) { device in
                    BatchRow(
                        title: device.model,
                        subtitle: "\(device.path) · \(device.sizeText)"
                            + (device.volumeName.map { " · \($0)" } ?? ""),
                        picked: model.batchDevices.contains { $0.id == device.id },
                        // 不能烧的盘 **不给你勾** —— 只读盘、系统盘、虚拟盘。
                        enabled: device.writable
                    ) {
                        model.toggleBatchDevice(device)
                    }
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
        return panel.runModal() == .OK ? (panel.url ?? URL(fileURLWithPath: "/dev/null")) : URL(fileURLWithPath: "/dev/null")
    }
}

/// 批量列表里的一行 —— 左边一个勾选框,右边名字。
struct BatchRow: View {
    let title: String
    let subtitle: String
    let picked: Bool
    let enabled: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: picked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundColor(picked ? Color.accent : Color.ink3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(enabled ? Color.ink : Color.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(picked ? Color.accentSoft : Color.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(picked ? Color.accent.opacity(0.5) : Color.line)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// 右侧的面板 —— 配对、进度、开烧。
struct MultiPanel: View {
    let model: FlasherModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t("multi.title"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.ink)
                Text(L.t("multi.hint"))
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            pairs

            if model.flash == .running {
                progress
            } else {
                action
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: 配对

    @ViewBuilder
    private var pairs: some View {
        if model.batchPairs.isEmpty {
            Text(L.t("multi.empty"))
                .font(.system(size: 12))
                .foregroundColor(Color.ink3)
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.t("multi.pairs"))
                    .font(.system(size: 11))
                    .foregroundColor(Color.ink3)
                ForEach(Array(model.batchPairs.enumerated()), id: \.offset) { index, pair in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color.accent)
                            .frame(width: 16, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pair.image.fileName)
                                .font(.system(size: 12))
                                .foregroundColor(Color.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(pair.device.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color.ink3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if model.batchUnpairedImages > 0 || model.batchUnpairedDevices > 0 {
                    Text(L.t("multi.unpaired",
                             model.batchUnpairedImages, model.batchUnpairedDevices))
                        .font(.system(size: 11))
                        .foregroundColor(Color.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.card))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.line))
        }
    }

    // MARK: 开烧

    @ViewBuilder
    private var action: some View {
        if model.flash == .done {
            HStack(spacing: 9) {
                Image(systemName: model.flashVerified ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(model.flashVerified ? Color.ok : Color.warn)
                Text(model.flashVerified ? L.t("fl.done") : L.t("fl.done.unverified"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.ink)
            }
            Button {
                model.goHome()
            } label: {
                Text(L.t("fl.home"))
            }
            .buttonStyle(PrimaryStyle())
        } else if case .failed(let message) = model.flash {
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
        } else {
            Button {
                model.startBatchFlash()
            } label: {
                Text(L.t("multi.start"))
            }
            .buttonStyle(PrimaryStyle())
            .disabled(!model.batchReady)
            .accessibilityIdentifier("multi.start")

            if !model.batchReady {
                Text(L.t("multi.needBoth", model.batchImages.count, model.batchDevices.count))
                    .font(.system(size: 11))
                    .foregroundColor(Color.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 进度

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "flame")
                    .font(.system(size: 12))
                    .foregroundColor(Color.accent)
                Text(L.t("multi.job", model.batchJobIndex + 1, max(model.batchJobCount, 1)))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.ink)
                Spacer()
                Text("\(Int(model.flashProgress * 100))%")
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.ink)
            }
            Bar(fraction: model.flashProgress, height: 8)
            Text(L.t("fl.written", Fmt.size(model.flashWritten), Fmt.size(model.flashTotal)))
                .font(.system(size: 11))
                .foregroundColor(Color.ink3)
            WritePhases(current: model.flashPhase.step, finished: model.flash == .done)
            Button {
                model.cancelFlash()
            } label: {
                Text(L.t("fl.cancel"))
            }
            .buttonStyle(GhostStyle(tint: .danger))
            .accessibilityIdentifier("multi.cancel")
        }
    }
}
