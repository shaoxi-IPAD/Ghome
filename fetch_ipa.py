#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
从仓库 dist 分支取回构建好的 IPA。

本机 objects.githubusercontent.com 被代理拦截（Actions artifact 下载不了），
但 codeload.github.com 可用，因此走 codeload 拉 tar.gz 再解出 IPA。

用法：python fetch_ipa.py [owner/repo] [输出目录]
"""
import io
import os
import sys
import tarfile
import urllib.error
import urllib.request

REPO = sys.argv[1] if len(sys.argv) > 1 else "shaoxi-IPAD/Ghome"
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "dist")
URL = "https://codeload.github.com/%s/tar.gz/refs/heads/dist" % REPO

os.makedirs(OUT, exist_ok=True)
print("下载: %s" % URL)
req = urllib.request.Request(URL, headers={"User-Agent": "shaoxi-builder"})
try:
    with urllib.request.urlopen(req, timeout=300) as r:
        data = r.read()
except urllib.error.HTTPError as e:
    print("HTTP %s：dist 分支可能还不存在（编译未完成或失败）" % e.code)
    sys.exit(1)

print("压缩包 %.2f MB" % (len(data) / 1048576.0))
found = 0
with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
    for m in tf.getmembers():
        base = os.path.basename(m.name)
        if not m.isfile():
            continue
        if base.endswith(".ipa") or base in ("BUILD_TIME.txt", "BUILD_INFO.txt") or base.endswith(".md5"):
            target = os.path.join(OUT, base)
            with open(target, "wb") as fo:
                fo.write(tf.extractfile(m).read())
            print("  解出: %s (%.2f MB)" % (target, os.path.getsize(target) / 1048576.0))
            found += 1

if not found:
    print("包内没找到 IPA")
    sys.exit(1)
print("\n输出目录: %s" % OUT)
