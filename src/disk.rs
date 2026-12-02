//! 可写设备的枚举。
//!
//! 三种平台各用各的现成工具,不引入重量级依赖:
//!   * macOS  —— `diskutil list external physical`
//!   * Linux  —— `lsblk`
//!   * Windows —— PowerShell 的 `Get-Disk`
//!
//! 设备是**原始块设备**(`/dev/disk2`、`/dev/sdb`、`\\.\PhysicalDrive2`),
//! 写镜像就是往它上面写字节 —— 不经过文件系统。

use std::process::Command;

/// 一个可写设备。
#[derive(Debug, Clone)]
pub struct Device {
    /// 平台上的路径,写盘时用它打开。
    pub path: String,
    /// 给人看的名字(型号)。
    pub model: String,
    /// 给人看的容量。
    pub size: String,
    /// 是否被判定为系统盘 —— 这种盘不写。
    pub is_system: bool,
}

/// 列出可写的块设备。
pub fn list() -> Vec<Device> {
    match std::env::consts::OS {
        "macos" => list_macos(),
        "linux" => list_linux(),
        "windows" => list_windows(),
        _ => Vec::new(),
    }
}

// ---- macOS ------------------------------------------------------------------

/// `diskutil list external physical` 给出外部物理盘,格式:
///
/// ```text
/// /dev/disk2 (external, physical):
///    Apple SDXC Reader
///    Media Type: SD Card
///    Protocol: Secure Digital
///    Disk Size: 64.11 GB (disk2s1)
/// ```
fn list_macos() -> Vec<Device> {
    let out = match Command::new("diskutil").args(["list", "external", "physical"]).output() {
        Ok(o) => o,
        Err(_) => return Vec::new(),
    };
    let text = String::from_utf8_lossy(&out.stdout);

    let mut devices = Vec::new();
    let mut path = String::new();
    let mut model = String::new();
    let mut size = String::new();

    let flush = |devices: &mut Vec<Device>, path: &mut String, model: &mut String, size: &mut String| {
        if !path.is_empty() {
            devices.push(Device {
                path: path.clone(),
                model: if model.is_empty() { "外部设备".into() } else { model.clone() },
                size: size.clone(),
                is_system: false,
            });
        }
        path.clear();
        model.clear();
        size.clear();
    };

    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("/dev/disk") && trimmed.ends_with("(external, physical):") {
            flush(&mut devices, &mut path, &mut model, &mut size);
            path = trimmed.trim_end_matches(':').trim_end_matches("(external, physical)").trim().to_string();
        } else if trimmed.starts_with("Disk Size:") && path.is_empty() == false && size.is_empty() {
            size = trimmed.trim_start_matches("Disk Size:").trim().to_string();
        } else if !model.is_empty() || size.is_empty() {
            // 盘头下面第一行缩进的内容是型号
            if !trimmed.is_empty() && !trimmed.contains(':') && model.is_empty() && !path.is_empty() {
                model = trimmed.to_string();
            }
        }
    }
    flush(&mut devices, &mut path, &mut model, &mut size);

    devices
}

// ---- Linux ------------------------------------------------------------------

/// `lsblk -d -o NAME,SIZE,MODEL,RM,TRAN` —— 只看整盘(`-d`),不列分区。
fn list_linux() -> Vec<Device> {
    let out = match Command::new("lsblk")
        .args(["-d", "-o", "NAME,SIZE,MODEL,RM,TRAN,MOUNTPOINT", "--json"])
        .output()
    {
        Ok(o) => o,
        Err(_) => return Vec::new(),
    };
    let text = String::from_utf8_lossy(&out.stdout);

    let parsed: serde_json::Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(_) => return Vec::new(),
    };

    let mut devices = Vec::new();
    if let Some(list) = parsed.get("blockdevices").and_then(|b| b.as_array()) {
        for entry in list {
            let get = |k: &str| entry.get(k).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            let name = get("name");
            if name.is_empty() {
                continue;
            }
            let removable = get("rm") == "1";
            let tran = get("tran");
            let mountpoint = get("mountpoint");
            // 正在当系统盘用的盘 —— 写它等于把正在跑的系統写坏。
            let is_system = mountpoint == "/";
            // 只列真正的外接盘:可移动的,或者挂在 USB / SD / MMC 总线上的。
            // 内置盘(nvme/sata 的固定盘)不列 —— 写错一次就是数据没了。
            let external = removable || matches!(tran.as_str(), "usb" | "sd" | "mmc" | "firewire" | " Thunderbolt");
            if !external {
                continue;
            }
            let model = get("model");
            devices.push(Device {
                path: format!("/dev/{name}"),
                model: if model.is_empty() { tran.clone() } else { model },
                size: get("size"),
                is_system,
            });
        }
    }
    devices
}

// ---- Windows ----------------------------------------------------------------

/// `Get-Disk` 给出固定盘。Windows 上必须用 `\\.\PhysicalDriveN` 这种原始路径,
/// 用盘符(`C:`)写不进镜像。
fn list_windows() -> Vec<Device> {
    let ps = "Get-Disk | Select-Object Number,FriendlyName,Size,BusType,IsBoot,IsSystem | ConvertTo-Json -Compress";
    let out = match Command::new("powershell")
        .args(["-NoProfile", "-Command", ps])
        .output()
    {
        Ok(o) => o,
        Err(_) => return Vec::new(),
    };
    let text = String::from_utf8_lossy(&out.stdout);
    let parsed: serde_json::Value = match serde_json::from_str(text.trim()) {
        Ok(v) => v,
        Err(_) => return Vec::new(),
    };

    let entries: Vec<serde_json::Value> = match parsed {
        serde_json::Value::Array(a) => a,
        serde_json::Value::Object(o) => vec![serde_json::Value::Object(o)],
        _ => return Vec::new(),
    };

    let mut devices = Vec::new();
    for d in entries {
        let number = d.get("Number").and_then(|v| v.as_u64()).unwrap_or(0);
        let friendly = d.get("FriendlyName").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let size_bytes = d.get("Size").and_then(|v| v.as_u64()).unwrap_or(0);
        let bus = d.get("BusType").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let is_system = d.get("IsSystem").and_then(|v| v.as_bool()).unwrap_or(false)
            || d.get("IsBoot").and_then(|v| v.as_bool()).unwrap_or(false);

        // 只列 USB / SD / MMC 总线的盘 —— 固定盘不写。
        if !matches!(bus.as_str(), "USB" | "Sd" | "MMC") {
            continue;
        }
        if is_system {
            continue;
        }
        devices.push(Device {
            path: format!(r"\\.\PhysicalDrive{number}"),
            model: friendly,
            size: human_size(size_bytes),
            is_system: false,
        });
    }
    devices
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
        format!("{:.1} {}", v, UNITS[i])
    }
}
