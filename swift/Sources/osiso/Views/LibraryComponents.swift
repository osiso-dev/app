import SwiftUI

// 镜像库的零件:搜索条、筛选条、列表、详情。
// 每一段都是独立的 View 类型 —— 拆开才有个别的失效边界。

/// 搜索框。
struct LibrarySearchBar: View {
    @Binding var searchText: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(Color.ink3)
            TextField(L.t("lib.search.placeholder"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(Color.ink)
                .accessibilityIdentifier("library.search")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color.ink3)
                }
                .buttonStyle(GhostStyle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.card))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.line))
    }
}

/// 发行版 chips + 架构 chips + 排序。
struct LibraryFilterBar: View {
    @Binding var distroFilter: Set<String>
    @Binding var archFilter: String?
    @Binding var sortOrder: CatalogSort
    let distros: [String]
    let arches: [String]

    var body: some View {
        HStack(spacing: 14) {
            Text(L.t("lib.filter.label"))
                .font(.system(size: 10))
                .foregroundColor(Color.ink3)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    chip(text: L.t("lib.filter.all"), id: "library.chip.all", active: distroFilter.isEmpty) {
                        distroFilter.removeAll()
                    }
                    ForEach(distros, id: \.self) { d in
                        chip(text: d.capitalized, id: "library.chip.\(d)", active: distroFilter.contains(d)) {
                            if distroFilter.contains(d) {
                                distroFilter.remove(d)
                            } else {
                                distroFilter.insert(d)
                            }
                        }
                    }
                }
            }
            .frame(height: 24)

            Spacer(minLength: 0)

            HStack(spacing: 5) {
                Text(L.t("lib.filter.arch"))
                    .font(.system(size: 11))
                    .foregroundColor(Color.ink3)
                chip(text: L.t("lib.filter.all"), id: "library.chip.archAll", active: archFilter == nil) {
                    archFilter = nil
                }
                ForEach(arches, id: \.self) { a in
                    chip(text: a, id: "library.chip.arch.\(a)", active: archFilter == a) {
                        archFilter = archFilter == a ? nil : a
                    }
                }
            }

            Picker("", selection: $sortOrder) {
                ForEach(CatalogSort.allCases) { s in
                    Text(s.label).tag(s)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }

    private func chip(text: String, id: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundColor(active ? .white : Color.ink2)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(active ? Color.accent : Color.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(active ? Color.clear : Color.line)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// 搜索结果 —— 按发行版分组。
struct LibraryList: View {
    let groups: [CatalogGroup]
    let selected: (releaseId: String, fileId: String)?
    let cached: Set<String>
    let downloadingFile: String?
    let onSelect: (String, String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if groups.isEmpty {
                    EmptyState(
                        icon: "magnifyingglass",
                        title: L.t("lib.empty"),
                        hint: L.t("lib.empty.hint")
                    )
                    .padding(.top, 20)
                } else {
                    ForEach(groups) { group in
                        LibraryGroupSection(
                            group: group,
                            selected: selected,
                            cached: cached,
                            downloadingFile: downloadingFile,
                            onSelect: onSelect
                        )
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(Color.bg)
    }
}

/// 一个发行版的一组镜像。
struct LibraryGroupSection: View {
    let group: CatalogGroup
    let selected: (releaseId: String, fileId: String)?
    let cached: Set<String>
    let downloadingFile: String?
    let onSelect: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            VStack(spacing: 0) {
                ForEach(group.files) { file in
                    LibraryRow(
                        file: file,
                        selected: selected?.releaseId == group.release.id && selected?.fileId == file.id,
                        cached: cached.contains(file.fileName),
                        downloading: downloadingFile == file.fileName,
                        onTap: { onSelect(group.release.id, file.id) }
                    )
                    if file.id != group.files.last?.id {
                        Divider().overlay(Color.line.opacity(0.6))
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.panel))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.line))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(group.release.name.text(L.catalogLang))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.ink)
            if let code = group.release.codename, !code.isEmpty {
                Text(code).font(.system(size: 10)).foregroundColor(Color.ink3)
            }
            if let released = group.release.released {
                Text(released).font(.system(size: 10)).foregroundColor(Color.ink3)
            }
            Spacer(minLength: 0)
        }
    }
}

/// 一行镜像。
struct LibraryRow: View {
    let file: CatalogFile
    let selected: Bool
    let cached: Bool
    let downloading: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "opticaldiscdrive")
                    .font(.system(size: 13))
                    .foregroundColor(selected ? Color.accent : Color.ink3)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.fileName)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(file.name.text(L.catalogLang)) · \(file.version) · \(file.arch.joined(separator: "/"))")
                        .font(.system(size: 10))
                        .foregroundColor(Color.ink3)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if downloading {
                    Badge(text: L.t("lib.badge.downloading"), tint: .accent)
                } else if cached {
                    Badge(text: L.t("lib.badge.cached"), tint: .ok)
                }

                Text(Fmt.size(file.size))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.ink2)
                    .frame(width: 66, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(selected ? Color.accentSoft : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.row.\(file.fileName)")
    }
}

/// 右边那栏 —— 选中镜像的全部信息,以及各个下载源。
struct LibraryDetail: View {
    let model: FlasherModel
    var mode: LibraryView.Mode = .page

