//! 镜像目录 —— 读自 [`x-cmd/osiso`](https://github.com/x-cmd/osiso)。
//!
//! 数据仓是唯一事实源:命令行、站点、本应用读的是同一份 `catalog.json`。
//! 所以本应用**不内置**任何发行版清单 —— 缺了就去读,读不到就明说。
//!
//! **下载地址是逐文件算出来的** —— 按「源的 base + 文件自己的 path」拼,
//! 不是抄目录里的 `urls`。目录那份曾经整个发行版都用错了同一个地址
//! (见 `x-cmd/osiso` 的提交记录),抄它就会下错文件。

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

const CATALOG_URL: &str = "https://raw.githubusercontent.com/x-cmd/osiso/main/catalog.json";

// ---------------------------------------------------------------- 多语言名字

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct LText {
    pub en: String,
    #[serde(default)]
    pub cn: String,
    #[serde(default)]
    pub ja: Option<String>,
}

impl LText {
    /// 按语言取 —— 没有就退回英文。
    pub fn text(&self, lang: &str) -> &str {
        match lang {
            "cn" if !self.cn.is_empty() => &self.cn,
            "ja" => self.ja.as_deref().unwrap_or(&self.en),
            _ => &self.en,
        }
    }
}

// ---------------------------------------------------------------- 源与文件

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CatalogSource {
    pub id: String,
    /// global / cn
    pub region: String,
    pub name: LText,
    pub base: String,
    /// 某些架构的 base 跟默认的不一样。
    #[serde(default)]
    pub bases: Option<HashMap<String, String>>,
    #[serde(default)]
    pub note: Option<String>,
}

impl CatalogSource {
    pub fn is_china(&self) -> bool {
        self.region == "cn"
    }

    /// 这个架构下的 base。
    fn base_for(&self, arch: Option<&str>) -> &str {
        match (arch, &self.bases) {
            (Some(a), Some(bases)) => bases.get(a).map(|s| s.as_str()).unwrap_or(&self.base),
            _ => &self.base,
        }
    }

    /// 把模板占位符展开。
    fn expanded_base(&self, release: &CatalogRelease, version: &str, arch: Option<&str>) -> String {
        let tpl = self.base_for(arch);
        tpl.replace("%{release}", &release.release)
            .replace("%{version}", version)
            .replace("%{point}", version)
            .replace("%{arch}", arch.unwrap_or(""))
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CatalogFile {
    pub id: String,
    pub name: LText,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub arch: Vec<String>,
    /// 源上的相对路径 —— 可能带目录,比如 `amd64/cd80.iso`。
    pub path: String,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub sha256: String,
    /// 哪些源有这个文件。
    #[serde(rename = "carried-by", default)]
    pub carried_by: Vec<String>,
    /// 源 id → 完整 URL(目录里给的,可能不准 —— 只是兜底)。
    #[serde(default)]
    pub urls: HashMap<String, String>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(rename = "url-cn", default)]
    pub url_cn: Option<String>,
}

impl CatalogFile {
    /// 缓存里的文件名 —— path 的最后一段。
    pub fn file_name(&self) -> String {
        self.path
            .rsplit('/')
            .next()
            .filter(|s| !s.is_empty())
            .unwrap_or(&self.path)
            .to_string()
    }

