//! 把镜像写进块设备。
//!
//! 这一层是整个应用最容易出错的地方,所以规矩很死:
//!
//!   * 只写**整盘**(`/dev/sdb`、`/dev/disk2`),不写分区(`/dev/sdb1`);
//!   * 写之前先把盘卸载掉 —— 挂着的盘写不进去;
//!   * 写完 `sync`,别在数据没落盘的时候拔盘;
//!   * 进度是"已写字节 / 镜像总长",不是"当前块号"。

use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;

/// 写入进度:已写字节 / 总字节。
pub type Progress<'a> = &'a mut dyn FnMut(u64, u64);

/// 把镜像写进设备。
///
/// `image` 是本地镜像文件,`device` 是块设备路径。
pub fn write_image(image: &Path, device: &str, progress: Progress<'_>) -> Result<(), String> {
    let mut src = File::open(image).map_err(|e| format!("打不开镜像文件: {e}"))?;
    let total = src.metadata().map_err(|e| format!("读不到镜像大小: {e}"))?.len();
    if total == 0 {
        return Err("镜像文件是空的".into());
    }

    if cfg!(target_os = "windows") {
        return Err(
            "Windows 的原始块设备写入还没实现 —— 需要 \\.\\PhysicalDriveN 的独占句柄与管理员权限。\
             第一版请用 balenaEtcher 或 Rufus，或在 WSL 里用 dd。"
                .into(),
        );
    }

    // 挂着的盘写不进去 —— 先卸载。
    unmount(device)?;

    let mut dst = open_device(device)?;

    let buf_size = 8 * 1024 * 1024;
    let mut buf = vec![0u8; buf_size];
    let mut written: u64 = 0;

    loop {
        let n = src.read(&mut buf).map_err(|e| format!("读镜像出错: {e}"))?;
        if n == 0 {
            break;
        }
        dst.write_all(&buf[..n]).map_err(|e| format!("写入 {device} 出错: {e}"))?;
        written += n as u64;
        progress(written, total);
    }

    // 数据落盘再走 —— 别在数据还在缓冲区里的时候拔盘。
    dst.flush().map_err(|e| format!("刷新失败: {e}"))?;
    dst.sync_all().map_err(|e| format!("sync 失败: {e}"))?;

    // 读回开头 1 MiB 比一比 —— 确认真的写进去了,而不是只报告"成功"。
    match verify_head(image, device, 1024 * 1024) {
        Ok(true) => {}
        Ok(false) => return Err("写完了,但读回来对不上 —— 设备或镜像有问题".into()),
        Err(e) => return Err(format!("写完了,但校验失败: {e}")),
    }

    Ok(())
}

/// 打开块设备。Unix 上直接以写方式打开。
#[cfg(unix)]
fn open_device(device: &str) -> Result<File, String> {
    use std::os::unix::fs::OpenOptionsExt;
    File::options()
        .write(true)
        .custom_flags(0) // 不加 O_SYNC —— 我们自己控制 sync 的时机
        .open(device)
        .map_err(|e| format!("打开 {device} 失败: {e}\n（需要管理员/root 权限）"))
}

/// 打开块设备。Windows 上要用 `\\.\PhysicalDriveN` 的共享读写的句柄。
#[cfg(windows)]
fn open_device(device: &str) -> Result<File, String> {
    // 第一版没有实现 —— write_image 已经在前面拦下了。
    Err(format!("Windows 原始块设备写入还没实现: {device}"))
}

/// 卸载设备。macOS 用 diskutil,Linux 交给调用者的权限。
fn unmount(device: &str) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    {
        // macOS 上是 /dev/disk2,diskutil 要的是 /dev/disk2
        let out = std::process::Command::new("diskutil")
            .args(["unmountDisk", device])
            .output()
            .map_err(|e| format!("调 diskutil 失败: {e}"))?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            return Err(format!("卸载 {device} 失败: {err}\n（盘上还有打开的文件？）"));
        }
    }
    #[cfg(target_os = "linux")]
    {
        // Linux 上如果盘被挂载了,写入会失败。尝试卸载常见挂载点。
        let _ = std::process::Command::new("umount").arg(device).output();
    }
    Ok(())
}

/// 读回设备的前若干字节,和镜像开头比对 —— 快速确认写进去了。
///
/// 不做全盘校验:那要再读几个 GB,慢且磨盘。全盘校验留给用户自己用
/// `sha256sum` 做,或者下一版做成可选的写后校验。
#[cfg(unix)]
pub fn verify_head(image: &Path, device: &str, len: u64) -> Result<bool, String> {
    let mut src = File::open(image).map_err(|e| format!("打不开镜像: {e}"))?;
    let mut a = vec![0u8; len as usize];
    src.read_exact(&mut a).map_err(|e| format!("读镜像出错: {e}"))?;

    let mut dst = File::open(device).map_err(|e| format!("打不开 {device}: {e}"))?;
    let mut b = vec![0u8; len as usize];
    dst.read_exact(&mut b).map_err(|e| format!("读设备出错: {e}"))?;

    Ok(a == b)
}
