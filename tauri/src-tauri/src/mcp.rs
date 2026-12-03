// 应用内置的 MCP 服务(stdio 传输)。
//
// **为什么应用自己带 MCP,而不是让 agent 去"点屏幕":**
//
// - agent 跟应用的状态机说话,走的是**应用自己的逻辑** —— 不是模拟点击,
//   所以按钮的判定(比如"系统盘不能写"、"U 盘装不下")也一并生效;
// - 界面是静态 HTML/CSS,agent 想看版式,自己用无头浏览器渲染就行
//   (见 scripts/preview.mjs)—— 也不需要屏幕录制权限;
// - 给人用的那个应用,一行 MCP 代码都不受影响:MCP 只在 `--mcp` 启动时开。
//
// **它测的是模型,不是界面** —— 真界面测试是各自的平台那套。
//
// 协议:MCP over stdio = 换行分隔的 JSON-RPC 2.0。

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::sync::{Arc, Mutex};

use serde_json::{json, Value};

use crate::{cache, catalog, disk, download, flasher};

/// 选中的镜像(本地文件或目录里的条目)。
#[derive(Debug, Clone)]
pub struct Chosen {
    pub name: String,
    pub size_bytes: u64,
    pub sha256: Option<String>,
    /// 下载地址;空 = 本地已有的文件。
    pub urls: Vec<String>,
}

/// 共享的状态 —— MCP 工具与界面读的是同一份。
pub struct State {
    pub image: Option<Chosen>,
    pub device: Option<usize>,
    pub devices: Vec<disk::Device>,
    pub downloads: HashMap<String, Arc<download::Download>>,
    pub flashing: bool,
    pub progress: f64,
    pub written: u64,
    pub total: u64,
    pub status: String,
    pub error: String,
}

impl Default for State {
    fn default() -> Self {
        State {
            image: None,
            device: None,
            devices: Vec::new(),
            downloads: HashMap::new(),
            flashing: false,
            progress: 0.0,
            written: 0,
            total: 0,
            status: "准备就绪".into(),
            error: String::new(),
        }
    }
}

/// 跑 MCP 服务(无 GUI)。stdin 读一行一个 JSON-RPC,stdout 回一行一个。
pub fn run() {
    let state = Arc::new(Mutex::new(State::default()));

    // 目录先拉下来 —— 工具调用可能比它先到。
    let catalog_data = catalog::fetch().ok();

    let stdin = std::io::stdin();
    let mut out = std::io::stdout();

    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Ok(msg) = serde_json::from_str::<Value>(line) else { continue };

        let method = msg.get("method").and_then(Value::as_str).unwrap_or("");
        let id = msg.get("id").cloned();

        match method {
            "initialize" => reply(
                &mut out,
                id,
                json!({
                    "protocolVersion": "2024-11-05",
                    "capabilities": { "tools": { "listChanged": false } },
                    "serverInfo": { "name": "osiso", "version": "0.2.0" },
                }),
            ),
            "notifications/initialized" => {}
            "tools/list" => reply(&mut out, id, json!({ "tools": tool_definitions() })),
            "tools/call" => {
                let params = msg.get("params").cloned().unwrap_or(Value::Null);
                let name = params
                    .get("name")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let args = params
                    .get("arguments")
                    .cloned()
                    .unwrap_or(Value::Object(Default::default()));
                let (text, is_error) = call(&state, &catalog_data, &name, &args);
                reply(
                    &mut out,
                    id,
                    json!({
                        "content": [{ "type": "text", "text": text }],
                        "isError": is_error,
                    }),
                );
            }
            "ping" => reply(&mut out, id, json!({})),
            _ => {
                if id.is_some() {
                    reply_err(&mut out, id, -32601, &format!("未知方法 {method}"));
                }
            }
        }
    }
}

// ---------------------------------------------------------------- 工具表

