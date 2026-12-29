# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
"""查中英对照表：每句界面文字都有英文，占位符对得上，没有多余的，也没有忘了接进来的中文。用法：python3 cli/test_words.py"""
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FILES = ["core/" + n for n in "main Dialog Ops Box Extras Grant Age keeper/Keeper".split()] + ["app/" + n for n in "Knokey Setup Settings Vault".split()]
CJK = re.compile("[\u3000-\u303f\u4e00-\u9fff\uff00-\uffef]")
# 内部固定用中文的词，和不是界面文字的几处
INNER = set("""名称 类型 环境 归属 权限 引擎 数据库 引用 私钥文件 控制台 网址 账号 核验 服务器 机器配置 环境配置 云账号 网页账号 自动 问我 必问 禁止 个人 公司
时间 谁 动作 卡片 详情 地址 缺密钥 文本 密文 终端 管理软件 密码 安全 数据 通用 使用记录.log 被拒绝 没人点 没有填 弹窗显示 改地址 核对 导入 长期授权 取消授权 恢复询问
改卡片 新建 填密钥 删密钥 改权限 本人解锁 本人查看 本人复制 笔记 变量 小节 字段 正则 改成 否则 比对 纯文本 说明 中文 生产 可连接 新的一行\\n ,，、 /Knokey/密文""".split())
INNER_IN = ("host: \\nport: 22", "型号: \\n系统: ", "引用: ", "引擎: postgres", "控制台: ", "网址: \\n账号: ", "<!-- AI KeyBox ", "(?i)do[opr]")


def close(t, i):
    """跳过 \\( … )，返回右括号后面的位置和里面的字符串。"""
    depth, inner = 1, []
    while depth:
        if t[i] == '"':
            s = string(t, i); inner.append(s); i = s[1]; continue
        depth += (t[i] == "(") - (t[i] == ")"); i += 1
    return i, inner


def string(t, i):
    """读一个字符串：(开头, 结尾, 换成占位符的内容, 里面套着的字符串)"""
    start, key, inner, n = i, "", [], 0
    i += 1
    while t[i] != '"':
        if t.startswith("\\(", i):
            i, x = close(t, i + 2); inner += x; key += "{%d}" % n; n += 1
        elif t[i] == "\\":
            key += t[i:i + 2]; i += 2
        else:
            key += t[i]; i += 1
    return start, i + 1, key, inner


def strings(t):
    i = 0
    while i < len(t):
        if t.startswith("//", i): i = t.find("\n", i) % (len(t) + 1)
        elif t.startswith('"""', i): i = t.index('"""', i + 3) + 3
        elif t.startswith('#"', i): i = t.index('"#', i) + 2
        elif re.match(r"(?<=[( ])/[^\n/ *=][^\n/]*/[,)]", t[i:]) or (t[i] == "/" and t[i - 1] in "( " and re.match(r"/[^\n/ *=][^\n/]*/[,)]", t[i:])): i = t.index("/", i + 1) + 1
        elif t[i] == '"': s = string(t, i); yield s; i = s[1]
        else: i += 1


def walk(ss):
    for s in ss:
        yield s
        yield from walk(s[3])


table, bad, used = {}, [], set()
for k, v in re.findall(r'^    "((?:[^"\\]|\\.)*)": "((?:[^"\\]|\\.)*)",$', (ROOT / "core/English.swift").read_text("utf8"), re.M):
    if k in table: bad.append("重复：" + k)
    table[k] = v
    if CJK.search(v): bad.append("英文里有中文：" + v)
    if set(re.findall(r"\{(\d+)\}", k)) != set(re.findall(r"\{(\d+)[?}]", v)): bad.append("占位符对不上：%s => %s" % (k, v))
for f in FILES:
    t = (ROOT / (f + ".swift")).read_text("utf8")
    for a, _, k, _ in walk(strings(t)):
        if t[a - 5:a] == "done(":
            used.add("记录 " + k)
            if "记录 " + k not in table: bad.append("没有英文：%s  记录 %s" % (f, k))
        elif t[a - 2:a] == "L(":
            used.add(k)
            if k not in table: bad.append("没有英文：%s  %s" % (f, k))
        elif CJK.search(k):
            used.add(k)
            if k not in INNER and not k.startswith(INNER_IN): bad.append("没接进来：%s:%d  %s" % (f, t.count("\n", 0, a) + 1, k))
extra = [k for k in table if k not in used and k not in INNER | {"型号", "系统", "Agent"} and not k.startswith("记录 ")]
bad += ["多余：" + k for k in extra]
print("\n".join(bad) or "对照表没有问题，共 %d 条" % len(table))
sys.exit(bool(bad))
