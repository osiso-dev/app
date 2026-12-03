#!/usr/bin/env python3
"""MCP 端到端测试:搜目录 → 选镜像 → 下载 → 校验。

    scripts/mcp_test.py [镜像关键词] [并发数]

用 OpenBSD 的 cd80.iso(12 MB)试 —— 够小,又能真的走分段下载。
"""

import hashlib
import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, ".build/release/osiso")
CACHE = os.path.expanduser("~/.local/cache/osiso/image")

keyword = sys.argv[1] if len(sys.argv) > 1 else "openbsd"
concurrency = sys.argv[2] if len(sys.argv) > 2 else "4"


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
        err = r["result"].get("isError", False)
        return text, err


def main():
    env = dict(os.environ)
    proc = subprocess.Popen(
        [BIN, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, env=env, bufsize=0,
    )
    m = MCP(proc)
    try:
        m.send("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}})
        m.send("notifications/initialized", {}, notify=True)

        tools = m.send("tools/list")["result"]["tools"]
        print(f"工具 {len(tools)} 个: {', '.join(t['name'] for t in tools)}")

        # 1. 搜
        text, err = m.call("search_images", {"query": keyword, "region": "cn", "limit": 5})
        hits = json.loads(text)
        print(f"\n搜 {keyword!r} → {len(hits)} 条")
        if not hits:
            print("没搜到东西"); return 1
        for h in hits:
            print(f"  {h['id']:44} {h['size_text']:>10}  {h['urls'][0][:70] if h['urls'] else '(无源)'}")
        if err:
            print("搜索报错"); return 1

        # 挑体积最小的那条 —— 测起来快
        target = min(hits, key=lambda h: h["size"])
        print(f"\n选: {target['id']}  {target['size_text']}")

        # 2. 选
        text, err = m.call("select_image", {"id": target["id"]})
        print("select_image →", text)
        if err:
            return 1

        # 3. 量一下装不装得下(没有设备,应该报没选设备)
        text, _ = m.call("check_fit")
        print("check_fit →", text)

        # 4. 下
        os.makedirs(CACHE, exist_ok=True)
        dest = os.path.join(CACHE, target["file"])
        if os.path.exists(dest):
            os.remove(dest)

        t0 = time.time()
        text, err = m.call("download_image")
        print("download_image →", text)
        if err:
            return 1

        # 5. 盯进度
        last = None
        while True:
            time.sleep(0.4)
            text, _ = m.call("download_status")
            st = json.loads(text)
            pct = st.get("percent", 0)
            line = f"  {pct:3d}%  {st.get('received',0)/1048576:8.1f} / {st.get('total',0)/1048576:.1f} MB"
            if line != last:
                print(line)
                last = line
            if st.get("state") in ("done", "failed", "cancelled"):
                print("最终状态:", st)
                if st.get("state") != "done":
                    return 1
                break
            if time.time() - t0 > 600:
                print("超时"); return 1

        dt = time.time() - t0
        size = os.path.getsize(dest)
        print(f"\n落盘: {dest}")
        print(f"  {size} 字节 ({size/1048576:.2f} MB)  用时 {dt:.1f}s  平均 {size/dt/1048576:.2f} MB/s")

        # 6. 校验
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

        # 7. 缓存列表
        text, _ = m.call("list_cached")
        print("\nlist_cached →", text[:300])

        return 0 if ok else 1
    finally:
        proc.kill()


if __name__ == "__main__":
    sys.exit(main())
