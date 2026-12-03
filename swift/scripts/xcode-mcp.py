#!/usr/bin/env python3
"""Xcode MCP 客户端 —— 调 Xcode 自带的那些工具。

    scripts/xcode-mcp.py tools                      列出全部工具
    scripts/xcode-mcp.py schema <工具名>            看某个工具的参数
    scripts/xcode-mcp.py call <工具名> [JSON 参数]  调一个工具
    scripts/xcode-mcp.py call <工具名> @文件.json   参数从文件读

桥是 `xcrun mcpbridge` —— Xcode 自己的 MCP 服务(54 个工具:
RenderPreview / RunAllTests / XcodeNewProject / StringCatalog* ...)。

**这些工具不需要屏幕录制权限**:预览是 Xcode 自己渲染的,测试是
XCUITest 自己的进程在驱动 —— 都不是"问系统屏幕上现在长什么样"。
"""

import json
import os
import subprocess
import sys

TIMEOUT = 900


class XcodeMCP:
    def __init__(self):
        self.p = subprocess.Popen(
            ["xcrun", "mcpbridge"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.id = 0
        self._request("initialize", {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "osiso", "version": "0.2.0"},
        })
        self._notify("notifications/initialized", {})

    def _notify(self, method, params):
        self.p.stdin.write((json.dumps({"jsonrpc": "2.0", "method": method, "params": params}) + "\n").encode())
        self.p.stdin.flush()

    def _request(self, method, params):
        self.id += 1
        want = self.id
        self.p.stdin.write((json.dumps({
            "jsonrpc": "2.0", "id": want, "method": method, "params": params,
        }) + "\n").encode())
        self.p.stdin.flush()
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError("mcpbridge 断了")
            msg = json.loads(line)
            if msg.get("id") == want:
                if "error" in msg:
                    raise RuntimeError(json.dumps(msg["error"], ensure_ascii=False))
                return msg.get("result", {})

    def call(self, name, args=None):
        r = self._request("tools/call", {"name": name, "arguments": args or {}})
        text = "\n".join(
            c.get("text", "") for c in r.get("content", []) if c.get("type") == "text"
        )
        return {"isError": r.get("isError", False), "text": text, "raw": r}

    def close(self):
        try:
            self.p.kill()
        except Exception:
            pass


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    cmd = sys.argv[1]
    m = XcodeMCP()
    try:
        if cmd == "tools":
            tools = m._request("tools/list", {})["tools"]
            print(f"{len(tools)} 个工具\n")
            for t in tools:
                props = list((t.get("inputSchema") or {}).get("properties", {}).keys())
                print(f"{t['name']}({', '.join(props)})")
        elif cmd == "schema":
            tools = m._request("tools/list", {})["tools"]
            for t in tools:
                if t["name"] == sys.argv[2]:
                    print(json.dumps(t, ensure_ascii=False, indent=2))
                    return 0
            print("没有这个工具")
            return 1
        elif cmd == "call":
            name = sys.argv[2]
            args = {}
            if len(sys.argv) > 3:
                raw = sys.argv[3]
                if raw.startswith("@"):
                    with open(raw[1:], encoding="utf-8") as f:
                        args = json.load(f)
                else:
                    args = json.loads(raw)
            out = m.call(name, args)
            print(out["text"] or json.dumps(out["raw"], ensure_ascii=False, indent=2))
            return 1 if out["isError"] else 0
        else:
            print(__doc__)
            return 2
    finally:
        m.close()


if __name__ == "__main__":
    sys.exit(main())
