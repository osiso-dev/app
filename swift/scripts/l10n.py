#!/usr/bin/env python3
"""改文案 —— String Catalog 是唯一的来源。

    scripts/l10n.py list                      看有哪些 key
    scripts/l10n.py add <key> <中文> <English>  加一条
    scripts/l10n.py set <key> <中文> <English>  改一条
    scripts/l10n.py rm <key>                  删一条
    scripts/l10n.py check                     有没有 key 没被代码用到 / 用了但目录里没有

目录文件:Sources/osiso/Resources/Localizable.xcstrings
"""

import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Sources/osiso/Resources/Localizable.xcstrings")
SOURCES = os.path.join(ROOT, "Sources/osiso")


def load():
    with open(CATALOG, encoding="utf-8") as f:
        return json.load(f)


def save(cat):
    with open(CATALOG, "w", encoding="utf-8") as f:
        json.dump(cat, f, ensure_ascii=False, indent=2)
        f.write("\n")


def unit(value, state="translated"):
    # String Catalog 的格式串用 %@ —— 把 {0} 这种写法换过去。
    value = re.sub(r"\{\d+\}", "%@", value)
    return {"stringUnit": {"state": state, "value": value}}


def set_key(cat, key, zh, en, comment=None):
    entry = cat["strings"].get(key, {})
    if comment:
        entry["comment"] = comment
    locs = entry.setdefault("localizations", {})
    locs["zh-Hans"] = unit(zh)
    locs["en"] = unit(en)
    cat["strings"][key] = entry


def code_keys():
    """代码里用到的 key。

    三种写法都要认,不然会把还在用的 key 报成"没用上" ——
    而 `check` 的"多出来的"那一栏是**用来删 key 的**,报错等于埋雷。

      1. `L.t("err.openDevice")`          —— 直接的字面量
      2. `L.t("err." + code)`             —— 前缀 + 变量:这一族都算用上了
      3. `L.t(Self.titles[i])`            —— 数组里的字面量也是 key
    """
    found = set()
    prefixes = set()
    arrays = set()
    patterns = set()
    # `var key: String { case .direct: return "tab.direct" ... }` ——
    # 这种"字面量藏在 key 属性里"的写法,靠 `L.t(page.key)` 用。
    key_returns = re.compile(
        r'var\s+key\s*:\s*String\s*\{(.*?)\n\s*\}', re.DOTALL)

    literal = re.compile(r'L\.t\(\s*"([^"]+)"')
    # 前缀式:字面量 + 变量 —— 常见写法是先把前缀拼好再 L.t(key)
    prefix = re.compile(r'"([^"]+)"\s*\+')
    # 数组式:let titles = ["a.b", "c.d"]
    array = re.compile(r'(?:let|var)\s+\w+\s*(?::[^=\]]+)?=\s*\[([^\]]+)\]')
    quoted = re.compile(r'"([^"]+)"')
    # key 长什么样:小写、点分、没有空格
    keyish = re.compile(r'^[a-z0-9]+(\.[a-z0-9_]+)+$')

    for base, _dirs, files in os.walk(SOURCES):
        for name in files:
            if not name.endswith(".swift"):
                continue
            with open(os.path.join(base, name), encoding="utf-8") as f:
                text = f.read()
            found.update(literal.findall(text))
            # key 属性里 return 的字面量 ——
            # 只收**本身就像 key 的**(带点),`"catalog"` 这种是后缀,
            # 真正的 key 是 `L.t("lib.tab.\(tab.key)")` 拼出来的。
            for block in key_returns.findall(text):
                for v in quoted.findall(block):
                    if keyish.match(v):
                        found.add(v)
            prefixes.update(prefix.findall(text))
            # 插值式:L.t("lib.tab.\(tab.key)") —— 前缀那一段算一族
            for lit in literal.findall(text):
                if "\\(" in lit:
                    prefixes.add(lit.split("\\(")[0])
                    patterns.add(lit)
            for group in array.findall(text):
                items = quoted.findall(group)
                # 整组都长得像 key 才算 —— 别把 `["USB", "SATA"]` 也当成文案
                if items and all(keyish.match(i) for i in items):
                    arrays.update(items)

    # 前缀族:目录里凡是以它开头的 key,都算用上了
    catalog = load()
    for p in prefixes:
        for k in catalog["strings"]:
            if k.startswith(p):
                found.add(k)

    found.update(arrays)
    found.difference_update(patterns)
    return found


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    cmd = sys.argv[1]
    cat = load()

    if cmd == "list":
        for k in sorted(cat["strings"]):
            print(k)
        return 0

    if cmd in ("add", "set"):
        if len(sys.argv) < 5:
            print("用法: l10n.py %s <key> <中文> <English>" % cmd)
            return 2
        set_key(cat, sys.argv[2], sys.argv[3], sys.argv[4])
        save(cat)
        print("好了:", sys.argv[2])
        return 0

    if cmd == "rm":
        cat["strings"].pop(sys.argv[2], None)
        save(cat)
        print("删了:", sys.argv[2])
        return 0

    if cmd == "check":
        used = code_keys()
        have = set(cat["strings"])
        # 插值拼出来的("lib.tab.\(tab.key)")不是 key,前缀那一条已经算过了
        missing = sorted(k for k in used - have if "\\(" not in k)
        unused = sorted(have - used)
        for k in missing:
            print("代码里用了,目录里没有:", k)
        for k in unused:
            print("目录里有,代码里没用到:", k)
        print(f"用了 {len(used)} 条,目录里 {len(have)} 条,缺 {len(missing)},多 {len(unused)}")
        return 1 if missing else 0

    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
