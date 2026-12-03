#!/usr/bin/env python3
"""盯下载状态用 —— 每秒打印一次 state。

    scripts/dl_test.py <关键词> [秒数]
"""

import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, ".build/release/osiso")

keyword = sys.argv[1] if len(sys.argv) > 1 else "openbsd"
seconds = int(sys.argv[2]) if len(sys.argv) > 2 else 40
region = sys.argv[3] if len(sys.argv) > 3 else "cn"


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
        return r["result"]["content"][0]["text"], r["result"].get("isError", False)


proc = subprocess.Popen([BIN, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL, bufsize=0)
m = MCP(proc)
try:
    m.send("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}})
    m.send("notifications/initialized", {}, notify=True)

    hits = json.loads(m.call("search_images", {"query": keyword, "limit": 20, "region": region})[0])
    if not hits:
        print("没搜到"); sys.exit(1)
    target = min(hits, key=lambda h: h["size"])
    print("目标:", target["id"], target["size_text"], target["urls"][0])
    m.call("select_image", {"id": target["id"]})
    print(m.call("download_image")[0])

    t0 = time.time()
    while time.time() - t0 < seconds:
        time.sleep(1)
        st = json.loads(m.call("download_status")[0])
        print(f"  {time.time()-t0:5.1f}s state={st.get('state')} "
              f"{st.get('received',0)/1048576:8.2f}/{st.get('total',0)/1048576:.2f} MB "
              f"{st.get('percent',0):3d}%  并发={st.get('active','?')}/{st.get('peak_active','?')}  "
              f"err={st.get('error','')!r}")
        if st.get("state") in ("done", "failed", "cancelled"):
            break
finally:
    proc.kill()
