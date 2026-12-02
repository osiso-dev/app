//! 镜像目录 —— 读自 [`x-cmd/osiso`](https://github.com/x-cmd/osiso)。
//!
//! 数据仓是唯一事实源:命令行、站点、本应用读的是同一份 `catalog.json`。
//! 所以本应用**不内置**任何发行版清单 —— 缺了就去读,读不到就明说。

use serde::Deserialize;

const CATALOG_URL: &str = "https://raw.githubusercontent.com/x-cmd/osiso/main/catalog.json";

#[derive(Debug, Deserialize)]
pub struct CatalogFile {
    pub id: String,
    #[serde(default)]
    pub size: Option<u64>,
    #[serde(default)]
    pub urls: std::collections::HashMap<String, String>,
    #[serde(default, rename = "url")]
    pub default_url: Option<String>,
    #[serde(default, rename = "url-cn")]
    pub cn_url: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct CatalogRelease {
    pub id: String,
    pub distro: String,
    pub release: String,
    #[serde(default)]
    pub files: Vec<CatalogFile>,
}

/// 目录里挑出来的一个可下载项。
#[derive(Debug, Clone)]
pub struct Pick {
    /// 给人看的名字。
    pub label: String,
    /// 下载地址。
    pub url: String,
}

/// 取目录并整理成可下载项。
///
/// 默认给**中国区**的源 —— 从国内拉一个几 GB 的镜像,官方源可能要走一小时,
/// TUNA 上是几分钟。这个优先级是项目定的,不是随手选的。
pub fn fetch() -> Result<Vec<Pick>, String> {
    let body = ureq::get(CATALOG_URL)
        .call()
        .map_err(|e| format!("取镜像目录失败: {e}"))?
        .body_mut()
        .read_to_string()
        .map_err(|e| format!("读镜像目录失败: {e}"))?;

    let catalog: serde_json::Value =
        serde_json::from_str(&body).map_err(|e| format!("镜像目录格式不对: {e}"))?;

    let releases: Vec<CatalogRelease> = serde_json::from_value(catalog["releases"].clone())
        .map_err(|e| format!("镜像目录格式不对: {e}"))?;

    let mut picks = Vec::new();
    for r in releases {
        // 名字要短 —— 界面上是一行,放不下 "Ubuntu 24.04 LTS (Noble Numbat) — desktop-amd64"
        let mut short = r.distro.clone();
        if let Some(c) = short.get(0..1) {
            short.replace_range(0..1, &c.to_uppercase());
        }
        let head = if r.release.is_empty() {
            r.id.clone()
        } else {
            format!("{short} {}", r.release)
        };

        for f in r.files {
            let url = f
                .cn_url
                .clone()
                .or_else(|| f.default_url.clone())
                .or_else(|| f.urls.get("tuna").cloned())
                .or_else(|| f.urls.values().next().cloned());
            if let Some(url) = url {
                let size = f
                    .size
                    .map(|b| format!(" · {}", crate::disk::human_size(b)))
                    .unwrap_or_default();
                picks.push(Pick {
                    label: format!("{head} · {}{size}", f.id),
                    url,
                });
            }
        }
    }

    if picks.is_empty() {
        return Err("镜像目录里没有可下载项".into());
    }
    Ok(picks)
}
