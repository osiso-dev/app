import SwiftUI

/// 镜像库 —— **另一套页面逻辑**,跟刻录主流程分开。
///
/// 三栏:
/// * **目录** —— 找镜像、挑源、挑一个去烧。
/// * **下载** —— 正在下什么、下过什么、并发多少、地区选哪边。
/// * **历史** —— 烧过什么。
///
/// 主流程(Etcher 式三步)里只放"挑一个"这件事;其余的都在这儿。
struct LibraryView: View {
    /// 这个镜像库怎么用。
    enum Mode {
        /// 独立的一页(从顶栏「镜像库」进来)。
        case page
        /// 从主流程里挑一个 —— 挑完就回到主流程。
        case picker
    }

    let model: FlasherModel
    var mode: Mode = .page

    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.line)
            switch model.libraryTab {
            case .catalog: catalog
            case .downloads: downloadsTab
            case .history: historyTab
            }
        }
        .background(Color.bg)
    }

    // MARK: 页头

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if mode == .picker {
                    Button {
                        model.dismissLibrary()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left")
                            Text(L.t("nav.back"))
                        }
                    }
                    .buttonStyle(GhostStyle())
                    .accessibilityIdentifier("library.close")
                }
                Text(L.t("lib.title"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(Color.ink)
                Text(L.t("lib.subtitle", model.groups.reduce(0) { $0 + $1.files.count }))
                    .font(.system(size: 12))
                    .foregroundColor(Color.ink3)
                Spacer()
            }

            // 三栏的切换
            LibraryTabs(current: model.libraryTab) { tab in
                model.libraryTab = tab
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: 目录

    private var catalog: some View {
        VStack(spacing: 0) {
            LibrarySearchBar(
                searchText: Binding(
                    get: { model.searchText },
                    set: { model.searchText = $0; model.scheduleRefresh() }
                )
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 10)

            LibraryFilterBar(
                distroFilter: Binding(
                    get: { model.distroFilter },
                    set: { model.distroFilter = $0; model.scheduleRefresh() }
                ),
                archFilter: Binding(
                    get: { model.archFilter },
                    set: { model.archFilter = $0; model.scheduleRefresh() }
                ),
                sortOrder: Binding(
                    get: { model.sortOrder },
                    set: { model.sortOrder = $0; model.scheduleRefresh() }
                ),
                distros: model.catalog.distros,
                arches: model.catalog.arches
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 12)

            Divider().overlay(Color.line)

            HStack(spacing: 0) {
                LibraryList(
                    groups: model.groups,
                    selected: model.selected,
                    cached: model.cachedNames,
                    downloadingFile: model.downloadingFileName,
                    onSelect: model.selectFile
                )
                LibraryDetail(model: model, mode: mode)
            }
        }
    }

    // MARK: 下载

    /// 下载管理 —— **下载的事都在这儿,主流程不掺和**。
    private var downloadsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHead(title: L.t("lib.downloads.settings"))
                        HStack(spacing: 26) {
                            setting(L.t("rail.concurrency")) {
                                Picker("", selection: Binding(
                                    get: { Settings.shared.concurrency },
                                    set: { Settings.shared.concurrency = $0 }
                                )) {
                                    ForEach(Settings.concurrencyOptions, id: \.self) { n in
                                        Text("\(n)").tag(n)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .controlSize(.small)
                                .frame(width: 150)
                            }
                            setting(L.t("common.region")) {
                                Picker("", selection: Binding(
                                    get: { Settings.shared.region },
                                    set: { Settings.shared.region = $0; model.scheduleRefresh() }
                                )) {
                                    ForEach(Region.allCases) { r in
                                        Text(r.label).tag(r)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .controlSize(.small)
                                .frame(width: 200)
                            }
                            // **关掉校验就没有任何东西能证明"写成功了"。**
                            // 所以这一项摆在最显眼的地方,并且写清楚代价。
                            setting(L.t("set.verify")) {
                                Toggle("", isOn: Binding(
                                    get: { Settings.shared.verifyAfterWrite },
                                    set: { Settings.shared.verifyAfterWrite = $0 }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                        }
                        if !Settings.shared.verifyAfterWrite {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.warn)
                                Text(L.t("set.verify.warn"))
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.warn)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHead(title: L.t("lib.downloads.active"))
                        if let item = model.downloadingItem {
                            FlowDownloadProgress(item: item) {
                                downloads.cancel(item.id)
                            }
                        } else {
                            Text(L.t("lib.downloads.none"))
                                .font(.system(size: 12))
                                .foregroundColor(Color.ink3)
                        }
                    }
                }

                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHead(
                            title: L.t("lib.downloads.cached"),
                            hint: L.t("lib.downloads.cached.hint", model.cached.count, Fmt.size(Cache.usage()))
                        )
                        if model.cached.isEmpty {
                            Text(L.t("local.empty"))
                                .font(.system(size: 12))
                                .foregroundColor(Color.ink3)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(model.cached) { item in
                                    HStack(spacing: 10) {
                                        Image(systemName: "opticaldiscdrive")
                                            .font(.system(size: 12))
                                            .foregroundColor(Color.ink3)
                                        Text(item.name)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundColor(Color.ink)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(Fmt.size(item.size))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(Color.ink2)
                                        Button {
                                            model.chooseCached(item)
                                        } label: {
                                            Text(L.t("nav.select"))
                                        }
                                        .buttonStyle(SoftStyle(tint: .accent))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    if item.id != model.cached.last?.id {
                                        Divider().overlay(Color.line.opacity(0.6))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func setting<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color.ink3)
            content()
        }
    }

    // MARK: 历史

    private var historyTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionHead(
                    title: L.t("hist.title"),
                    hint: L.t("lib.history.hint", model.history.count)
                )
                if model.history.isEmpty {
                    Text(L.t("hist.empty"))
                        .font(.system(size: 12))
                        .foregroundColor(Color.ink3)
                        .padding(.vertical, 20)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.history) { entry in
                            HistoryRow(entry: entry) {
                                model.chooseHistory(entry)
                            }
                            if entry.id != model.history.last?.id {
                                Divider().overlay(Color.line.opacity(0.6))
                            }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.panel))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.line))
                }
            }
            .padding(18)
        }
    }
}

/// 历史里的一行。
struct HistoryRow: View {
    let entry: HistoryEntry
    let onAgain: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(entry.ok ? Color.ok : Color.danger)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.image)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(entry.deviceModel)
                    Text("·")
                    Text(entry.device)
                        .font(.system(size: 10, design: .monospaced))
                    Text("·")
                    Text(Fmt.size(entry.imageSize))
                }
                .font(.system(size: 10))
                .foregroundColor(Color.ink3)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.date(entry.date))
                    .font(.system(size: 10))
                    .foregroundColor(Color.ink3)
                Button(action: onAgain) {
                    Text(L.t("hist.again"))
                }
                .buttonStyle(SoftStyle(tint: .accent))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
