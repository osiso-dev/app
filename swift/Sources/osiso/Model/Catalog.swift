import Foundation
import Combine
import Observation

/// 目录里的多语言名字。
struct LText: Codable, Hashable {
    let en: String
    let cn: String
    let ja: String?

    init(en: String, cn: String, ja: String? = nil) {
        self.en = en
        self.cn = cn
        self.ja = ja
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        en = (try? c.decode(String.self, forKey: .en)) ?? ""
        cn = (try? c.decode(String.self, forKey: .cn)) ?? en
        ja = try? c.decode(String.self, forKey: .ja)
    }

    /// 按语言取 —— 没有就退回英文。
    func text(_ lang: String) -> String {
        switch lang {
        case "cn": return cn.isEmpty ? en : cn
        case "ja": return ja ?? en
        default: return en
        }
    }
}

/// 一个下载源(官方站 or 国内镜像站)。
struct CatalogSource: Codable, Hashable, Identifiable {
    let id: String
    /// global / cn
    let region: String
    let name: LText
    let base: String
    /// 某些架构的 base 跟默认的不一样。
    let bases: [String: String]?
    let note: String?

    var isChina: Bool { region == "cn" }

    /// 这个架构下的 base。
    func baseFor(arch: String?) -> String {
        if let arch, let b = bases?[arch] { return b }
        return base
    }

    /// 把模板占位符展开。
    func expandedBase(release: CatalogRelease, version: String, arch: String?) -> String {
        baseFor(arch: arch)
            .replacingOccurrences(of: "%{release}", with: release.release)
            .replacingOccurrences(of: "%{version}", with: version)
            .replacingOccurrences(of: "%{point}", with: version)
            .replacingOccurrences(of: "%{arch}", with: arch ?? "")
    }
}

/// 一个可下载的镜像文件。
struct CatalogFile: Codable, Hashable, Identifiable {
    let id: String
    let name: LText
    let version: String
    let arch: [String]
    /// 源上的相对路径 —— 可能带目录,比如 `amd64/cd80.iso`。
    let path: String
    let size: UInt64
    let sha256: String
    /// 哪些源有这个文件。
    let carriedBy: [String]
    /// 源 id → 完整 URL(目录里给的,可能有误 —— 只是个兜底)。
    let urls: [String: String]
    let url: String?
    let urlCN: String?

    enum CodingKeys: String, CodingKey {
        case id, name, version, arch, path, size, sha256, urls, url
        case carriedBy = "carried-by"
        case urlCN = "url-cn"
    }

    /// 缓存里的文件名 —— path 的最后一段。
    var fileName: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// 目录里记的体积与源不一致时给个提示。
    func sizeText(_ lang: String) -> String { name.text(lang) }
}

/// 一个发行版的一个版本。
struct CatalogRelease: Codable, Hashable, Identifiable {
    let id: String
    let distro: String
    let release: String
    let name: LText
    let codename: String?
    let released: String?
    let eol: String?
    let homepage: String?
    let arch: [String]
    let `default`: String
    let cnDefault: String?
    let sources: [CatalogSource]
    let files: [CatalogFile]

    enum CodingKeys: String, CodingKey {
        case id, distro, release, name, codename, released, eol, homepage, arch, sources, files
        case `default` = "default"
        case cnDefault = "cn-default"
    }

    var chinaSource: CatalogSource? {
        sources.first { $0.id == cnDefault } ?? sources.first { $0.isChina }
    }

