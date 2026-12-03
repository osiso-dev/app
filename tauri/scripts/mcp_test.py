#!/usr/bin/env python3
"""Tauri 版的端到端测试:搜目录 → 选镜像 → 下 → 算 sha256 对账。

    scripts/mcp_test.py [关键词] [并发]

走的是应用内置的 MCP(stdio)—— 跟界面读的是同一份状态、同一套逻辑。
"""

import hashlib
import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "src-tauri/target/release/osiso")
CACHE = os.path.expanduser("~/.local/cache/osiso/image")

keyword = sys.argv[1] if len(sys.argv) > 1 else "openbsd"


class MCP:
    def __init__(self, proc):
        self.p = proc
        self.id = 0

    def send(self, method, params=None, notify=False):
        msg = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        if not notify:
            self.id += 1
            msg["id"] = self.id
        self.p.stdin.write((json.dumps(msg) + "\n").encode())
        self.p.stdin.flush()
        if notify:
            return None
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError("MCP 断了")
            data = json.loads(line)
            if data.get("id") == self.id:
                return data

    def call(self, name, args=None):
        r = self.send("tools/call", {"name": name, "arguments": args or {}})
        text = r["result"]["content"][0]["text"]
        return text, r["result"].get("isError", False)


def main():
    if not os.path.exists(BIN):
        print("先 cargo build --release")
        return 1
    proc = subprocess.Popen(
        [BIN, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, bufsize=0,
    )
    m = MCP(proc)
    try:
        m.send("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}})
        m.send("notifications/initialized", {}, notify=True)

        tools = m.send("tools/list")["result"]["tools"]
        print(f"工具 {len(tools)} 个: {', '.join(t['name'] for t in tools)}")

        hits = json.loads(m.call("search_images", {"query": keyword, "region": "cn", "limit": 5})[0])
        print(f"\n搜 {keyword!r} → {len(hits)} 条")
        if not hits:
            print("没搜到东西")
            return 1
        for x in hits:
            print(f"  {x['id']:44} {x['size_text']:>10}  {x['urls'][0][:70] if x['urls'] else '(无源)'}")

        target = min(hits, key=lambda x: x["size"])
        print(f"\n选: {target['id']}  {target['size_text']}")
        print("select_image →", m.call("select_image", {"id": target["id"]})[0])

        os.makedirs(CACHE, exist_ok=True)
        dest = os.path.join(CACHE, target["file"])
        if os.path.exists(dest):
            os.remove(dest)

        t0 = time.time()
        print("download_image →", m.call("download_image")[0])
        last = None
        while True:
            time.sleep(0.5)
            st = json.loads(m.call("download_status")[0])
            line = f"  {st.get('percent',0):3d}%  {st.get('received',0)/1048576:8.1f} / {st.get('total',0)/1048576:.1f} MB  并发={st.get('active','?')}"
            if line != last:
                print(line)
                last = line
            if st.get("state") in ("done", "failed", "cancelled"):
                print("最终状态:", st)
                if st.get("state") != "done":
                    return 1
                break
            if time.time() - t0 > 600:
                print("超时")
                return 1

        dt = time.time() - t0
        size = os.path.getsize(dest)
        print(f"\n落盘: {dest}")
        print(f"  {size} 字节 ({size/1048576:.2f} MB)  用时 {dt:.1f}s  平均 {size/dt/1048576:.2f} MB/s")

        h = hashlib.sha256()
        with open(dest, "rb") as f:
            while True:
                b = f.read(1 << 20)
                if not b:
                    break
                h.update(b)
        got = h.hexdigest()
        want = target["sha256"]
        print(f"  sha256 {got}")
        print(f"  期望   {want}")
        ok = got.lower() == want.lower()
        print("  校验:", "过" if ok else "不过")

        print("\nlist_cached →", m.call("list_cached")[0][:300])
        return 0 if ok else 1
    finally:
        proc.kill()


if __name__ == "__main__":
    sys.exit(main())
