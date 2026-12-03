//! 分段并发下载。
//!
//! 做的事:
//!   1. 探测源 —— 拿到总大小,顺便看它支不支持 `Range`;
//!   2. 把文件切成 N 段(默认 4),**同时**下;
//!   3. 每段写进同一个文件的自己的区间 —— 各写各的,不打架;
//!   4. 中途断了能续(记在 `state/` 里);
//!   5. 下完算 sha256 对一下,对不上就报错(**宁可不烧也别烧坏的**)。

use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::cache;

/// 一个下载任务。
#[derive(Debug, Clone)]
pub struct DownloadJob {
    /// 缓存里的文件名。
    pub file_name: String,
    /// 按优先级排好的下载地址 —— 前一个挂了自动换下一个。
    pub urls: Vec<String>,
    /// 目录里记的体积。
    pub size: u64,
    /// 期望的 sha256;有就下完校验。
    pub sha256: Option<String>,
}

/// 下载处在哪个阶段。
#[derive(Debug, Clone, PartialEq)]
pub enum Phase {
    Waiting,
    Resolving,
    Downloading,
    Verifying,
    Done,
    Cancelled,
    Failed(String),
}

/// 进度快照。
#[derive(Debug, Clone)]
pub struct Progress {
    pub received: u64,
    pub total: u64,
    /// 此刻有几段在同时下 —— **量出来的**,不是照设置念的。
    pub active: usize,
    pub phase: Phase,
}

/// 一段字节区间(闭区间)。
#[derive(Debug, Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
pub struct Segment {
    pub start: u64,
    pub end: u64,
}

impl Segment {
    pub fn len(&self) -> u64 {
        self.end - self.start + 1
    }
}

/// 断点信息。
#[derive(Debug, Clone, Deserialize, Serialize)]
struct ResumeState {
    total: u64,
    file_name: String,
    ranges: Vec<Segment>,
}

/// 一个下载任务的状态 —— 下载跑在后台线程,界面轮询它。
pub struct Download {
    pub job: DownloadJob,
    pub received: AtomicU64,
    pub total: AtomicU64,
    pub active: AtomicU64,
    pub phase: Mutex<Phase>,
    cancel: AtomicBool,
}

impl Download {
    pub fn new(job: DownloadJob) -> Self {
        let total = job.size;
        Download {
            job,
            received: AtomicU64::new(0),
            total: AtomicU64::new(total),
            active: AtomicU64::new(0),
            phase: Mutex::new(Phase::Waiting),
            cancel: AtomicBool::new(false),
        }
    }

    pub fn snapshot(&self) -> Progress {
        Progress {
            received: self.received.load(Ordering::Relaxed),
            total: self.total.load(Ordering::Relaxed),
            active: self.active.load(Ordering::Relaxed) as usize,
            phase: self.phase.lock().unwrap().clone(),
        }
    }

    pub fn cancel(&self) {
        self.cancel.store(true, Ordering::Relaxed);
    }

    fn cancelled(&self) -> bool {
        self.cancel.load(Ordering::Relaxed)
    }
}