    /// 这个文件的首选架构。
    pub fn primary_arch(&self) -> Option<&str> {
        self.arch.first().map(|s| s.as_str())
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CatalogRelease {
    pub id: String,
    pub distro: String,
    pub release: String,
    pub name: LText,
    #[serde(default)]
    pub codename: Option<String>,
    #[serde(default)]
    pub released: Option<String>,
    #[serde(default)]
    pub eol: Option<String>,
    #[serde(default)]
    pub homepage: Option<String>,
    #[serde(default)]
    pub arch: Vec<String>,
    #[serde(rename = "default")]
    pub default_source: String,
    #[serde(rename = "cn-default", default)]
    pub cn_default: Option<String>,
    #[serde(default)]
    pub sources: Vec<CatalogSource>,
    #[serde(default)]
    pub files: Vec<CatalogFile>,
}

impl CatalogRelease {
    fn source(&self, id: &str) -> Option<&CatalogSource> {
        self.sources.iter().find(|s| s.id == id)
    }

    /// 这个文件可以用的下载地址,按优先级排好。
    ///
    /// 顺序是:想要的地区优先 → 默认源 → 其余的(中国的排前面)。
    pub fn urls_for(&self, file: &CatalogFile, prefer_cn: bool) -> Vec<String> {
        let mut ordered: Vec<&CatalogSource> = Vec::new();
        let (preferred, secondary) = if prefer_cn {
            (self.cn_default.as_deref(), Some(self.default_source.as_str()))
        } else {
            (Some(self.default_source.as_str()), self.cn_default.as_deref())
        };
        for id in [preferred, secondary].into_iter().flatten() {
            if let Some(s) = self.source(id) {
                if !ordered.iter().any(|x| x.id == s.id) {
                    ordered.push(s);
                }
            }
        }
        for s in &self.sources {
            if ordered.iter().any(|x| x.id == s.id) {
                continue;
            }
            if s.is_china() == prefer_cn {
                ordered.push(s);
            }
        }

        let mut out: Vec<String> = Vec::new();
        for s in ordered {
            if !file.carried_by.is_empty() && !file.carried_by.contains(&s.id) {
                continue;
            }
            let base = s.expanded_base(self, &file.version, file.primary_arch());
            let u = if base.ends_with('/') {
                format!("{base}{}", file.path)
            } else {
                format!("{base}/{}", file.path)
            };
            if !out.contains(&u) {
                out.push(u);
            }
        }

        // 兜底:目录里给的地址,只有确实指向本文件才算数。
        let mut keys: Vec<&String> = file.urls.keys().collect();
        keys.sort();
        for k in keys {
            let u = &file.urls[k];
            if !out.contains(u) && u.ends_with(&format!("/{}", file.path)) {
                out.push(u.clone());
            }
        }
        out
    }

    /// 某个源提供这个文件时,它的完整地址。
    pub fn url_for_source(&self, file: &CatalogFile, source_id: &str) -> Option<String> {
        let s = self.source(source_id)?;
        let base = s.expanded_base(self, &file.version, file.primary_arch());
        Some(if base.ends_with('/') {
            format!("{base}{}", file.path)
        } else {
            format!("{base}/{}", file.path)
        })
    }
}

// ---------------------------------------------------------------- 搜索

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Region {
    China,
    Global,
}

impl Region {
    pub fn prefer_cn(self) -> bool {
        self == Region::China
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum CatalogSort {
    ReleaseDesc,
    SizeAsc,
    SizeDesc,
    Name,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogQuery {
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub distros: Vec<String>,
    #[serde(default)]
    pub arch: Option<String>,
    #[serde(default)]
    pub region: Option<Region>,
    #[serde(default)]
    pub only_cached: bool,
    #[serde(default)]
    pub sort: Option<CatalogSort>,
}

/// 搜索结果:按发行版分组。
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogGroup {
    pub release: CatalogRelease,
    pub files: Vec<CatalogFile>,
}

/// 整个目录。
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CatalogData {
    pub releases: Vec<CatalogRelease>,
}

/// 目录的索引视图 —— 给界面用。
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogIndex {
    pub releases: Vec<CatalogRelease>,
    /// 目录里出现过的发行版(去重、排序)。
    pub distros: Vec<String>,
    /// 目录里出现过的架构。
    pub arches: Vec<String>,
}

/// 取目录。网络不通就用上次缓存的副本;再没有才报错。
pub fn fetch() -> Result<CatalogData, String> {
    match ureq::get(CATALOG_URL).call() {
        Ok(resp) => {
            let mut body = resp.into_body();
            let bytes = body
                .read_to_vec()
                .map_err(|e| format!("读镜像目录失败: {e}"))?;
            let data: CatalogData =
                serde_json::from_slice(&bytes).map_err(|e| format!("镜像目录格式不对: {e}"))?;
            crate::cache::save_catalog(&bytes);
            Ok(data)
        }
        Err(e) => match crate::cache::load_catalog() {
            Some(bytes) => serde_json::from_slice::<CatalogData>(&bytes)
                .map_err(|e| format!("缓存的镜像目录格式不对: {e}")),
            None => Err(format!("取镜像目录失败: {e}")),
        },
    }
}

/// 目录的索引视图。
pub fn index(data: &CatalogData) -> CatalogIndex {
    let mut distros: Vec<String> = data.releases.iter().map(|r| r.distro.clone()).collect();
    distros.sort();
    distros.dedup();
    let mut arches: Vec<String> = data
        .releases
        .iter()
        .flat_map(|r| r.files.iter())
        .flat_map(|f| f.arch.iter().cloned())
        .collect();
    arches.sort();
    arches.dedup();
    CatalogIndex {
        releases: data.releases.clone(),
        distros,
        arches,
    }
}

/// 按条件筛。
///
/// 关键词是"宽松"的:同时看发行版、版本、代号、文件名、版本类型、架构;
/// 空格分词,每个词都要命中。
pub fn search(
    data: &CatalogData,
    query: &CatalogQuery,
    cached: &[String],
    lang: &str,
) -> Vec<CatalogGroup> {
    let sort = query.sort.unwrap_or(CatalogSort::ReleaseDesc);

    let mut groups: Vec<CatalogGroup> = Vec::new();
    for release in &data.releases {
        if !query.distros.is_empty() && !query.distros.contains(&release.distro) {
            continue;
        }
        let mut files: Vec<CatalogFile> = Vec::new();
        for file in &release.files {
            if let Some(arch) = &query.arch {
                if !file.arch.contains(arch) {
                    continue;
                }
            }
            if query.only_cached && !cached.contains(&file.file_name()) {
                continue;
            }
            if !matches(file, release, &query.text, lang) {
                continue;
            }
            files.push(file.clone());
        }
        if files.is_empty() {
            continue;
        }
        groups.push(CatalogGroup {
            release: release.clone(),
            files,
        });
    }

    match sort {
        CatalogSort::ReleaseDesc => {
            groups.sort_by(|a, b| {
                a.release
                    .distro
                    .cmp(&b.release.distro)
                    .then_with(|| compare_version(&b.release.release, &a.release.release))
            });
        }
        CatalogSort::Name => {
            groups.sort_by(|a, b| a.release.name.text(lang).cmp(b.release.name.text(lang)));
        }
        CatalogSort::SizeAsc | CatalogSort::SizeDesc => {
            let dir = if sort == CatalogSort::SizeAsc { 1 } else { -1 };
            groups.sort_by(|a, b| {
                let sa = a.files.iter().map(|f| f.size).min().unwrap_or(0);
                let sb = b.files.iter().map(|f| f.size).min().unwrap_or(0);
                sa.cmp(&sb)
                    .then_with(|| dir.cmp(&0))
                    .then_with(|| a.release.name.text(lang).cmp(b.release.name.text(lang)))
            });
        }
    }
    groups
}

fn matches(file: &CatalogFile, release: &CatalogRelease, keyword: &str, lang: &str) -> bool {
    let k = keyword.trim().to_lowercase();
    if k.is_empty() {
        return true;
    }
    let haystack = [
        release.distro.clone(),
        release.release.clone(),
        release.codename.clone().unwrap_or_default(),
        release.name.en.clone(),
        release.name.cn.clone(),
        release.name.ja.clone().unwrap_or_default(),
        file.id.clone(),
        file.path.clone(),
        file.version.clone(),
        file.name.en.clone(),
        file.name.cn.clone(),
        file.name.ja.clone().unwrap_or_default(),
        file.arch.join(" "),
        file.name.text(lang).to_string(),
    ];
    let haystack: Vec<String> = haystack.into_iter().map(|s| s.to_lowercase()).collect();

    for term in k.split_whitespace() {
        if !haystack.iter().any(|h| h.contains(term)) {
            return false;
        }
    }
    true
}

/// 版本号比较 —— "20.04" < "22.04" < "24.04";不是数字就按字符串比。
fn compare_version(a: &str, b: &str) -> std::cmp::Ordering {
    let pa: Vec<Option<u64>> = a.split('.').map(|s| s.parse::<u64>().ok()).collect();
    let pb: Vec<Option<u64>> = b.split('.').map(|s| s.parse::<u64>().ok()).collect();
    if pa.iter().all(|x| x.is_some()) && pb.iter().all(|x| x.is_some()) {
        for (x, y) in pa.iter().zip(pb.iter()) {
            if x != y {
                return x.cmp(y);
            }
        }
        if pa.len() != pb.len() {
            return pa.len().cmp(&pb.len());
        }
    }
    a.cmp(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn release() -> CatalogRelease {
        CatalogRelease {
            id: "openbsd-8".into(),
            distro: "openbsd".into(),
            release: "8.0".into(),
            name: LText {
                en: "OpenBSD 8.0".into(),
                cn: "OpenBSD 8.0".into(),
                ja: None,
            },
            codename: None,
            released: None,
            eol: None,
            homepage: None,
            arch: vec!["amd64".into()],
            default_source: "official".into(),
            cn_default: Some("tuna".into()),
            sources: vec![
                CatalogSource {
                    id: "official".into(),
                    region: "global".into(),
                    name: LText {
                        en: "CDN".into(),
                        cn: "CDN".into(),
                        ja: None,
                    },
                    base: "https://cdn.openbsd.org/pub/OpenBSD/%{release}/".into(),
                    bases: None,
                    note: None,
                },
                CatalogSource {
                    id: "tuna".into(),
                    region: "cn".into(),
                    name: LText {
                        en: "TUNA".into(),
                        cn: "TUNA".into(),
                        ja: None,
                    },
                    base: "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/%{release}/".into(),
                    bases: None,
                    note: None,
                },
            ],
            files: vec![
                CatalogFile {
                    id: "install-amd64".into(),
                    name: LText {
                        en: "Install".into(),
                        cn: "安装".into(),
                        ja: None,
                    },
                    version: "8.0".into(),
                    arch: vec!["amd64".into()],
                    path: "amd64/install80.iso".into(),
                    size: 832_565_248,
                    sha256: "a".repeat(64),
                    carried_by: vec!["official".into(), "tuna".into()],
                    urls: HashMap::new(),
                    url: None,
                    url_cn: None,
                },
                CatalogFile {
                    id: "cd-amd64".into(),
                    name: LText {
                        en: "CD".into(),
                        cn: "CD".into(),
                        ja: None,
                    },
                    version: "8.0".into(),
                    arch: vec!["amd64".into()],
                    path: "amd64/cd80.iso".into(),
                    size: 12_034_048,
                    sha256: "b".repeat(64),
                    carried_by: vec!["official".into(), "tuna".into()],
                    urls: HashMap::new(),
                    url: None,
                    url_cn: None,
                },
            ],
        }
    }

    #[test]
    fn each_file_gets_its_own_url() {
        let r = release();
        assert_eq!(
            r.urls_for(&r.files[0], true)[0],
            "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/8.0/amd64/install80.iso"
        );
        assert_eq!(
            r.urls_for(&r.files[1], true)[0],
            "https://mirrors.tuna.tsinghua.edu.cn/OpenBSD/8.0/amd64/cd80.iso"
        );
    }

    #[test]
    fn every_url_ends_with_the_files_own_path() {
        let r = release();
        for f in &r.files {
            for u in r.urls_for(f, true) {
                assert!(u.ends_with(&format!("/{}", f.path)), "{u}");
            }
        }
    }

    #[test]
    fn china_region_prefers_the_chinese_mirror() {
        let r = release();
        assert!(r.urls_for(&r.files[1], true)[0].contains("tuna.tsinghua"));
        assert!(r.urls_for(&r.files[1], false)[0].contains("cdn.openbsd.org"));
    }

    #[test]
    fn placeholders_are_expanded() {
        let r = release();
        let u = &r.urls_for(&r.files[0], false)[0];
        assert!(!u.contains("%{"));
        assert!(u.contains("/8.0/"));
    }

    #[test]
    fn file_name_is_the_last_path_component() {
        let r = release();
        assert_eq!(r.files[0].file_name(), "install80.iso");
        assert_eq!(r.files[1].file_name(), "cd80.iso");
    }
}
