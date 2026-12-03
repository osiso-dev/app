// osiso —— Tauri 版的入口。真正的活都在 lib.rs 里。

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    // --mcp:只跑 MCP 服务,不开窗口。给人用的那个应用不受影响。
    if std::env::args().any(|a| a == "--mcp") {
        osiso_lib::mcp::run();
        return;
    }
    osiso_lib::run()
}
