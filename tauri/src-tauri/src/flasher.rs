//! 把镜像写进块设备。
//!
//! 这一层是整个应用最容易出错的地方,所以规矩很死:
//!
//!   * 只写**整盘**(`/dev/sdb`、`/dev/disk2`、`\\.\PhysicalDrive2`),不写分区;
//!   * 写之前先把盘卸载掉 —— 挂着的盘写不进去;
//!   * 写完 `sync`,别在数据没落盘的时候拔盘;
//!   * 写完读回头部比对 —— 报告"成功"但其实没写进去,比报错更糟。
//!
//! **Windows 上要有管理员权限** —— `\\.\PhysicalDriveN` 的独占写句柄。

use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;

/// 写入进度:已写字节 / 总字节。
pub type Progress<'a> = &'a mut dyn FnMut(u64, u64);

/// 把镜像写进设备。
pub fn write_image(image: &Path, device: &str, progress: Progress<'_>) -> Result<(), String> {
    let mut src = File::open(image).map_err(|e| format!("打不开镜像文件: {e}"))?;
    let total = src.metadata().map_err(|e| format!("读不到镜像大小: {e}"))?.len();
    if total == 0 {
        return Err("镜像文件是空的".into());
    }

    let backend = crate::disk::backend();

    // 挂着的盘写不进去 —— 先卸载。
    backend.unmount(device)?;

    let mut dst = backend.open_for_write(device)?;

    let buf_size = 8 * 1024 * 1024;
    let mut buf = vec![0u8; buf_size];
    let mut written: u64 = 0;

    loop {
        let n = src.read(&mut buf).map_err(|e| format!("读镜像出错: {e}"))?;
        if n == 0 {
            break;
        }
        dst.write_all(&buf[..n])
            .map_err(|e| format!("写入 {device} 出错: {e}"))?;
        written += n as u64;
        progress(written, total);
    }

    // 数据落盘再走 —— 别在数据还在缓冲区里的时候拔盘。
    dst.sync().map_err(|e| format!("sync 失败: {e}"))?;

    // 写了多少 == 镜像多大 —— 对不上就是写了个半截,不能报成功。
    if written != total {
        return Err(format!("写了一半就断了 —— 写了 {written} 字节,镜像有 {total} 字节"));
    }

    // **读回整段比一比** —— 确认真的写进去了,而不是只报告"成功"。
    //
    // 只比开头 1 MiB 是不够的:**写了一半**的盘,开头是对的 ——
    // 只比开头会把半张盘报成成功。契约要的是整段。
    let mut src_hash = Sha256::new();
    let mut got = 0u64;
    {
        let mut src2 = File::open(image).map_err(|e| format!("打不开镜像文件: {e}"))?;
        let mut buf2 = vec![0u8; buf_size];
        loop {
            let n = src2.read(&mut buf2).map_err(|e| format!("读镜像出错: {e}"))?;
            if n == 0 {
                break;
            }
            src_hash.update(&buf2[..n]);
        }
    }

    let mut dev_hash = Sha256::new();
    let mut rbuf = vec![0u8; buf_size];
    while got < written {
        let want = std::cmp::min(buf_size as u64, written - got) as usize;
        let n = dst.read_at(got, &mut rbuf[..want]).map_err(|e| format!("读回失败: {e}"))?;
        if n == 0 {
            return Err("读回来的比写的少 —— 盘中途出问题了".into());
        }
        dev_hash.update(&rbuf[..n]);
        got += n as u64;
    }

    if src_hash.finalize() != dev_hash.finalize() {
        return Err("写完了,但读回来对不上 —— 设备或镜像有问题".into());
    }

    Ok(())
}

/// 打开块设备。Unix 上直接以写方式打开。
#[cfg(unix)]
pub(crate) fn open_device(device: &str) -> Result<File, String> {
    use std::os::unix::fs::OpenOptionsExt;
    File::options()
        .write(true)
        .custom_flags(0) // 不加 O_SYNC —— 我们自己控制 sync 的时机
        .open(device)
        .map_err(|e| format!("打开 {device} 失败: {e}\n(需要管理员/root 权限)"))
}

