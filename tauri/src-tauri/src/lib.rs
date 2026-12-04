// osiso —— Tauri 版。
//
// 前端是纯静态 HTML/CSS/JS(没有打包器),通过 `window.__TAURI__` 调这里的命令。
// 磁盘内核(flasher / disk / catalog)与 macOS 的 Swift 版**行为相同** —— 那是"内核契约":
// 同样的选盘规则、同样的写入语义、同样的校验策略。
//
// **应用自己不下镜像的规矩:** 下载是分段并发的,缓存在 `~/.local/cache/osiso/image`
// —— 与 Swift 版共用同一份缓存,换版不用重下。

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

pub mod cache;
pub mod catalog;
pub mod disk;
pub mod download;
pub mod flasher;
pub mod mcp;
#[cfg(test)]
pub mod stub;

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use tauri::{Emitter, Manager};

use catalog::{CatalogData, CatalogGroup, CatalogIndex, CatalogQuery};

// ---------------------------------------------------------------- 状态

/// 用户设置。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    /// 并发下载路数:1 / 2 / 4。
    pub concurrency: usize,
    /// 下载源偏好:cn / global。
    pub region: String,
    /// 界面语言。
    pub language: String,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            concurrency: 4,
            region: "cn".into(),
            language: "zh".into(),
        }
    }
}

/// 应用的状态。
pub struct AppState {
    catalog: Mutex<Option<CatalogData>>,
    downloads: Mutex<HashMap<String, Arc<download::Download>>>,
    settings: Mutex<Settings>,
}

impl AppState {
    fn new() -> Self {
        AppState {
            catalog: Mutex::new(None),
            downloads: Mutex::new(HashMap::new()),
            settings: Mutex::new(Settings::default()),
        }
    }

    fn catalog_data(&self) -> Result<CatalogData, String> {
        let mut guard = self.catalog.lock().unwrap();
        if let Some(d) = guard.as_ref() {
            return Ok(d.clone());
        }
        let data = catalog::fetch()?;
        *guard = Some(data.clone());
        Ok(data)
    }
}