fn tool_definitions() -> Vec<Value> {
    vec![
        (
            "list_devices",
            "列出可写的块设备(内置盘不列;系统盘会标出来且不可选)",
            json!({}),
        ),
        (
            "select_device",
            "选中一个设备(下标来自 list_devices)",
            json!({ "index": { "type": "integer", "description": "下标" } }),
        ),
        (
            "pick_image",
            "设定一个本地镜像文件(给绝对路径)",
            json!({ "path": { "type": "string", "description": "镜像文件的绝对路径" } }),
        ),
        (
            "search_images",
            "搜镜像目录:关键词、发行版、架构、地区",
            json!({
                "query": { "type": "string", "description": "关键词,例如 ubuntu / 24.04 / server" },
                "distro": { "type": "string", "description": "发行版,例如 ubuntu" },
                "arch": { "type": "string", "description": "架构,例如 amd64" },
                "region": { "type": "string", "description": "cn 或 global" },
                "limit": { "type": "integer", "description": "最多返回几条,默认 30" },
            }),
        ),
        (
            "select_image",
            "从镜像目录里选一个(用 search_images 返回的 id)",
            json!({ "id": { "type": "string", "description": "形如 ubuntu-24.04/desktop-amd64" } }),
        ),
        (
            "download_image",
            "把选中的镜像下载到缓存(立刻返回;进度用 download_status 查)",
            json!({}),
        ),
        (
            "download_status",
            "下载状态:进度、速度、实测并发数、错误",
            json!({}),
        ),
        (
            "list_cached",
            "列出缓存里已经下载好的镜像",
            json!({}),
        ),
        (
            "list_history",
            "列出烧录历史",
            json!({}),
        ),
        (
            "check_fit",
            "看镜像装不装得下选中的设备",
            json!({}),
        ),
        (
            "start_flash",
            "开始把镜像写进选中的设备(立刻返回;进度用 flash_status 查)",
            json!({}),
        ),
        (
            "flash_status",
            "写入状态:进度百分比、当前状态、错误",
            json!({}),
        ),
        (
            "render_ui",
            "给出前端页面的位置(静态 HTML/CSS,agent 可以用无头浏览器自己渲染)",
            json!({}),
        ),
    ]
    .into_iter()
    .map(|(name, desc, props)| {
        json!({
            "name": name,
            "description": desc,
            "inputSchema": { "type": "object", "properties": props },
        })
    })
    .collect()
}

// ---------------------------------------------------------------- 工具实现

