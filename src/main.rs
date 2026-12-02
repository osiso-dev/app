// osiso —— 图形化镜像烧录器。
//
// 第一版的目标不是"比 balenaEtcher 好",而是**把路走通**:
// 三步能用(选镜像 → 选目标盘 → 写入),写入是真的写,别的先不做。
//
// 阶段二(macOS 上转 Swift + SwiftUI)要保住的是**内核契约**:
// 同样的选盘逻辑、同样的写入语义、同样的校验策略。换界面不换行为。
//
// 线程规矩(Slint 的硬约束):
//   * 跨线程只带 `Weak<AppWindow>` —— 组件本身不是 `Send`;
//   * `invoke_from_event_loop` 的闭包里再 `upgrade()` 拿组件;
//   * 跨线程共享的数据用 `Arc<Mutex<_>>`。

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod catalog;
mod disk;
mod flasher;

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use slint::{ComponentHandle, ModelRc, SharedString, VecModel};

slint::include_modules!();

fn main() -> Result<(), slint::PlatformError> {
    let ui = AppWindow::new()?;

    // 镜像目录的下载项。界面只拿到标签与下标,真正的链接放在这里 ——
    // 这样不必从 Slint 的模型里往回取数据。
    let picks: Arc<Mutex<Vec<catalog::Pick>>> = Arc::new(Mutex::new(Vec::new()));

    // ---- 选镜像文件 ----
    {
        let ui_weak = ui.as_weak();
        ui.on_pick_image(move || {
            let picked = rfd::FileDialog::new()
                .add_filter("磁盘镜像", &["iso", "img", "dmg", "raw"])
                .pick_file();
            let Some(path) = picked else { return };

            let (name, detail) = match std::fs::metadata(&path) {
                Ok(meta) => (
                    path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default(),
                    disk::human_size(meta.len()),
                ),
                Err(_) => (path.to_string_lossy().to_string(), String::new()),
            };

            if let Some(ui) = ui_weak.upgrade() {
                ui.set_image_name(name.into());
                ui.set_image_detail(detail.into());
                ui.set_has_image(true);
                ui.set_status_text("镜像已就绪,请核对目标设备".into());
                ui.set_error_text("".into());
            }
        });
    }

    // ---- 刷新设备 ----
    {
        let ui_weak = ui.as_weak();
        ui.on_refresh_devices(move || {
            let devices = disk::list();
            if let Some(ui) = ui_weak.upgrade() {
                apply_devices(&ui, devices);
            }
        });
    }

    // ---- 选中了哪个设备 ----
    {
        let ui_weak = ui.as_weak();
        ui.on_device_picked(move |index| {
            if let Some(ui) = ui_weak.upgrade() {
                if let Some(d) = disk::list().get(index.max(0) as usize) {
                    if d.is_system {
                        ui.set_error_text("这是系统盘,不能写 —— 写它等于把正在跑的系統写坏".into());
                        return;
                    }
                }
                ui.set_selected_device(index);
                ui.set_has_device(index >= 0);
            }
        });
    }

    // ---- 开始写入 ----
    {
        let ui_weak = ui.as_weak();
        ui.on_start_flash(move || {
            let Some(ui) = ui_weak.upgrade() else { return };
            let image = PathBuf::from(ui.get_image_name().to_string());
            let index = ui.get_selected_device();

            if image.as_os_str().is_empty() || index < 0 {
                ui.set_error_text("先选镜像文件和目标设备".into());
                return;
            }
            let Some(device_path) = current_device_path(index) else {
                ui.set_error_text("目标设备已经不在了,刷新一下".into());
                return;
            };

            ui.set_flashing(true);
            ui.set_progress(0.0);
            ui.set_progress_pct(0);
            ui.set_error_text("".into());
            ui.set_status_text("正在写入…".into());

            let ui_weak = ui_weak.clone();
            std::thread::spawn(move || {
                let result = flasher::write_image(&image, &device_path, &mut |written, total| {
                    // 只把 Weak 带进事件循环 —— 组件本身不是 Send。
                    let weak = ui_weak.clone();
                    let _ = slint::invoke_from_event_loop(move || {
                        let Some(ui) = weak.upgrade() else { return };
                        let pct = if total > 0 { (written * 100 / total) as i32 } else { 0 };
                        let ratio = if total > 0 { written as f32 / total as f32 } else { 0.0 };
                        ui.set_progress(ratio);
                        ui.set_progress_pct(pct);
                    });
                });

                let weak = ui_weak.clone();
                let _ = slint::invoke_from_event_loop(move || {
                    let Some(ui) = weak.upgrade() else { return };
                    match result {
                        Ok(()) => {
                            ui.set_flashing(false);
                            ui.set_progress(1.0);
                            ui.set_progress_pct(100);
                            ui.set_status_text("写入完成 —— 可以安全拔出设备了".into());
                        }
                        Err(e) => {
                            ui.set_flashing(false);
                            ui.set_status_text("写入失败".into());
                            ui.set_error_text(e.into());
                        }
                    }
                });
            });
        });
    }

    // ---- 镜像目录:左右翻 ----
    {
        let ui_weak = ui.as_weak();
        let picks = picks.clone();
        ui.on_release_step(move |delta| {
            let len = picks.lock().map(|p| p.len() as i32).unwrap_or(0);
            if len == 0 {
                return;
            }
            let Some(ui) = ui_weak.upgrade() else { return };
            let next = (ui.get_selected_release() + delta).rem_euclid(len);
            ui.set_selected_release(next);
        });
    }

    // ---- 镜像目录:去下载 ----
    // 第一版不做内置下载器:断点续传、多源回退、边下边写是成熟产品的领域。
    // 这里只把下载链接交给浏览器,用户下好了再回到第一步选文件。
    {
        let ui_weak = ui.as_weak();
        let picks = picks.clone();
        ui.on_open_release(move || {
            let Some(ui) = ui_weak.upgrade() else { return };
            let index = ui.get_selected_release();
            let url = picks
                .lock()
                .ok()
                .and_then(|items| items.get(index.max(0) as usize).map(|p| p.url.clone()));
            match url {
                Some(url) => open_in_browser(&url),
                None => ui.set_error_text("先选一个发行版".into()),
            }
        });
    }

    // ---- 启动时的后台活:枚举设备 + 取镜像目录 ----
    {
        let ui_weak = ui.as_weak();
        let picks = picks.clone();
        std::thread::spawn(move || {
            let devices = disk::list();
            let fetched = catalog::fetch().unwrap_or_default();

            let labels: Vec<SharedString> = fetched.iter().map(|p| SharedString::from(p.label.as_str())).collect();
            if let Ok(mut items) = picks.lock() {
                *items = fetched;
            }

            let weak = ui_weak.clone();
            let _ = slint::invoke_from_event_loop(move || {
                let Some(ui) = weak.upgrade() else { return };
                apply_devices(&ui, devices);
                ui.set_release_labels(ModelRc::new(VecModel::from(labels)));
            });
        });
    }

    ui.run()?;
    Ok(())
}