/// 算文件的 sha256 —— 流着算,6 GB 也不会把内存撑爆。
pub fn sha256_of(path: &Path) -> Result<String, String> {
    let mut file = File::open(path).map_err(|e| format!("打不开 {}: {e}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buf).map_err(|e| format!("读出错: {e}"))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect())
}

/// 下完返回最终文件路径。
pub fn run(dl: Arc<Download>, concurrency: usize) -> Result<PathBuf, String> {
    cache::prepare()?;
    if dl.job.urls.is_empty() {
        return Err("没有可用的下载地址".into());
    }

    let dest = cache::image_dir().join(&dl.job.file_name);
    let part = cache::image_dir().join(format!("{}.part", dl.job.file_name));
    let state_path = cache::state_dir().join(format!("{}.json", dl.job.file_name));

    set_phase(&dl, Phase::Resolving);

    // ---- 1. 探测源 ----
    let mut info: Option<(String, u64, bool)> = None;
    for url in &dl.job.urls {
        if dl.cancelled() {
            return Err("已取消".into());
        }
        if let Some(got) = probe(url) {
            info = Some(got);
            break;
        }
    }
    let (base_url, mut total, supports_ranges) =
        info.ok_or_else(|| "所有源都连不上".to_string())?;

    if total == 0 {
        total = dl.job.size;
    }
    dl.total.store(total, Ordering::Relaxed);

    // ---- 2. 准备 .part(先按最终大小开好) ----
    if !part.exists() {
        File::create(&part).map_err(|e| format!("建不了临时文件: {e}"))?;
    }
    if cache::file_size(&part).unwrap_or(0) != total {
        let f = OpenOptions::new()
            .write(true)
            .open(&part)
            .map_err(|e| format!("打不开临时文件: {e}"))?;
        f.set_len(total).map_err(|e| format!("预分配失败: {e}"))?;
    }

    // ---- 3. 读断点 ----
    let mut done: Vec<Segment> = Vec::new();
    if let Ok(bytes) = fs::read(&state_path) {
        if let Ok(st) = serde_json::from_slice::<ResumeState>(&bytes) {
            if st.total == total && st.file_name == dl.job.file_name {
                done = st.ranges;
            }
        }
    }

    // ---- 4. 切段 ----
    let mut pending: Vec<Segment> = Vec::new();
    if supports_ranges && concurrency > 1 {
        let n = concurrency as u64;
        let chunk = total / n;
        let mut s: u64 = 0;
        for i in 0..n {
            let e = if i == n - 1 { total - 1 } else { s + chunk - 1 };
            pending.push(Segment { start: s, end: e });
            s = e + 1;
        }
        pending.retain(|seg| {
            !done
                .iter()
                .any(|d| d.start <= seg.start && d.end >= seg.end)
        });
    } else {
        pending.push(Segment {
            start: 0,
            end: total - 1,
        });
    }

    if pending.is_empty() {
        return finalize(&dl, &part, &dest, &state_path);
    }

    set_phase(&dl, Phase::Downloading);

    // ---- 5. 并发下 ----
    let urls = dl.job.urls.clone();
    let part_for = part.clone();
    let dl_weak = Arc::downgrade(&dl);
    let mut handles = Vec::new();

    for seg in pending {
        let urls = urls.clone();
        let part = part_for.clone();
        let dl_weak = dl_weak.clone();
        handles.push(std::thread::spawn(move || {
            let Some(dl) = dl_weak.upgrade() else {
                return Err("下载被取消".to_string());
            };
            dl.active.fetch_add(1, Ordering::Relaxed);
            let result = fetch_segment(&urls, seg, &part, &dl);
            dl.active.fetch_sub(1, Ordering::Relaxed);
            result
        }));
    }

    let mut failed: Option<String> = None;
    let mut completed: Vec<Segment> = done;
    for h in handles {
        match h.join() {
            Ok(Ok(seg)) => {
                completed.push(seg);
                save_state(&state_path, total, &dl.job.file_name, &completed);
            }
            Ok(Err(e)) => {
                if failed.is_none() {
                    failed = Some(e);
                }
            }
            Err(_) => {
                if failed.is_none() {
                    failed = Some("下载线程崩了".into());
                }
            }
        }
        if dl.cancelled() {
            save_state(&state_path, total, &dl.job.file_name, &completed);
            set_phase(&dl, Phase::Cancelled);
            return Err("已取消".into());
        }
    }

    if let Some(e) = failed {
        save_state(&state_path, total, &dl.job.file_name, &completed);
        set_phase(&dl, Phase::Failed(e.clone()));
        return Err(e);
    }

    let _ = base_url;
    finalize(&dl, &part, &dest, &state_path)
}

fn finalize(
    dl: &Arc<Download>,
    part: &Path,
    dest: &Path,
    state_path: &Path,
) -> Result<PathBuf, String> {
    // ---- 6. 校验 + 收尾 ----
    if let Some(expect) = &dl.job.sha256 {
        if !expect.is_empty() {
            set_phase(dl, Phase::Verifying);
            let got = sha256_of(part)?;
            if !got.eq_ignore_ascii_case(expect) {
                let _ = fs::remove_file(part);
                let msg = format!("校验不通过(期望 {expect},实际 {got})");
                set_phase(dl, Phase::Failed(msg.clone()));
                return Err(msg);
            }
            cache::save_verification_record(&dl.job.file_name, expect, dl.total.load(Ordering::Relaxed));
        }
    }

    if dest.exists() {
        let _ = fs::remove_file(dest);
    }
    fs::rename(part, dest).map_err(|e| format!("挪进缓存失败: {e}"))?;
    let _ = fs::remove_file(state_path);
    set_phase(dl, Phase::Done);
    Ok(dest.to_path_buf())
}

/// 问服务器要 1 个字节 —— 顺便看它支不支持 Range、总共多大。
fn probe(url: &str) -> Option<(String, u64, bool)> {
    let resp = ureq::head(url).call().ok()?;
    if resp.status() != 200 {
        return None;
    }
    let total = resp
        .headers()
        .get("content-length")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<u64>().ok())
        .unwrap_or(0);
    let ranges = resp
        .headers()
        .get("accept-ranges")
        .and_then(|v| v.to_str().ok())
        .map(|v| v.eq_ignore_ascii_case("bytes"))
        .unwrap_or(false);
    Some((url.to_string(), total, ranges))
}

/// 下一个字节区间。写进同一个文件的自己的偏移 —— 各写各的,不打架。
fn fetch_segment(
    urls: &[String],
    seg: Segment,
    part: &Path,
    dl: &Arc<Download>,
) -> Result<Segment, String> {
    let mut last = "没试成".to_string();
    for url in urls {
        for attempt in 0..3 {
            if dl.cancelled() {
                return Err("已取消".into());
            }
            match fetch_once(url, seg, part, dl) {
                Ok(()) => return Ok(seg),
                Err(e) => {
                    last = e;
                    if attempt < 2 {
                        std::thread::sleep(std::time::Duration::from_millis(800 * (attempt + 1)));
                    }
                }
            }
        }
    }
    Err(last)
}

fn fetch_once(
    url: &str,
    seg: Segment,
    part: &Path,
    dl: &Arc<Download>,
) -> Result<(), String> {
    let range = format!("bytes={}-{}", seg.start, seg.end);
    let resp = ureq::get(url)
        .header("Range", &range)
        .call()
        .map_err(|e| format!("取 {range} 失败: {e}"))?;

    if resp.status() != 206 {
        return Err(format!(
            "服务器回了 {} —— 它不支持分段下载",
            resp.status()
        ));
    }

    let mut file = OpenOptions::new()
        .write(true)
        .open(part)
        .map_err(|e| format!("打不开临时文件: {e}"))?;
    file.seek(SeekFrom::Start(seg.start))
        .map_err(|e| format!("定位失败: {e}"))?;

    let mut reader = resp.into_body().into_reader();
    let mut buf = vec![0u8; 1 << 20];
    let mut got: u64 = 0;
    loop {
        if dl.cancelled() {
            return Err("已取消".into());
        }
        let n = reader.read(&mut buf).map_err(|e| format!("读失败: {e}"))?;
        if n == 0 {
            break;
        }
        file.write_all(&buf[..n])
            .map_err(|e| format!("写失败: {e}"))?;
        got += n as u64;
        dl.received.fetch_add(n as u64, Ordering::Relaxed);
    }
    if got != seg.len() {
        return Err(format!("数据不完整: {got}/{}", seg.len()));
    }
    Ok(())
}

fn save_state(path: &Path, total: u64, file_name: &str, ranges: &[Segment]) {
    let mut ranges = ranges.to_vec();
    ranges.sort_by_key(|s| s.start);
    let st = ResumeState {
        total,
        file_name: file_name.to_string(),
        ranges,
    };
    if let Ok(bytes) = serde_json::to_vec(&st) {
        let _ = fs::write(path, bytes);
    }
}

fn set_phase(dl: &Arc<Download>, phase: Phase) {
    *dl.phase.lock().unwrap() = phase;
}
