import Foundation

/// 路径是不是在另一个路径**里面**。
///
/// 用来判"镜像文件是不是就在这块盘上"——
/// `/Volumes/USB` 里面的是,`/Volumes/USBX` 不是。
///
/// **不能简单地用 `hasPrefix`** ——
/// `/Volumes/USB` 是 `/Volumes/USBX/foo.iso` 的前缀,但不是它的父目录。
func pathIsInside(_ parent: String, _ child: String) -> Bool {
    let root = parent.hasSuffix("/") ? parent : parent + "/"
    return child.hasPrefix(root)
}

/// 这个文件名是不是压缩包。
///
/// **本应用不解压** —— 压缩包会被原样写进盘里,
/// 结果是盘上有���个压缩流,插到别的机器上根本起不来。
/// 所以这种文件要被拒绝,而不是"写成功"了事。
func hasCompressedExtension(_ name: String) -> Bool {
    let lower = name.lowercased()
    return [".gz", ".bz2", ".xz", ".zip", ".zst", ".7z", ".lz", ".lzma", ".z"]
        .contains { lower.hasSuffix($0) }
}