    /// 这个文件可以用的下载地址,按优先级排好。
    ///
    /// **URL 是按「源的 base + 文件的 path」算出来的**,不是从目录的 `urls`
    /// 里抄的 —— 目录那份曾经整个发行版都用错了同一个地址。
    /// 目录里的 `urls` 只在它确实指向本文件时才作为兜底。
    func urls(for file: CatalogFile, preferCN: Bool) -> [String] {
        // 源的顺序:想要的地区优先,其次默认源,最后其余的。
        var ordered: [CatalogSource] = []
        let preferred = preferCN ? cnDefault : `default`
        let secondary = preferCN ? `default` : cnDefault
        for id in [preferred, secondary] {
            if let id, let s = sources.first(where: { $0.id == id }) { ordered.append(s) }
        }
        ordered += sources.filter { s in
            s.id != preferred && s.id != secondary && (preferCN ? s.isChina : !s.isChina)
        }
        ordered += sources.filter { s in s.id != preferred && s.id != secondary && (preferCN ? !s.isChina : s.isChina) }

        var out: [String] = []
        for s in ordered {
            guard file.carriedBy.contains(s.id) else { continue }
            let base = s.expandedBase(release: self, version: file.version, arch: file.arch.first)
            let u = base.hasSuffix("/") ? base + file.path : base + "/" + file.path
            if !out.contains(u) { out.append(u) }
        }

        // 兜底:目录里给的地址,只有确实指向本文件才算数。
        for (_, u) in file.urls.sorted(by: { $0.key < $1.key })
        where !out.contains(u) && u.hasSuffix("/" + file.path) {
            out.append(u)
        }
        return out
    }

    /// 某个源提供这个文件时的完整地址 —— 给「让用户自己选源」用。
    func url(for file: CatalogFile, sourceId: String) -> String? {
        guard let s = sources.first(where: { $0.id == sourceId }) else { return nil }
        guard file.carriedBy.isEmpty || file.carriedBy.contains(sourceId) else { return nil }
        let base = s.expandedBase(release: self, version: file.version, arch: file.arch.first)
        return base.hasSuffix("/") ? base + file.path : base + "/" + file.path
    }

    /// 提供这个文件的源(按目录里的顺序)。
    func sources(for file: CatalogFile) -> [CatalogSource] {
        sources.filter { file.carriedBy.isEmpty || file.carriedBy.contains($0.id) }
    }
}

/// 目录本身。
struct CatalogData: Codable {
    let releases: [CatalogRelease]
}

// MARK: - 地区

/// 下载源偏好。
enum Region: String, CaseIterable, Identifiable, Hashable {
    case china
    case global

    var id: String { rawValue }

    var label: String {
        switch self {
        case .china: return L.t("det.region.cn")
        case .global: return L.t("det.region.global")
        }
    }
}

// MARK: - 搜索条件

/// 镜像库里的筛选条件。
struct CatalogQuery: Equatable {
    var text: String = ""
    /// 勾选的发行版;空 = 全部。
    var distros: Set<String> = []
    /// 架构;nil = 全部。
    var arch: String? = nil
    var region: Region = .china
    var onlyCached: Bool = false
    var sort: CatalogSort = .releaseDesc

    var isFiltered: Bool {
        !text.isEmpty || !distros.isEmpty || arch != nil || onlyCached
    }
}

/// 排序方式。
enum CatalogSort: String, CaseIterable, Identifiable {
    case releaseDesc, sizeAsc, sizeDesc, name

    var id: String { rawValue }

    var label: String {
        switch self {
        case .releaseDesc: return L.t("lib.sort.release")
        case .sizeAsc: return L.t("lib.sort.sizeAsc")
        case .sizeDesc: return L.t("lib.sort.sizeDesc")
        case .name: return L.t("lib.sort.name")
        }
    }
}

/// 搜索结果:按发行版分组。
struct CatalogGroup: Identifiable, Equatable {
    let release: CatalogRelease
    var files: [CatalogFile]

    var id: String { release.id }
}

// MARK: - 目录仓库

/// 镜像目录 —— 读自 x-cmd/osiso(唯一事实源)。
///
/// 本程序**不内置**任何发行版清单:缺了就去读,读不到就用上次缓存的,
/// 再读不到才明说。
@MainActor
@Observable
final class CatalogStore {

    static let remote = URL(string:
        "https://raw.githubusercontent.com/x-cmd/osiso/main/catalog.json")!

    private(set) var releases: [CatalogRelease] = []
    private(set) var loading = false
    private(set) var error: String?
    /// 用的是缓存的目录(网络没通)。
    private(set) var offline = false
    private(set) var updatedAt: Date?

    /// 目录里的发行版名字(去重、按字母排)。
    var distros: [String] {
        Array(Set(releases.map { $0.distro })).sorted()
    }