/// 把设备列表灌进界面。
fn apply_devices(ui: &AppWindow, devices: Vec<disk::Device>) {
    let labels: Vec<SharedString> = devices
        .iter()
        .map(|d| {
            let text = if d.model.is_empty() {
                d.path.clone()
            } else {
                format!("{}  ({})", d.model, d.path)
            };
            SharedString::from(text.as_str())
        })
        .collect();
    let details: Vec<SharedString> = devices
        .iter()
        .map(|d| {
            let text = if d.is_system {
                format!("{} · 系统盘,不可写", d.size)
            } else {
                d.size.clone()
            };
            SharedString::from(text.as_str())
        })
        .collect();

    ui.set_device_labels(ModelRc::new(VecModel::from(labels)));
    ui.set_device_details(ModelRc::new(VecModel::from(details)));
    ui.set_selected_device(-1);
    ui.set_has_device(false);
}

/// 按界面上的下标取设备路径。
///
/// 界面上的下标对应 `disk::list()` 的顺序 —— 列表刷新时两边一起换,
/// 所以这里重新枚举一次,拿同一顺序里的第 n 个。
fn current_device_path(index: i32) -> Option<String> {
    if index < 0 {
        return None;
    }
    disk::list().get(index as usize).map(|d| d.path.clone())
}

/// 用系统默认浏览器打开一个地址。
fn open_in_browser(url: &str) {
    let mut cmd = match std::env::consts::OS {
        "macos" => {
            let mut c = std::process::Command::new("open");
            c.arg(url);
            c
        }
        "windows" => {
            let mut c = std::process::Command::new("cmd");
            c.args(["/C", "start", "", url]);
            c
        }
        _ => {
            let mut c = std::process::Command::new("xdg-open");
            c.arg(url);
            c
        }
    };
    let _ = cmd.spawn();
}