fn call(
    state: &Arc<Mutex<State>>,
    catalog_data: &Option<catalog::CatalogData>,
    name: &str,
    args: &Value,
) -> (String, bool) {
    match name {
        "list_devices" => {
            let list = disk::list();
            let mut st = state.lock().unwrap();
            st.devices = list.clone();
            let out: Vec<Value> = list
                .iter()
                .enumerate()
                .map(|(i, d)| {
                    json!({
                        "id": i,
                        "path": d.path,
                        "model": d.model,
                        "size": d.size_bytes,
                        "size_text": d.size_text(),
                        "bus": d.bus,
                        "is_system": d.is_system,
                    })
                })
                .collect();
            (serde_json::to_string(&out).unwrap_or_default(), false)
        }

        "select_device" => {
            let Some(i) = args.get("index").and_then(Value::as_i64) else {
                return ("缺少 index".into(), true);
            };
            let mut st = state.lock().unwrap();
            if st.devices.is_empty() {
                st.devices = disk::list();
            }
            if i < 0 || i as usize >= st.devices.len() {
                return (format!("没有第 {i} 个设备"), true);
            }
            let d = &st.devices[i as usize];
            if d.is_system || d.is_internal {
                return ("这是系统盘,不能写".into(), true);
            }
            st.device = Some(i as usize);
            (format!("已选中 {i}"), false)
        }

        "pick_image" => {
            let Some(path) = args.get("path").and_then(Value::as_str) else {
                return ("缺少 path".into(), true);
            };
            let p = std::path::PathBuf::from(path);
            let Ok(meta) = std::fs::metadata(&p) else {
                return (format!("打不开 {path}"), true);
            };
            if meta.len() == 0 {
                return ("这个文件是空的".into(), true);
            }
            let name = p
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_else(|| path.to_string());
            let mut st = state.lock().unwrap();
            st.image = Some(Chosen {
                name,
                size_bytes: meta.len(),
                sha256: None,
                urls: Vec::new(),
            });
            st.error.clear();
            ("已设定".into(), false)
        }

        "search_images" => {
            let Some(data) = catalog_data else {
                return ("镜像目录还没拉下来".into(), true);
            };
            let mut q = catalog::CatalogQuery::default();
            q.text = args
                .get("query")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            if let Some(d) = args.get("distro").and_then(Value::as_str) {
                if !d.is_empty() {
                    q.distros = vec![d.to_string()];
                }
            }
            if let Some(a) = args.get("arch").and_then(Value::as_str) {
                if !a.is_empty() {
                    q.arch = Some(a.to_string());
                }
            }
            q.region = match args.get("region").and_then(Value::as_str) {
                Some("global") => Some(catalog::Region::Global),
                _ => Some(catalog::Region::China),
            };
            let limit = args.get("limit").and_then(Value::as_i64).unwrap_or(30) as usize;
            let cached = cache::cached_names();
            let groups = catalog::search(data, &q, &cached, "zh");

            let mut out = Vec::new();
            'outer: for g in &groups {
                for f in &g.files {
                    if out.len() >= limit {
                        break 'outer;
                    }
                    out.push(json!({
                        "id": format!("{}/{}", g.release.id, f.id),
                        "distro": g.release.distro,
                        "release": g.release.release,
                        "name": f.name.cn,
                        "file": f.file_name(),
                        "size": f.size,
                        "size_text": cache::human_size(f.size),
                        "arch": f.arch,
                        "sha256": f.sha256,
                        "urls": g.release.urls_for(f, q.region.map(|r| r.prefer_cn()).unwrap_or(true)),
                    }));
                }
            }
            (serde_json::to_string(&out).unwrap_or_default(), false)
        }

        "select_image" => {
            let Some(id) = args.get("id").and_then(Value::as_str) else {
                return ("缺少 id".into(), true);
            };
            let Some(data) = catalog_data else {
                return ("镜像目录还没拉下来".into(), true);
            };
            let mut parts = id.splitn(2, '/');
            let (Some(rid), Some(fid)) = (parts.next(), parts.next()) else {
                return ("id 的格式是 <发行版>/<文件>".into(), true);
            };
            let Some(release) = data.releases.iter().find(|r| r.id == rid) else {
                return (format!("目录里没有 {rid}"), true);
            };
            let Some(file) = release.files.iter().find(|f| f.id == fid) else {
                return (format!("{rid} 里没有 {fid}"), true);
            };
            let prefer_cn = {
                let st = state.lock().unwrap();
                let _ = &st;
                true
            };
            let urls = release.urls_for(file, prefer_cn);
            let mut st = state.lock().unwrap();
            st.image = Some(Chosen {
                name: file.file_name(),
                size_bytes: file.size,
                sha256: Some(file.sha256.clone()),
                urls,
            });
            st.error.clear();
            (format!("已选中 {id}"), false)
        }

        "download_image" => {
            let st = state.lock().unwrap();
            let Some(img) = st.image.clone() else {
                return ("先选一个镜像".into(), true);
            };
            drop(st);
            if img.urls.is_empty() {
                return ("这个镜像是本地的,不用下载".into(), true);
            }
            let dl = Arc::new(download::Download::new(download::DownloadJob {
                file_name: img.name.clone(),
                urls: img.urls.clone(),
                size: img.size_bytes,
                sha256: img.sha256.clone(),
            }));
            let id = img.name.clone();
            {
                let mut st = state.lock().unwrap();
                st.downloads.insert(id.clone(), dl.clone());
            }
            let dl2 = dl.clone();
            std::thread::spawn(move || {
                let _ = download::run(dl2, 4);
            });
            (format!("已排队:{id}"), false)
        }

        "download_status" => {
            let st = state.lock().unwrap();
            let Some(img) = st.image.clone() else {
                return (json!({ "state": "idle" }).to_string(), false);
            };
            let Some(dl) = st.downloads.get(&img.name) else {
                return (json!({ "state": "idle" }).to_string(), false);
            };
            let s = dl.snapshot();
            (
                json!({
                    "state": match &s.phase {
                        download::Phase::Waiting => "waiting",
                        download::Phase::Resolving => "resolving",
                        download::Phase::Downloading => "downloading",
                        download::Phase::Verifying => "verifying",
                        download::Phase::Done => "done",
                        download::Phase::Cancelled => "cancelled",
                        download::Phase::Failed(_) => "failed",
                    },
                    "received": s.received,
                    "total": s.total,
                    "percent": if s.total > 0 { (s.received * 100 / s.total) as u32 } else { 0 },
                    "active": s.active,
                    "error": match &s.phase {
                        download::Phase::Failed(m) => m.clone(),
                        _ => String::new(),
                    },
                })
                .to_string(),
                false,
            )
        }

        "list_cached" => {
            let list = cache::list_cached();
            (serde_json::to_string(&list).unwrap_or_default(), false)
        }

        "list_history" => {
            let list = cache::load_history();
            (serde_json::to_string(&list).unwrap_or_default(), false)
        }

        "check_fit" => {
            let st = state.lock().unwrap();
            let Some(img) = st.image.clone() else {
                return (json!({ "error": "先选一个镜像" }).to_string(), false);
            };
            let Some(i) = st.device else {
                return (json!({ "error": "先选一个设备" }).to_string(), false);
            };
            let Some(dev) = st.devices.get(i) else {
                return (json!({ "error": "设备没了,重新选" }).to_string(), false);
            };
            (
                json!({
                    "image": img.name,
                    "image_size": img.size_bytes,
                    "device": dev.path,
                    "device_size": dev.size_bytes,
                    "fits": img.size_bytes <= dev.size_bytes,
                    "shortfall": img.size_bytes.saturating_sub(dev.size_bytes),
                })
                .to_string(),
                false,
            )
        }

        "start_flash" => {
            let (image, device) = {
                let st = state.lock().unwrap();
                let Some(img) = st.image.clone() else {
                    return ("先选一个镜像".into(), true);
                };
                let Some(i) = st.device else {
                    return ("先选一个设备".into(), true);
                };
                let Some(dev) = st.devices.get(i) else {
                    return ("设备没了,重新选".into(), true);
                };
                (img, dev.path.clone())
            };
            let path = cache::cached_path(&image.name)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|| image.name.clone());
            let st2 = state.clone();
            {
                let mut st = st2.lock().unwrap();
                st.flashing = true;
                st.progress = 0.0;
                st.written = 0;
                st.total = image.size_bytes;
                st.error.clear();
            }
            std::thread::spawn(move || {
                let result = flasher::write_image(
                    std::path::Path::new(&path),
                    &device,
                    &mut |written, total| {
                        let mut st = st2.lock().unwrap();
                        st.written = written;
                        st.total = total;
                        st.progress = if total > 0 {
                            written as f64 / total as f64
                        } else {
                            0.0
                        };
                    },
                );
                let mut st = st2.lock().unwrap();
                st.flashing = false;
                match result {
                    Ok(()) => {
                        st.progress = 1.0;
                        st.status = "写入完成 —— 可以安全拔出设备了".into();
                        let entry = cache::HistoryEntry {
                            id: uuid_like(),
                            date: now_millis(),
                            image: image.name.clone(),
                            image_size: image.size_bytes,
                            sha256: image.sha256.clone(),
                            device: device.clone(),
                            device_model: String::new(),
                            device_size: 0,
                            ok: true,
                            note: None,
                        };
                        let mut hist = cache::load_history();
                        hist.insert(0, entry);
                        cache::save_history(&hist);
                    }
                    Err(e) => {
                        st.status = "写入失败".into();
                        st.error = e.clone();
                    }
                }
            });
            ("开始写入".into(), false)
        }

        "flash_status" => {
            let st = state.lock().unwrap();
            (
                json!({
                    "flashing": st.flashing,
                    "progress": st.progress,
                    "percent": (st.progress * 100.0) as u32,
                    "written": st.written,
                    "total": st.total,
                    "status": st.status,
                    "error": st.error,
                })
                .to_string(),
                false,
            )
        }

        "render_ui" => {
            let dir = frontend_dir();
            (
                json!({
                    "frontend": dir,
                    "hint": "静态 HTML/CSS —— 用无头浏览器打开就能看到界面,不需要屏幕权限",
                })
                .to_string(),
                false,
            )
        }

        _ => (format!("未知工具 {name}"), true),
    }
}