    /// 目录里出现过的架构。
    var arches: [String] {
        Array(Set(releases.flatMap { $0.files.flatMap { $0.arch } })).sorted()
    }

    // MARK: 读取

    func load(force: Bool = false) async {
        if !releases.isEmpty && !force { return }
        loading = true
        error = nil
        defer { loading = false }

        // 先试网络 —— 通了就顺便把目录存一份,断网时还能用。
        if let data = try? await URLSession.shared.data(from: Self.remote).0,
           let parsed = try? JSONDecoder().decode(CatalogData.self, from: data) {
            releases = parsed.releases
            offline = false
            updatedAt = Date()
            Cache.saveCatalog(data)
            return
        }

        // 网络不通 —— 退到本地缓存。
        if let data = Cache.loadCatalog(),
           let parsed = try? JSONDecoder().decode(CatalogData.self, from: data) {
            releases = parsed.releases
            offline = true
            updatedAt = Cache.catalogModified()
            return
        }

        error = L.t("lib.error")
    }

    /// 塞一份演示目录 —— 快照和文档用,不用联网。
    func loadDemo() {
        func src(_ id: String, _ region: String, _ cn: String, _ en: String, _ base: String) -> CatalogSource {
            CatalogSource(id: id, region: region, name: LText(en: en, cn: cn), base: base, bases: nil, note: nil)
        }
        /// 造一个文件条目。`path` 省略时用 "<id>.iso"。
        func file(_ id: String, _ en: String, _ cn: String, _ ver: String, _ arch: [String],
                  _ size: UInt64, _ sha: String, _ urls: [String: String], _ carried: [String],
                  path: String? = nil) -> CatalogFile {
            CatalogFile(id: id, name: LText(en: en, cn: cn), version: ver, arch: arch,
                        path: path ?? "\(id).iso", size: size, sha256: sha,
                        carriedBy: carried, urls: urls, url: urls.values.first, urlCN: urls["tuna"])
        }
        releases = [
            CatalogRelease(
                id: "ubuntu-24.04", distro: "ubuntu", release: "24.04",
                name: LText(en: "Ubuntu 24.04 LTS (Noble Numbat)", cn: "Ubuntu 24.04 LTS(Noble Numbat)"),
                codename: "noble", released: "2025-04-25", eol: "2029-04-25",
                homepage: "https://ubuntu.com/", arch: ["amd64", "arm64"],
                default: "official", cnDefault: "tuna",
                sources: [
                    src("official", "global", "Ubuntu 官方下载", "Ubuntu Official Downloads",
                        "https://releases.ubuntu.com/24.04/"),
                    src("tuna", "cn", "清华大学 TUNA", "TUNA — Tsinghua Open Source Mirror",
                        "https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/24.04/"),
                ],
                files: [
                    file("desktop-amd64", "Desktop image", "桌面版镜像", "24.04.5.1", ["amd64"],
                         6_250_332_160,
                         "4da4a0c9b8a2e1f0c3d5e7a9b1c3d5e7f9a1b3c5d7e9f1a3b5c7d9e1f3a5b7c9d",
                         ["official": "https://releases.ubuntu.com/24.04/ubuntu-24.04.5.1-desktop-amd64.iso",
                          "tuna": "https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/24.04/ubuntu-24.04.5.1-desktop-amd64.iso"],
                         ["official", "tuna"]),
                    file("live-server-amd64", "Server image (live installer)", "服务器版(实时安装器)", "24.04.5", ["amd64"],
                         4_080_486_400,
                         "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809",
                         ["official": "https://releases.ubuntu.com/24.04/ubuntu-24.04.5-live-server-amd64.iso",
                          "tuna": "https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/24.04/ubuntu-24.04.5-live-server-amd64.iso"],
                         ["official", "tuna"]),
                    file("desktop-arm64", "Desktop image (ARM64)", "桌面版镜像(ARM64)", "24.04.5", ["arm64"],
                         3_967_463_424,
                         "2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091a",
                         ["official": "https://releases.ubuntu.com/24.04/ubuntu-24.04.5-desktop-arm64.iso"],
                         ["official"]),
                ]
            ),
            CatalogRelease(
                id: "debian-13", distro: "debian", release: "13",
                name: LText(en: "Debian 13 (Trixie)", cn: "Debian 13(Trixie)"),
                codename: "trixie", released: "2025-08-09", eol: "2028-06-30",
                homepage: "https://www.debian.org/", arch: ["amd64"],
                default: "official", cnDefault: "tuna",
                sources: [
                    src("official", "global", "Debian CD 镜像归档", "Debian CD image archive",
                        "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/"),
                    src("tuna", "cn", "清华大学 TUNA", "TUNA — Tsinghua Open Source Mirror",
                        "https://mirrors.tuna.tsinghua.edu.cn/debian-cd/current/amd64/iso-cd/"),
                ],
                files: [
                    file("netinst-amd64", "Network installer (smallest)", "网络安装器(最小)", "13.8.0", ["amd64"],
                         794_820_608,
                         "3770c7a54890f7574a68a8b402e553806a81d6bccfb379554caad3a9a857931e",
                         ["official": "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.8.0-amd64-netinst.iso",
                          "tuna": "https://mirrors.tuna.tsinghua.edu.cn/debian-cd/current/amd64/iso-cd/debian-13.8.0-amd64-netinst.iso"],
                         ["official", "tuna"]),
                    file("edu-amd64", "Education desktop", "教育版桌面", "13.8.0", ["amd64"],
                         804_257_792,
                         "b8b776f7bf1445b8712e3bd8be2b0f4bb91b1e2f9d0e1a2b3c4d5e6f708192a3b4c",
                         ["official": "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-edu-13.8.0-amd64-netinst.iso",
                          "tuna": "https://mirrors.tuna.tsinghua.edu.cn/debian-cd/current/amd64/iso-cd/debian-edu-13.8.0-amd64-netinst.iso"],
                         ["official", "tuna"]),
                ]
            ),
            CatalogRelease(
                id: "openbsd-8", distro: "openbsd", release: "8.0",
                name: LText(en: "OpenBSD 8.0", cn: "OpenBSD 8.0"),
                codename: nil, released: "2025-07-03", eol: nil,
                homepage: "https://www.openbsd.org/", arch: ["amd64"],
                default: "official", cnDefault: "tuna",
                sources: [
                    src("official", "global", "OpenBSD 官方 CDN", "OpenBSD Official CDN",
                        "https://cdn.openbsd.org/pub/OpenBSD/%{release}/"),
                    src("tuna", "cn", "清华大学 TUNA", "TUNA — Tsinghua Open Source Mirror",
                        "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/%{release}/"),
                ],
                files: [
                    // 路径带目录 —— 缓存里的文件名只取最后一段。
                    file("install-amd64", "Install image", "安装镜像", "8.0",
                         ["amd64"], 832_565_248, String(repeating: "c", count: 64),
                         [:], ["official", "tuna"], path: "amd64/install80.iso"),
                    file("cd-amd64", "CD image (bootable)", "CD 镜像(可引导)", "8.0",
                         ["amd64"], 12_034_048, String(repeating: "d", count: 64),
                         [:], ["official", "tuna"], path: "amd64/cd80.iso"),
                ]
            ),
            CatalogRelease(
                id: "freebsd-15", distro: "freebsd", release: "15.1",
                name: LText(en: "FreeBSD 15.1", cn: "FreeBSD 15.1"),
                codename: nil, released: "2025-07-03", eol: nil,
                homepage: "https://www.freebsd.org/", arch: ["amd64"],
                default: "official", cnDefault: "ustc",
                sources: [
                    src("official", "global", "FreeBSD 官方下载", "FreeBSD Official Releases",
                        "https://download.freebsd.org/releases/amd64/ISO-IMAGES/15.1/"),
                    src("ustc", "cn", "中国科学技术大学", "USTC Open Source Mirror",
                        "https://mirrors.ustc.edu.cn/freebsd/releases/amd64/ISO-IMAGES/15.1/"),
                ],
                files: [
                    file("dvd1-amd64", "DVD image (full documentation and sources)", "DVD 镜像(含完整文档与源码)", "15.1-RELEASE", ["amd64"],
                         4_605_024_256,
                         "c1d2e3f405162738495a6b7c8d9e0f1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4",
                         ["official": "https://download.freebsd.org/releases/amd64/ISO-IMAGES/15.1/FreeBSD-15.1-RELEASE-amd64-dvd1.iso",
                          "ustc": "https://mirrors.ustc.edu.cn/freebsd/releases/amd64/ISO-IMAGES/15.1/FreeBSD-15.1-RELEASE-amd64-dvd1.iso"],
                         ["official", "ustc"]),
                    file("bootonly-amd64", "Boot-only image (smallest, network install)", "仅引导镜像(最小,网络安装)", "15.1-RELEASE", ["amd64"],
                         546_666_496,
                         "d2e3f405162738495a6b7c8d9e0f1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e",
                         ["official": "https://download.freebsd.org/releases/amd64/ISO-IMAGES/15.1/FreeBSD-15.1-RELEASE-amd64-bootonly.iso",
                          "ustc": "https://mirrors.ustc.edu.cn/freebsd/releases/amd64/ISO-IMAGES/15.1/FreeBSD-15.1-RELEASE-amd64-bootonly.iso"],
                         ["official", "ustc"]),
                ]
            ),
        ]
    }

