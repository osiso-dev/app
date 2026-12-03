// 找出 osiso 窗口 —— 截图脚本用。
//
//   swift scripts/winid.swift [进程名]              打印窗口号
//   swift scripts/winid.swift --bounds [进程名]      打印 x,y,w,h
//
// 只认 layer == 0 的正常窗口(去掉阴影/辅助窗口),取面积最大的那个。

import CoreGraphics
import Foundation

// `swift scripts/winid.swift [--bounds] [进程名]` —— 脚本路径也在参数里,
// 所以按"最后一个不是脚本、也不是开关的"当进程名。
let raw = CommandLine.arguments
let wantBounds = raw.contains("--bounds")
let wanted = raw.last(where: { $0 != "--bounds" && !$0.hasSuffix(".swift") }) ?? "osiso"

let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []

var best: (id: Int, area: Double, bounds: [String: Any])?
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    guard owner.lowercased() == wanted.lowercased() else { continue }
    guard (w[kCGWindowLayer as String] as? Int) == 0 else { continue }
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let area = (b["Width"] as? Double ?? 0) * (b["Height"] as? Double ?? 0)
    guard area > 1000 else { continue }
    let id = w[kCGWindowNumber as String] as? Int ?? 0
    if best == nil || area > best!.area { best = (id, area, b) }
}

guard let best else { exit(1) }

if wantBounds {
    let x = Int(best.bounds["X"] as? Double ?? 0)
    let y = Int(best.bounds["Y"] as? Double ?? 0)
    let w = Int(best.bounds["Width"] as? Double ?? 0)
    let h = Int(best.bounds["Height"] as? Double ?? 0)
    print("\(x),\(y),\(w),\(h)")
} else {
    print(best.id)
}