fn frontend_dir() -> String {
    // 二进制在 .../target/release/osiso;前端在 ../../dist
    let exe = std::env::current_exe().unwrap_or_default();
    let mut p = exe.clone();
    p.pop();
    p.pop();
    p.pop();
    p.join("dist").to_string_lossy().into_owned()
}

fn now_millis() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// 不用 uuid 依赖 —— 拿时间戳 + 计数器凑一个。
fn uuid_like() -> String {
    use std::sync::atomic::{AtomicU64, Ordering};
    static N: AtomicU64 = AtomicU64::new(0);
    format!("{}-{}", now_millis(), N.fetch_add(1, Ordering::Relaxed))
}

// ---------------------------------------------------------------- JSON-RPC

fn reply(out: &mut impl Write, id: Option<Value>, result: Value) {
    let Some(id) = id else { return };
    let msg = json!({ "jsonrpc": "2.0", "id": id, "result": result });
    let _ = writeln!(out, "{msg}");
    let _ = out.flush();
}

fn reply_err(out: &mut impl Write, id: Option<Value>, code: i64, message: &str) {
    let Some(id) = id else { return };
    let msg = json!({
        "jsonrpc": "2.0",
        "id": id,
        "error": { "code": code, "message": message },
    });
    let _ = writeln!(out, "{msg}");
    let _ = out.flush();
}