    // MARK: 搜索
    /// 按条件筛出镜像,按发行版分组。
    ///
    /// 搜索是"宽松"的:关键词会同时看发行版、版本、代号、文件名、
    /// 版本类型、架构 —— 用户敲 "ubuntu" "24" "server" 都能命中。
    func search(_ q: CatalogQuery, cached: Set<String>, lang: String) -> [CatalogGroup] {
        var groups: [CatalogGroup] = []

        for release in releases {
            if !q.distros.isEmpty && !q.distros.contains(release.distro) { continue }

            var files: [CatalogFile] = []
            for file in release.files {
                if let arch = q.arch, !file.arch.contains(arch) { continue }
                if q.onlyCached && !cached.contains(file.fileName) { continue }
                if !matches(file: file, release: release, keyword: q.text, lang: lang) { continue }
                files.append(file)
            }
            if files.isEmpty { continue }
            groups.append(CatalogGroup(release: release, files: files))
        }

        // 排序
        switch q.sort {
        case .releaseDesc:
            groups.sort { a, b in
                // 先按发行版,再按版本号(能比数字就比数字)
                if a.release.distro != b.release.distro {
                    return a.release.distro < b.release.distro
                }
                return compareVersion(b.release.release, a.release.release)
            }
        case .name:
            groups.sort { $0.release.name.text(lang) < $1.release.name.text(lang) }
        case .sizeAsc, .sizeDesc:
            let dir = q.sort == .sizeAsc ? 1 : -1
            groups.sort { a, b in
                let sa = a.files.map { $0.size }.min() ?? 0
                let sb = b.files.map { $0.size }.min() ?? 0
                if sa != sb { return sa < sb ? dir > 0 : dir < 0 }
                return a.release.name.text(lang) < b.release.name.text(lang)
            }
        }

        return groups
    }

    /// 关键词匹配。
    private func matches(file: CatalogFile, release: CatalogRelease,
                         keyword: String, lang: String) -> Bool {
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if k.isEmpty { return true }

        // 空格分词 —— 每个词都得在 somewhere 命中。
        let terms = k.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let haystack = [
            release.distro, release.release, release.codename ?? "",
            release.name.en, release.name.cn, release.name.ja ?? "",
            file.id, file.path, file.version,
            file.name.en, file.name.cn, file.name.ja ?? "",
            file.arch.joined(separator: " "),
        ].map { $0.lowercased() }

        for term in terms {
            let hit = haystack.contains { $0.contains(term) }
            if !hit { return false }
        }
        return true
    }

    /// 版本号比较 —— "20.04" < "22.04" < "24.04";不是数字就按字符串比。
    private func compareVersion(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) }
        let pb = b.split(separator: ".").map { Int($0) }
        if pa.allSatisfy({ $0 != nil }) && pb.allSatisfy({ $0 != nil }) {
            for (x, y) in zip(pa, pb) {
                if x! != y! { return x! < y! }
            }
            if pa.count != pb.count { return pa.count < pb.count }
        }
        return a < b
    }
}
