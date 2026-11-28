#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
Xcode project.pbxproj 离线语法校验器。

起因：云编译报
  CFPropertyListCreateFromXMLData(): Old-style plist parser: missing semicolon
  The project 'ShaoXiPiano' is damaged and cannot be opened due to a parse error.
这种错误在 Windows 上肉眼很难看出来，而每轮 CI 要等好几分钟。
这里实现一个足够严格的旧式 plist 递归下降解析器，本地就能发现：

  * 缺分号 / 缺逗号
  * 花括号、圆括号不配对
  * 未加引号的特殊字符值（如 $(TARGET_NAME)）
  * 悬空 key（有 key 没 value）

用法：python check_pbxproj.py [路径]
"""
import os
import sys

PUNCT = "{}()=;,"


class ParseError(Exception):
    pass


class Lexer:
    def __init__(self, text):
        self.s = text
        self.i = 0
        self.n = len(text)

    def _skip(self):
        while self.i < self.n:
            c = self.s[self.i]
            if c in " \t\r\n":
                self.i += 1
            elif c == "/" and self.s.startswith("/*", self.i):
                end = self.s.find("*/", self.i + 2)
                if end < 0:
                    raise ParseError("注释未闭合，起始位置 %d" % self.i)
                self.i = end + 2
            elif c == "/" and self.s.startswith("//", self.i):
                end = self.s.find("\n", self.i)
                self.i = self.n if end < 0 else end + 1
            else:
                return

    def next_token(self):
        self._skip()
        if self.i >= self.n:
            return ("EOF", None, self.i)
        c = self.s[self.i]
        if c in PUNCT:
            self.i += 1
            return ("PUNCT", c, self.i - 1)
        if c == '"':
            start = self.i
            self.i += 1
            buf = []
            while self.i < self.n:
                ch = self.s[self.i]
                if ch == "\\":
                    buf.append(self.s[self.i:self.i + 2])
                    self.i += 2
                    continue
                if ch == '"':
                    self.i += 1
                    return ("STRING", "".join(buf), start)
                buf.append(ch)
                self.i += 1
            raise ParseError("字符串未闭合，起始位置 %d" % start)
        # 裸字符串
        start = self.i
        while self.i < self.n and self.s[self.i] not in PUNCT and self.s[self.i] not in ' \t\r\n"':
            if self.s.startswith("/*", self.i) or self.s.startswith("//", self.i):
                break
            self.i += 1
        if self.i == start:
            raise ParseError("无法识别的字符 %r 位置 %d" % (c, self.i))
        return ("BARE", self.s[start:self.i], start)


class Parser:
    def __init__(self, text):
        self.lx = Lexer(text)
        self.buf = None
        self.errors = []

    def peek(self):
        if self.buf is None:
            self.buf = self.lx.next_token()
        return self.buf

    def take(self):
        t = self.peek()
        self.buf = None
        return t

    def line_of(self, pos):
        return self.s[:pos].count("\n") + 1 if hasattr(self, "s") else -1

    def parse(self):
        self.s = self.lx.s
        v = self.value()
        t = self.peek()
        if t[0] != "EOF":
            self.errors.append("顶层结束后仍有内容：%r 行 %d" % (t[1], self.line_of(t[2])))
        return v

    def value(self):
        kind, val, pos = self.take()
        if kind == "PUNCT" and val == "{":
            return self.dictionary(pos)
        if kind == "PUNCT" and val == "(":
            return self.array(pos)
        if kind in ("STRING", "BARE"):
            return val
        raise ParseError("期望值，但读到 %r，行 %d" % (val, self.line_of(pos)))

    def dictionary(self, start_pos):
        d = {}
        while True:
            kind, val, pos = self.peek()
            if kind == "PUNCT" and val == "}":
                self.take()
                return d
            if kind == "EOF":
                raise ParseError("花括号未闭合，起始行 %d" % self.line_of(start_pos))
            key = self.value()
            kind2, val2, pos2 = self.take()
            if not (kind2 == "PUNCT" and val2 == "="):
                raise ParseError("键 %r 之后缺少 '='，行 %d（常见原因：上一行漏了 ';'）"
                                 % (key, self.line_of(pos2)))
            d[str(key)] = self.value()
            kind3, val3, pos3 = self.take()
            if not (kind3 == "PUNCT" and val3 == ";"):
                raise ParseError("键 %r 的值之后缺少 ';'，行 %d（读到 %r）"
                                 % (key, self.line_of(pos3), val3))

    def array(self, start_pos):
        arr = []
        while True:
            kind, val, pos = self.peek()
            if kind == "PUNCT" and val == ")":
                self.take()
                return arr
            if kind == "EOF":
                raise ParseError("圆括号未闭合，起始行 %d" % self.line_of(start_pos))
            arr.append(self.value())
            kind2, val2, pos2 = self.take()
            if kind2 == "PUNCT" and val2 == ",":
                continue
            if kind2 == "PUNCT" and val2 == ")":
                return arr
            raise ParseError("数组元素之后缺少 ','，行 %d（读到 %r）" % (self.line_of(pos2), val2))


def check_bare_values(text):
    """额外检查：值以 $( 开头却没加引号（Xcode 会解析失败）"""
    problems = []
    for i, line in enumerate(text.split("\n"), 1):
        s = line.strip()
        if "=" not in s:
            continue
        rhs = s.split("=", 1)[1].strip()
        if rhs.startswith("$(") and not rhs.startswith('"'):
            problems.append("行 %d: 未加引号的变量值 -> %s" % (i, s))
    return problems


def check_paths(root, proj_dir):
    """按 PBXGroup 层级解析每个 PBXFileReference 的真实路径，并检查是否存在。

    这一步能抓到「分组 path 少写一段」导致的
      error: lstat(.../Resources/OSMD): No such file or directory
    """
    objs = root.get("objects") or {}
    proj = None
    for v in objs.values():
        if isinstance(v, dict) and v.get("isa") == "PBXProject":
            proj = v
            break
    if not proj:
        return ["找不到 PBXProject"]

    problems = []

    def walk(gid, base, seen):
        if gid in seen:
            return
        seen.add(gid)
        g = objs.get(gid)
        if not isinstance(g, dict):
            return
        for child in g.get("children") or []:
            c = objs.get(child)
            if not isinstance(c, dict):
                continue
            isa = c.get("isa")
            tree = c.get("sourceTree", "<group>")
            path = c.get("path", "")
            if tree == "SOURCE_ROOT":
                full = os.path.normpath(os.path.join(proj_dir, path))
            elif tree == "BUILT_PRODUCTS_DIR":
                continue
            elif tree == "<group>":
                full = os.path.normpath(os.path.join(base, path)) if path else base
            else:
                continue
            if isa == "PBXGroup":
                walk(child, full, seen)
            elif isa == "PBXFileReference" and path:
                if not os.path.exists(full):
                    problems.append("路径不存在: %s  (isa=%s, sourceTree=%s)"
                                    % (os.path.relpath(full, proj_dir), isa, tree))
        return

    walk(proj.get("mainGroup"), proj_dir, set())
    return problems


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "ShaoXiPiano.xcodeproj/project.pbxproj"
    text = open(path, encoding="utf-8").read()
    p = Parser(text)
    ok = True
    proj_dir = os.path.dirname(os.path.dirname(os.path.abspath(path)))
    try:
        root = p.parse()
        print("解析成功：顶层键 %d 个" % len(root))
        objv = root.get("objectVersion")
        print("  objectVersion =", objv)
        objs = root.get("objects") or {}
        print("  objects 条目 =", len(objs))
        for k in ("PBXProject", "PBXNativeTarget", "PBXSourcesBuildPhase",
                  "PBXResourcesBuildPhase", "PBXGroup", "XCBuildConfiguration"):
            cnt = sum(1 for v in objs.values() if isinstance(v, dict) and v.get("isa") == k)
            print("  %-26s %d" % (k, cnt))
            if cnt == 0:
                print("    !! 缺少 %s" % k)
                ok = False
        files = [v for v in objs.values() if isinstance(v, dict) and v.get("isa") == "PBXFileReference"]
        print("  PBXFileReference =", len(files))

        print("\n路径检查（相对 %s）：" % os.path.basename(proj_dir))
        probs = check_paths(root, proj_dir)
        if probs:
            for x in probs:
                print("  !! " + x)
            ok = False
        else:
            print("  全部引用路径均存在")
    except ParseError as e:
        print("解析失败：%s" % e)
        ok = False

    probs = check_bare_values(text)
    if probs:
        print("\n未加引号的问题值：")
        for x in probs:
            print("  " + x)
        ok = False

    print("\n结果：", "通过" if ok else "存在问题")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
