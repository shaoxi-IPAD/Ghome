#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
通过 GitHub REST API 推送本地仓库内容（不依赖 git push）。

背景：本机网络代理只放行 api.github.com / codeload.github.com，
github.com 主站（git push 走这里）被拦。因此改用 Git Data API：
  blob -> tree -> commit -> ref

用法：
  GITHUB_TOKEN=ghp_xxx python push_api.py [owner/repo]
"""
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"
REPO = sys.argv[1] if len(sys.argv) > 1 else "shaoxi-IPAD/Ghome"
TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()
ROOT = os.path.dirname(os.path.abspath(__file__))

if not TOKEN:
    print("ERROR: 需要环境变量 GITHUB_TOKEN")
    sys.exit(2)


def call(method, path, payload=None, ok=(200, 201, 204)):
    url = path if path.startswith("http") else API + path
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + TOKEN)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "shaoxi-builder")
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=90) as r:
            body = r.read()
            return r.status, (json.loads(body) if body else {})
    except urllib.error.HTTPError as e:
        body = e.read()[:600].decode("utf-8", "replace")
        return e.code, {"error": body}


# ---- 0. 校验令牌 ----
st, me = call("GET", "/user")
if st != 200:
    print("令牌校验失败 (%s): %s" % (st, me))
    sys.exit(1)
print("已认证为: %s" % me.get("login"))

st, repo = call("GET", "/repos/" + REPO)
if st != 200:
    print("仓库不可访问 (%s): %s" % (st, repo))
    sys.exit(1)
print("仓库: %s (private=%s, default=%s)" % (repo["full_name"], repo["private"], repo.get("default_branch")))

# ---- 1. 列出要提交的文件（以本地 git 索引为准，尊重 .gitignore） ----
files = subprocess.check_output(
    ["git", "-C", ROOT, "ls-files"], text=True, encoding="utf-8"
).split("\n")
files = [f for f in files if f.strip()]
print("待上传文件: %d 个" % len(files))

# ---- 2. 逐个创建 blob ----
tree_items = []
total = 0
for i, rel in enumerate(files, 1):
    abspath = os.path.join(ROOT, rel.replace("/", os.sep))
    with open(abspath, "rb") as fh:
        raw = fh.read()
    total += len(raw)
    if len(raw) == 0:
        # 空文件也用 blob，保证目录结构一致
        content = ""
    else:
        content = base64.b64encode(raw).decode()
    st, r = call("POST", "/repos/%s/git/blobs" % REPO, {"content": content, "encoding": "base64"})
    if st not in (200, 201):
        print("blob 失败 %s (%s): %s" % (rel, st, r))
        sys.exit(1)
    tree_items.append({"path": rel, "mode": "100644", "type": "blob", "sha": r["sha"]})
    if i % 25 == 0 or i == len(files):
        print("  blob %d/%d ..." % (i, len(files)))

print("总上传字节: %.1f MB" % (total / 1048576.0))

# ---- 3. 创建 tree ----
st, t = call("POST", "/repos/%s/git/trees" % REPO, {"tree": tree_items})
if st not in (200, 201):
    print("tree 失败 (%s): %s" % (st, t))
    sys.exit(1)
print("tree: %s" % t["sha"])

# ---- 4. 取现有 ref（空仓库则没有） ----
parents = []
st, ref = call("GET", "/repos/%s/git/ref/heads/main" % REPO, ok=(200, 404, 409))
if st == 200:
    parents = [ref["object"]["sha"]]
    print("已有 main 头: %s" % parents[0])
else:
    print("空仓库，创建首个提交")

msg = subprocess.check_output(
    ["git", "-C", ROOT, "log", "-1", "--pretty=%B"], text=True, encoding="utf-8"
).strip() or "劭希评琴 iOS 版"

# ---- 5. 创建 commit ----
payload = {"message": msg, "tree": t["sha"]}
if parents:
    payload["parents"] = parents
st, c = call("POST", "/repos/%s/git/commits" % REPO, payload)
if st not in (200, 201):
    print("commit 失败 (%s): %s" % (st, c))
    sys.exit(1)
print("commit: %s" % c["sha"])

# ---- 6. 建立/更新 ref ----
if parents:
    st, r = call("PATCH", "/repos/%s/git/refs/heads/main" % REPO, {"sha": c["sha"], "force": True})
else:
    st, r = call("POST", "/repos/%s/git/refs" % REPO, {"ref": "refs/heads/main", "sha": c["sha"]})
if st not in (200, 201):
    print("ref 失败 (%s): %s" % (st, r))
    sys.exit(1)

print("")
print("推送完成: https://api.github.com/repos/%s/commits/main" % REPO)
print("网页查看: https://github.com/%s" % REPO)
