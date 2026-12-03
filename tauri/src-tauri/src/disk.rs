//! 可写设备的枚举。
//!
//! 三种平台各用各的现成工具,不引入重量级依赖:
//!   * macOS  —— `diskutil info /dev/diskN`
//!   * Linux  —— `lsblk`
//!   * Windows —— PowerShell 的 `Get-Disk`
//!
//! 设备是**原始块设备**(`/dev/disk2`、`/dev/sdb`、`\\.\PhysicalDrive2`),
//! 写镜像就是往它上面写字节 —— 不经过文件系统。
//!
//! **容量要的是精确字节数**,不是 "64.11 GB" —— 拿它跟镜像体积比,
//! 差几个字节就可能判错"装不装得下"。

use std::process::Command;

/// 一个可写设备。
#[derive(Debug, Clone)]
pub struct Device {
    /// 平台上的路径,写盘时用它打开。
    pub path: String,
    /// 给人看的名字(型号)。
    pub model: String,
    /// 精确字节数。
    pub size_bytes: u64,
    /// 总线类型(USB / Thunderbolt …)。
    pub bus: String,
    /// 是否是内置盘 —— 内置盘不做目标。
    pub is_internal: bool,
    /// 是否被判定为系统盘 —— 这种盘不写。
    pub is_system: bool,
}

impl Device {
    /// 给人看的容量。
    pub fn size_text(&self) -> String {
        crate::cache::human_size(self.size_bytes)
    }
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

// ---------------------------------------------------------------- macOS

/// `diskutil list external physical` 给出外部物理盘;
/// 再对每个盘跑一次 `diskutil info` 拿**精确字节数**。
///
/// `diskutil info` 的输出里有这么一行:
/// ```text
///    Disk Size:                 1.0 TB (1000555581440 Bytes) (exactly 1954210120 512-Byte-Units)
/// ```
/// 括号里那个就是字节数 —— 比 "64.11 GB" 靠谱得多。
fn list_macos() -> Vec<Device> {
    let out = match Command::new("diskutil")
        .args(["list", "external", "physical"])
        .output()
    {
        Ok(o) => o,
        Err(_) => return Vec::new(),
    };
    let text = String::from_utf8_lossy(&out.stdout);

    let mut devices = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if !(trimmed.starts_with("/dev/disk") && trimmed.ends_with("(external, physical):")) {
            continue;
        }
        let path = trimmed
            .trim_end_matches(':')
            .trim_end_matches("(external, physical)")
            .trim()
            .to_string();
        let info = match Command::new("diskutil").args(["info", &path]).output() {
            Ok(o) => String::from_utf8_lossy(&o.stdout).to_string(),
            Err(_) => continue,
        };
        if let Some(d) = parse_macos_info(&path, &info) {
            devices.push(d);
        }
    }
    devices
}

fn parse_macos_info(path: &str, info: &str) -> Option<Device> {
    let mut model = String::new();
    let mut size_bytes = 0u64;
    let mut bus = String::new();
    let mut is_internal = false;
    let mut is_system = false;

    for line in info.lines() {
        let t = line.trim();
        if let Some(v) = t.strip_prefix("Device / Media Name:") {
            model = v.trim().to_string();
        } else if let Some(v) = t.strip_prefix("Disk Size:") {
            size_bytes = parse_bytes(v);
        } else if let Some(v) = t.strip_prefix("Protocol:") {
            bus = v.trim().to_string();
        } else if t == "Internal: Yes" {
            is_internal = true;
        } else if t.starts_with("Device Location:") && t.contains("Internal") {
            is_internal = true;
        } else if t.starts_with("Boot:") && t.contains("Yes") {
            is_system = true;
        }
    }
    if size_bytes == 0 {
        return None;
    }
    Some(Device {
        path: path.to_string(),
        model: if model.is_empty() {
            "外部设备".into()
        } else {
            model
        },
        size_bytes,
        bus,
        is_internal,
        is_system,
    })
}

/// 从 "1.0 TB (1000555581440 Bytes) (exactly ...)" 里抠出字节数。
fn parse_bytes(s: &str) -> u64 {
    for chunk in s.split('(') {
        let chunk = chunk.trim();
        if let Some(rest) = chunk.strip_suffix("Bytes)") {
            if let Ok(v) = rest.trim().parse::<u64>() {
                return v;
            }
        }
        if let Some(rest) = chunk.strip_suffix("Bytes") {
            if let Ok(v) = rest.trim().parse::<u64>() {
                return v;
            }
        }
    }
    0
}

// ---------------------------------------------------------------- Linux

/// `lsblk -d -o NAME,SIZE,MODEL,RM,TRAN --json --bytes` —— 只看整盘(`-d`),不列分区。
fn list_linux() -> Vec<Device> {
    let out = match Command::new("lsblk")
        .args(["-d", "-o", "NAME,SIZE,MODEL,RM,TRAN", "--json", "--bytes"])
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
            let get = |k: &str| {
                entry
                    .get(k)
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string()
            };
            let name = get("name");
            if name.is_empty() {
                continue;
            }
            let removable = get("rm") == "1";
            let tran = get("tran").to_lowercase();
            // 正在当系统盘用的盘 —— 写它等于把正在跑的系統写坏。
            let is_system = get("mountpoint") == "/";
            // 只列真正的外接盘:可移动的,或者挂在 USB / SD / MMC 总线上的。
            // 内置盘(nvme/sata 的固定盘)不列 —— 写错一次就是数据没了。
            let external = removable
                || matches!(
                    tran.as_str(),
                    "usb" | "sd" | "mmc" | "firewire" | "thunderbolt"
                );
            if !external {
                continue;
            }
            let size_bytes = get("size").parse::<u64>().unwrap_or(0);
            if size_bytes == 0 {
                continue;
            }
            let model = get("model");
            devices.push(Device {
                path: format!("/dev/{name}"),
                model: if model.is_empty() { tran.clone() } else { model },
                size_bytes,
                bus: tran,
                is_internal: false,
                is_system,
            });
        }
    }
    devices
}

// ---------------------------------------------------------------- Windows

/// `Get-Disk` 给出固定盘。Windows 上必须用 `\\.\PhysicalDriveN` 这种原始路径,
/// 用盘符(`C:`)写不进镜像。
fn list_windows() -> Vec<Device> {
    let ps = "Get-Disk | Select-Object Number,FriendlyName,Size,BusType,IsBoot,IsSystem,IsOffline | ConvertTo-Json -Compress";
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
        let friendly = d
            .get("FriendlyName")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let size_bytes = d.get("Size").and_then(|v| v.as_u64()).unwrap_or(0);
        let bus = d
            .get("BusType")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let is_system = d.get("IsSystem").and_then(|v| v.as_bool()).unwrap_or(false)
            || d.get("IsBoot").and_then(|v| v.as_bool()).unwrap_or(false);
        let offline = d.get("IsOffline").and_then(|v| v.as_bool()).unwrap_or(false);
        if offline {
            continue;
        }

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
            size_bytes,
            bus,
            is_internal: false,
            is_system: false,
        });
    }
    devices
}