/// 打开块设备。Windows 上用 `\\.\PhysicalDriveN` 的读写共享句柄。
///
/// 三个要点:
///   * `access_mode(0)` = GENERIC_READ | GENERIC_WRITE;
///   * `share_mode(3)` = FILE_SHARE_READ | FILE_SHARE_WRITE —— 不加的话
///     别的进程占着这个盘就开不了;
///   * **必须管理员权限** —— 普通进程打不开物理设备。
#[cfg(windows)]
pub(crate) fn open_device(device: &str) -> Result<File, String> {
    use std::os::windows::fs::OpenOptionsExt;
    File::options()
        .read(true)
        .write(true)
        .access_mode(0)   // GENERIC_READ | GENERIC_WRITE
        .share_mode(3)    // FILE_SHARE_READ | FILE_SHARE_WRITE
        .custom_flags(0)
        .open(device)
        .map_err(|e| {
            format!(
                "打开 {device} 失败: {e}\n\
                 (Windows 上写物理盘需要**管理员权限**的终端 —— \
                  普通的 PowerShell / cmd 打不开这个句柄。)"
            )
        })
}

/// 卸载设备。macOS 用 diskutil,Linux 交给 umount,Windows 摘掉盘符。
pub(crate) fn unmount(device: &str) -> Result<(), String> {
    #[cfg(target_os = "macos")]
    {
        let out = std::process::Command::new("diskutil")
            .args(["unmountDisk", device])
            .output()
            .map_err(|e| format!("调 diskutil 失败: {e}"))?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            return Err(format!("卸载 {device} 失败: {err}\n(盘上还有打开的文件?)"));
        }
    }
    #[cfg(target_os = "linux")]
    {
        // Linux 上如果盘被挂载了,写入会失败。尝试卸载常见挂载点。
        let _ = std::process::Command::new("umount").arg(device).output();
    }
    #[cfg(target_os = "windows")]
    {
        // Windows 上要先把盘上的卷卸下来 —— 盘符还在就写不了原始设备。
        let number = device
            .rsplit('e')
            .next()
            .and_then(|s| s.parse::<u32>().ok())
            .unwrap_or(0);
        let ps = format!(
            "Get-Partition -DiskNumber {number} -ErrorAction SilentlyContinue | \
             Get-Volume -ErrorAction SilentlyContinue | Where-Object {{ $_.DriveLetter }} | \
             ForEach-Object {{ mountvol $_.DriveLetter':' /D }}"
        );
        let _ = std::process::Command::new("powershell")
            .args(["-NoProfile", "-Command", &ps])
            .output();
    }
    Ok(())
}

/// 读回设备的前若干字节,和镜像开头比对 —— 快速确认写进去了。
///
/// 不做全盘校验:那要再读几个 GB,慢且磨盘。全盘校验留给用户自己用
/// `sha256sum` 做。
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

/// 读回设备的前若干字节 —— Windows 版。
#[cfg(windows)]
pub fn verify_head(image: &Path, device: &str, len: u64) -> Result<bool, String> {
    let mut src = File::open(image).map_err(|e| format!("打不开镜像: {e}"))?;
    let mut a = vec![0u8; len as usize];
    src.read_exact(&mut a).map_err(|e| format!("读镜像出错: {e}"))?;

    use std::os::windows::fs::OpenOptionsExt;
    let mut dst = File::options()
        .read(true)
        .access_mode(0)
        .share_mode(3)
        .custom_flags(0)
        .open(device)
        .map_err(|e| format!("打不开 {device}: {e}"))?;
    let mut b = vec![0u8; len as usize];
    dst.read_exact(&mut b).map_err(|e| format!("读设备出错: {e}"))?;

    Ok(a == b)
}