// ---------------------------------------------------------------- 传输类型

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    pub id: usize,
    pub path: String,
    pub model: String,
    /// 精确字节数。
    pub size_bytes: u64,
    pub size_text: String,
    pub bus: String,
    pub is_internal: bool,
    pub is_system: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ImageInfo {
    pub name: String,
    pub path: String,
    pub size_bytes: u64,
    pub size_text: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FlashProgress {
    pub written: u64,
    pub total: u64,
    pub pct: u32,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadStatus {
    pub state: String,
    pub received: u64,
    pub total: u64,
    pub percent: u32,
    /// 此刻有几段在同时下 —— 量出来的。
    pub active: usize,
    pub error: String,
}

/// 一个下载任务。
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadJobSpec {
    pub file_name: String,
    pub urls: Vec<String>,
    pub size: u64,
    pub sha256: Option<String>,
}

// ---------------------------------------------------------------- 命令

/// 目录的索引(发行版、架构、以及全部条目)。
#[tauri::command]
fn catalog_index(state: tauri::State<'_, AppState>) -> Result<CatalogIndex, String> {
    let data = state.catalog_data()?;
    Ok(catalog::index(&data))
}

/// 按条件搜。
#[tauri::command]
fn catalog_search(
    state: tauri::State<'_, AppState>,
    query: CatalogQuery,
    cached: Vec<String>,
) -> Result<Vec<CatalogGroup>, String> {
    let data = state.catalog_data()?;
    let lang = state.settings.lock().unwrap().language.clone();
    Ok(catalog::search(&data, &query, &cached, &lang))
}

/// 某个文件在各个源上的地址 —— 给"让用户自己选源"用。
#[tauri::command]
fn catalog_sources(
    state: tauri::State<'_, AppState>,
    release_id: String,
    file_id: String,
) -> Result<Vec<CatalogSourceInfo>, String> {
    let data = state.catalog_data()?;
    let release = data
        .releases
        .iter()
        .find(|r| r.id == release_id)
        .ok_or_else(|| format!("目录里没有 {release_id}"))?;
    let file = release
        .files
        .iter()
        .find(|f| f.id == file_id)
        .ok_or_else(|| format!("{release_id} 里没有 {file_id}"))?;

    let mut out = Vec::new();
    for s in &release.sources {
        if !file.carried_by.is_empty() && !file.carried_by.contains(&s.id) {
            continue;
        }
        if let Some(url) = release.url_for_source(file, &s.id) {
            out.push(CatalogSourceInfo {
                id: s.id.clone(),
                name_en: s.name.en.clone(),
                name_cn: s.name.cn.clone(),
                region: s.region.clone(),
                url,
            });
        }
    }
    Ok(out)
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogSourceInfo {
    pub id: String,
    pub name_en: String,
    pub name_cn: String,
    pub region: String,
    pub url: String,
}

/// 读设置 / 改设置。
#[tauri::command]
fn settings_get(state: tauri::State<'_, AppState>) -> Settings {
    state.settings.lock().unwrap().clone()
}

#[tauri::command]
fn settings_set(state: tauri::State<'_, AppState>, settings: Settings) {
    *state.settings.lock().unwrap() = settings;
}

/// 列出可写设备。
#[tauri::command]
fn devices() -> Vec<DeviceInfo> {
    disk::list()
        .into_iter()
        .enumerate()
        .map(|(id, d)| DeviceInfo {
            id,
            path: d.path.clone(),
            model: d.model.clone(),
            size_bytes: d.size_bytes,
            size_text: d.size_text(),
            bus: d.bus.clone(),
            is_internal: d.is_internal,
            is_system: d.is_system,
        })
        .collect()
}

/// 选镜像文件。用 rfd 的原生对话框 —— 与 macOS 版用同一个,保证行为一致。
#[tauri::command]
fn pick_image() -> Option<ImageInfo> {
    let picked = rfd::FileDialog::new()
        .add_filter("磁盘镜像", &["iso", "img", "dmg", "raw"])
        .pick_file()?;
    let name = picked.file_name()?.to_string_lossy().to_string();
    let size = std::fs::metadata(&picked).map(|m| m.len()).unwrap_or(0);
    Some(ImageInfo {
        name,
        path: picked.to_string_lossy().into_owned(),
        size_bytes: size,
        size_text: cache::human_size(size),
    })
}

/// 缓存里已经有的镜像。
#[tauri::command]
fn cached_images() -> Vec<cache::CachedImage> {
    cache::list_cached()
}

/// 缓存占了多少。
#[tauri::command]
fn cache_usage() -> u64 {
    cache::usage()
}

/// 烧录历史。
#[tauri::command]
fn history() -> Vec<cache::HistoryEntry> {
    cache::load_history()
}

/// 清空历史。
#[tauri::command]
fn clear_history() {
    cache::save_history(&[]);
}

/// 开始下载。立刻返回 —— 进度用事件推给前端。
#[tauri::command]
fn start_download(
    app: tauri::AppHandle,
    state: tauri::State<'_, AppState>,
    job: DownloadJobSpec,
) -> Result<String, String> {
    cache::prepare()?;
    let dl = Arc::new(download::Download::new(download::DownloadJob {
        file_name: job.file_name.clone(),
        urls: job.urls.clone(),
        size: job.size,
        sha256: job.sha256.clone(),
    }));
    let id = job.file_name.clone();
    {
        let mut map = state.downloads.lock().unwrap();
        if let Some(old) = map.get(&id) {
            if old.snapshot().phase != download::Phase::Failed(String::new())
                && !matches!(
                    old.snapshot().phase,
                    download::Phase::Done | download::Phase::Cancelled
                )
            {
                return Ok(id); // 已经在下了
            }
        }
        map.insert(id.clone(), dl.clone());
    }

    let concurrency = state.settings.lock().unwrap().concurrency.max(1);
    let app2 = app.clone();
    let dl2 = dl.clone();
    std::thread::spawn(move || {
        let result = download::run(dl2.clone(), concurrency);
        if let Err(e) = result {
            let mut phase = dl2.phase.lock().unwrap();
            if *phase != download::Phase::Cancelled {
                *phase = download::Phase::Failed(e);
            }
        }
        let snap = dl2.snapshot();
        let _ = app2.emit(
            "download-progress",
            DownloadStatus {
                state: phase_name(&snap.phase).to_string(),
                received: snap.received,
                total: snap.total,
                percent: if snap.total > 0 {
                    (snap.received * 100 / snap.total) as u32
                } else {
                    0
                },
                active: snap.active,
                error: match &snap.phase {
                    download::Phase::Failed(m) => m.clone(),
                    _ => String::new(),
                },
            },
        );
    });
    Ok(id)
}

/// 下载状态。
#[tauri::command]
fn download_status(state: tauri::State<'_, AppState>, id: String) -> DownloadStatus {
    let map = state.downloads.lock().unwrap();
    match map.get(&id) {
        Some(dl) => {
            let s = dl.snapshot();
            DownloadStatus {
                state: phase_name(&s.phase).to_string(),
                received: s.received,
                total: s.total,
                percent: if s.total > 0 {
                    (s.received * 100 / s.total) as u32
                } else {
                    0
                },
                active: s.active,
                error: match &s.phase {
                    download::Phase::Failed(m) => m.clone(),
                    _ => String::new(),
                },
            }
        }
        None => DownloadStatus {
            state: "idle".into(),
            received: 0,
            total: 0,
            percent: 0,
            active: 0,
            error: String::new(),
        },
    }
}

/// 取消下载。
#[tauri::command]
fn cancel_download(state: tauri::State<'_, AppState>, id: String) {
    let map = state.downloads.lock().unwrap();
    if let Some(dl) = map.get(&id) {
        dl.cancel();
    }
}

fn phase_name(p: &download::Phase) -> &'static str {
    use download::Phase::*;
    match p {
        Waiting => "waiting",
        Resolving => "resolving",
        Downloading => "downloading",
        Verifying => "verifying",
        Done => "done",
        Cancelled => "cancelled",
        Failed(_) => "failed",
    }
}

/// 开始写入。进度用事件推给前端。
#[tauri::command]
async fn start_flash(
    app: tauri::AppHandle,
    image: String,
    device: String,
) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        flasher::write_image(&PathBuf::from(&image), &device, &mut |written, total| {
            let pct = if total > 0 { (written * 100 / total) as u32 } else { 0 };
            let _ = app.emit("flash-progress", FlashProgress { written, total, pct });
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// 跑起 Tauri 应用。
pub fn run() {
    tauri::Builder::default()
        .manage(AppState::new())
        .invoke_handler(tauri::generate_handler![
            catalog_index,
            catalog_search,
            catalog_sources,
            settings_get,
            settings_set,
            devices,
            pick_image,
            cached_images,
            cache_usage,
            history,
            clear_history,
            start_download,
            download_status,
            cancel_download,
            start_flash,
        ])
        .setup(|app| {
            // 目录在后台拉 —— 别挡住窗口。
            let handle = app.handle().clone();
            std::thread::spawn(move || {
                if let Ok(data) = catalog::fetch() {
                    let state = handle.state::<AppState>();
                    *state.catalog.lock().unwrap() = Some(data);
                }
            });
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("跑不起 osiso");
}
