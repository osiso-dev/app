//! 本地缓存 —— 镜像文件、下载断点、目录副本、烧录历史。
//!
//! 位置:`~/.local/cache/osiso/`
//! ```text
//!   image/      已经下载好的镜像
//!   state/      下载断点(哪些字节段下好了)
//!   catalog.json  目录的本地副本(断网时用)
//!   history.json  烧录历史
//! ```
//!
//! **放在 `~/.local/cache` 下,而不是 macOS 的 `~/Library/Caches`** ——
//! 后者会被系统定期清掉,镜像下几十 GB 再被清掉是白下载。
//!
//! 想换个位置就设 `OSISO_HOME` 环境变量。

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// 缓存根目录。
pub fn root() -> PathBuf {
    if let Ok(dir) = std::env::var("OSISO_HOME") {
        if !dir.is_empty() {
            return PathBuf::from(shellexpand_home(&dir));
        }
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/".into());
    PathBuf::from(home).join(".local/cache/osiso")
}

/// `~` 展开。
fn shellexpand_home(p: &str) -> String {
    if let Some(rest) = p.strip_prefix("~/") {
        let home = std::env::var("HOME").unwrap_or_else(|_| "/".into());
        return PathBuf::from(home).join(rest).to_string_lossy().into_owned();
    }
    p.to_string()
}

pub fn image_dir() -> PathBuf {
    root().join("image")
}

pub fn state_dir() -> PathBuf {
    root().join("state")
}

pub fn catalog_path() -> PathBuf {
    root().join("catalog.json")
}

pub fn history_path() -> PathBuf {
    root().join("history.json")
}

/// 建目录。
pub fn prepare() -> Result<(), String> {
    for d in [root(), image_dir(), state_dir()] {
        fs::create_dir_all(&d).map_err(|e| format!("建不了缓存目录 {}: {e}", d.display()))?;
    }
    Ok(())
}

// ---------------------------------------------------------------- 镜像文件

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedImage {
    pub name: String,
    pub path: String,
    pub size: u64,
    pub modified: Option<u64>,
}

/// 缓存里已经有的镜像。
pub fn list_cached() -> Vec<CachedImage> {
    let mut out = Vec::new();
    let dir = image_dir();
    let entries = match fs::read_dir(&dir) {
        Ok(e) => e,
        Err(_) => return out,
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if name.starts_with('.') {
            continue;
        }
        let meta = match entry.metadata() {
            Ok(m) => m,
            Err(_) => continue,
        };
        if !meta.is_file() || meta.len() == 0 {
            continue;
        }
        let modified = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs());
        out.push(CachedImage {
            name,
            path: entry.path().to_string_lossy().into_owned(),
            size: meta.len(),
            modified,
        });
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// 已经下载过的文件名(给"只看已下载"筛选用)。
pub fn cached_names() -> Vec<String> {
    list_cached().into_iter().map(|c| c.name).collect()
}

/// 缓存里占了多少。
pub fn usage() -> u64 {
    list_cached().iter().map(|c| c.size).sum()
}

/// 某个文件在缓存里吗。
pub fn cached_path(name: &str) -> Option<PathBuf> {
    let p = image_dir().join(name);
    match fs::metadata(&p) {
        Ok(m) if m.len() > 0 => Some(p),
        _ => None,
    }
}

// ---------------------------------------------------------------- 目录副本

pub fn save_catalog(bytes: &[u8]) {
    if prepare().is_err() {
        return;
    }
    let _ = fs::write(catalog_path(), bytes);
}

pub fn load_catalog() -> Option<Vec<u8>> {
    fs::read(catalog_path()).ok()
}

// ---------------------------------------------------------------- 校验记录

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VerificationRecord {
    pub file_name: String,
    pub sha256: String,
    pub size: u64,
    pub date: u64,
}

fn verification_path(sha256: &str) -> PathBuf {
    state_dir().join(format!("verified-{sha256}.json"))
}

/// 这个文件校验过吗(而且大小对得上)。
pub fn verification_record(file_name: &str, sha256: &str, size: u64) -> Option<VerificationRecord> {
    let bytes = fs::read(verification_path(sha256)).ok()?;
    let rec: VerificationRecord = serde_json::from_slice(&bytes).ok()?;
    if rec.file_name == file_name && rec.size == size {
        Some(rec)
    } else {
        None
    }
}

pub fn save_verification_record(file_name: &str, sha256: &str, size: u64) {
    if prepare().is_err() {
        return;
    }
    let rec = VerificationRecord {
        file_name: file_name.to_string(),
        sha256: sha256.to_string(),
        size,
        date: std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0),
    };
    if let Ok(bytes) = serde_json::to_vec(&rec) {
        let _ = fs::write(verification_path(sha256), bytes);
    }
}

// ---------------------------------------------------------------- 历史

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryEntry {
    pub id: String,
    /// 毫秒时间戳。
    pub date: u64,
    pub image: String,
    pub image_size: u64,
    pub sha256: Option<String>,
    pub device: String,
    pub device_model: String,
    pub device_size: u64,
    pub ok: bool,
    pub note: Option<String>,
}

pub fn load_history() -> Vec<HistoryEntry> {
    let bytes = match fs::read(history_path()) {
        Ok(b) => b,
        Err(_) => return Vec::new(),
    };
    serde_json::from_slice(&bytes).unwrap_or_default()
}

pub fn save_history(entries: &[HistoryEntry]) {
    if prepare().is_err() {
        return;
    }
    if let Ok(bytes) = serde_json::to_vec_pretty(entries) {
        let _ = fs::write(history_path(), bytes);
    }
}

/// 字节数转成人看的容量。
pub fn human_size(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = bytes as f64;
    let mut i = 0;
    while v >= 1024.0 && i < UNITS.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 {
        format!("{} {}", bytes, UNITS[0])
    } else {
        format!("{:.2} {}", v, UNITS[i])
    }
}

/// 文件大小。
pub fn file_size(p: &Path) -> Option<u64> {
    fs::metadata(p).ok().map(|m| m.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_lives_under_local_cache() {
        let p = root();
        let s = p.to_string_lossy();
        if std::env::var("OSISO_HOME").is_err() {
            assert!(s.contains(".local/cache/osiso"), "{s}");
        }
    }

    #[test]
    fn human_size_formats() {
        assert_eq!(human_size(0), "0 B");
        assert_eq!(human_size(1024), "1.00 KB");
        assert_eq!(human_size(794_820_608), "758.00 MB");
        assert_eq!(human_size(6_250_332_160), "5.82 GB");
    }
}