    @Environment(DownloadCenter.self) private var downloads

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let pair = model.selectedPair {
                        LibraryDetailHeader(release: pair.release, file: pair.file)
                        LibraryDetailFields(release: pair.release, file: pair.file)
                        LibrarySourceList(
                            release: pair.release,
                            file: pair.file,
                            picked: model.preferredSourceID,
                            onPick: { model.preferSource($0, release: pair.release, file: pair.file) }
                        )
                    } else {
                        EmptyState(icon: "sidebar.right", title: L.t("lib.detail.empty"))
                            .padding(.top, 60)
                    }
                }
                .padding(18)
            }

            if let pair = model.selectedPair {
                Rectangle().fill(Color.line).frame(height: 1)
                LibraryDetailAction(
                    cached: model.cachedNames.contains(pair.file.fileName),
                    onUse: {
                        // choose() 里面已经 refreshCheck() 了 ——
                        // 缓存里有就校验,没有就下载。别再起一次下载。
                        model.choose(release: pair.release, file: pair.file)
                        if mode == .picker { model.dismissLibrary() }
                    }
                )
                .padding(14)
            }
        }
        .background(Color.panel)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.line).frame(width: 1)
        }
    }
}

/// 详情顶部:文件名 + 标签。
struct LibraryDetailHeader: View {
    let release: CatalogRelease
    let file: CatalogFile

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(file.fileName)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Badge(text: release.distro.capitalized, tint: .accent)
                if !file.arch.isEmpty {
                    Badge(text: file.arch.joined(separator: "/"), tint: .ink3)
                }
            }
        }
    }
}

/// 详情里的字段表。
struct LibraryDetailFields: View {
    let release: CatalogRelease
    let file: CatalogFile

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionHead(title: L.t("det.section.info"))
            FieldRow(key: L.t("det.release"), value: release.name.text(L.catalogLang))
            FieldRow(key: L.t("det.releaseVersion"), value: release.release)
            if let code = release.codename, !code.isEmpty {
                FieldRow(key: L.t("det.codename"), value: code)
            }
            FieldRow(key: L.t("det.edition"), value: file.name.text(L.catalogLang))
            FieldRow(key: L.t("det.fileVersion"), value: file.version)
            FieldRow(key: L.t("det.arch"), value: file.arch.joined(separator: " / "))
            FieldRow(key: L.t("det.size"), value: Fmt.sizeExact(file.size))
            if let released = release.released {
                FieldRow(key: L.t("hist.date"), value: released)
            }
            if let eol = release.eol {
                FieldRow(key: L.t("det.eol"), value: eol)
            }
            if let homepage = release.homepage {
                FieldRow(key: L.t("det.homepage"), value: homepage, tint: Color(red: 0.576, green: 0.773, blue: 0.988))
            }
            FieldRow(key: L.t("det.sha"), value: file.sha256, mono: true, copyable: true)
        }
    }
}

/// 各个下载源 —— **点一下就把它排到最前面**。
struct LibrarySourceList: View {
    let release: CatalogRelease
    let file: CatalogFile
    let picked: String?
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionHead(title: L.t("det.source"), hint: L.t("det.sources.count", release.sources.count))
            Text(L.t("det.pickSource"))
                .font(.system(size: 10))
                .foregroundColor(Color.ink3)
            ForEach(release.sources(for: file)) { source in
                LibrarySourceRow(
                    source: source,
                    url: release.url(for: file, sourceId: source.id),
                    picked: picked == source.id,
                    onPick: { onPick(source.id) }
                )
            }
            if release.sources(for: file).isEmpty {
                Text(L.t("det.noSource"))
                    .font(.system(size: 11))
                    .foregroundColor(Color.danger)
            }
        }
    }
}

/// 一个源。
struct LibrarySourceRow: View {
    let source: CatalogSource
    let url: String?
    let picked: Bool
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 7) {
                Badge(
                    text: source.isChina ? L.t("det.region.cn") : L.t("det.region.global"),
                    tint: source.isChina ? Color.warn : Color.ink3
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.name.text(L.catalogLang))
                        .font(.system(size: 11))
                        .foregroundColor(Color.ink2)
                        .lineLimit(1)
                    if let url {
                        Text(Fmt.host(url))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color.ink3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                if picked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color.ok)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 详情底部的那个按钮。
struct LibraryDetailAction: View {
    let cached: Bool
    let onUse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onUse) {
                HStack {
                    Image(systemName: cached ? "checkmark.circle" : "arrow.down.circle")
                    Text(cached ? L.t("det.useCached") : L.t("det.download"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryStyle())
            .accessibilityIdentifier("library.use")

            Text(L.t("det.nextHint"))
                .font(.system(size: 10))
                .foregroundColor(Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 镜像库的三栏切换(目录 / 下载 / 历史)。
struct LibraryTabs: View {
    let current: FlasherModel.LibraryTab
    let onPick: (FlasherModel.LibraryTab) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(FlasherModel.LibraryTab.allCases, id: \.self) { tab in
                LibraryTabButton(
                    title: L.t("lib.tab.\(tab.key)"),
                    id: "library.tab.\(tab.key)",
                    active: current == tab
                ) {
                    onPick(tab)
                }
            }
            Spacer()
        }
    }
}

/// 一栏的按钮。
struct LibraryTabButton: View {
    let title: String
    let id: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundColor(active ? Color.ink : Color.ink3)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(active ? Color.cardActive : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
