#!/usr/bin/python3 -I
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
"""key：AI KeyBox（钥匙管家）的命令。面向 AI Agent 的密钥管理工具。

说明写在卡片里，谁都能读；密钥单独加密，只能代为使用，没有显示密钥的命令。

  key find [词…]                 搜卡片，不带词列出全部
  key show <卡片>                看说明、配置和密钥状态
  key connect <卡片> [-- 命令]   连服务器或数据库
  key run <卡片…> -- <命令>      把卡片里的变量和密钥交给这一条命令，输出自动遮盖
  key ask <卡片> [字段…] [--why 用途] [--replace] [--file]   弹窗让用户填密钥
  key new <卡片id> <类型> <名称> 新建卡片，类型：服务器 机器配置 环境配置 数据库 云账号 Webhook 网页账号
  key scan <目录或文件…>         找明文密钥，只报位置和类型
  key import <计划.json> [--apply]   把旧笔记里的明文加密存好，比对一致后，笔记里换成引用
  key init [目录]                第一次使用：生成本机钥匙，保存恢复钥匙。卡片和密文默认放 ~/AI-KeyBox
  key restore [目录]             换电脑时用恢复钥匙重新启用

给 AI：需要连接信息先 key find；缺密钥就 key ask，不要让用户把密钥发到聊天里。
find 和 show 可加 --json。
"""
import base64, datetime, hashlib, json, os, re, shlex, shutil, subprocess, sys, tempfile, threading
from pathlib import Path

HOME = Path.home()
KEYS = HOME / ".config/knokey"
BOX = Path((KEYS / "box").read_text(encoding="utf8").strip()) if (KEYS / "box").exists() else HOME / ("Knokey" if (HOME / "Knokey/密文").exists() else "AI-KeyBox")  # 卡片和密文的目录
TOOLS = Path(__file__).resolve().parent
TITLE = "AI KeyBox 钥匙管家"
LEVELS = {"自动": "auto", "问我": "ask", "禁止": "ask"}
ID = re.compile(r"[a-z0-9][a-z0-9-]{0,60}")
VAR = re.compile(r"[A-Z][A-Z0-9_]+")
HIDE = "[已遮盖]"


class Stop(Exception):
    """给用户看的错误。"""


# ---------- 明文密钥的特征，scan 和输出遮盖共用 ----------
PATTERNS = [
    ("DigitalOcean 令牌", r"\bdo[opr]_v1_([0-9a-f]{64})\b"),
    ("私钥", r"-----BEGIN [A-Z ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----)?"),
    ("GitHub 令牌", r"\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{20,}"),
    ("sk- 类 API 密钥", r"\bsk-[A-Za-z0-9_\-]{20,}"),
    ("阿里云 AccessKey ID", r"\bLTAI[A-Za-z0-9]{12,}"),
    ("AWS AccessKey ID", r"\bAKIA[A-Z0-9]{16}\b"),
    ("飞书 Webhook", r"open\.feishu\.cn/open-apis/bot/v2/hook/[0-9a-f\-]{20,}"),
    ("age 私钥", r"AGE-SECRET-KEY-(?:PQ-)?1[A-Z0-9]{20,}"),
    ("带密码的连接串", r"\b[a-z][a-z0-9+]{2,20}://[^\s:/@]*:(?P<v>[^\s@/]{3,})@"),
    ("疑似密码", r"(?i)(?:密码|口令|password|passwd|pwd)[`*\s\"']{0,4}(?:[:：=|]|为|是)[`*\s|\"']{0,4}(?P<v>[A-Za-z0-9!@#$%^&*()_+\-=.]{6,})"),
    ("疑似密钥", r"(?i)(?:secret|api[_-]?key|token|access[_-]?key|appsecret|密钥|令牌)[`*\s\"']{0,4}[:：=|][`*\s\"'|]{0,4}(?P<v>[A-Za-z0-9_\-./+=]{16,})"),
]
PATTERNS = [(n, re.compile(p)) for n, p in PATTERNS]
PLACEHOLDER = re.compile(r"(?i)example|your|xxx|process\.env|os\.environ|\*\*|<|\$\{?[A-Z_]|REDACTED|changeme|placeholder")


def matches(text):
    for name, pat in PATTERNS:
        for m in pat.finditer(text):
            v = m.groupdict().get("v")
            if v is not None and (not re.search(r"\d", v) or PLACEHOLDER.search(v)):
                continue
            yield name, m, ("v" if v is not None else 0)


def mask(text):
    """把看起来像密钥的内容遮掉。防误泄露用，挡不住故意转码。"""
    spans = []
    for a, b in sorted(m.span(g) for _, m, g in matches(text)):
        if spans and a <= spans[-1][1]:
            spans[-1][1] = max(b, spans[-1][1])
        else:
            spans.append([a, b])
    for a, b in reversed(spans):
        text = text[:a] + HIDE + text[b:]
    return text


# ---------- 弹窗 ----------
def osa(script):
    r = subprocess.run(["/usr/bin/osascript", "-"], input=script, capture_output=True, text=True)
    return r.stdout.rstrip("\n") if r.returncode == 0 else None


def q(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def dlg_confirm(text):
    r = osa('activate\ndisplay dialog %s with title %s buttons {"拒绝", "放行这一次"} cancel button "拒绝" '
            'with icon caution giving up after 300' % (q(text), q(TITLE)))
    if r and "gave up:true" in r:
        return None  # 没人点
    return bool(r) and "放行这一次" in r


def dlg_secret(text):
    return osa('activate\nset r to display dialog %s with title %s default answer "" with hidden answer '
               'buttons {"取消", "保存"} default button "保存" cancel button "取消" giving up after 600\n'
               'if gave up of r then error number -128\nreturn text returned of r' % (q(text), q(TITLE)))


def dlg_file(text):
    p = osa("activate\nreturn POSIX path of (choose file with prompt %s)" % q(text))
    return Path(p).read_text() if p else None


def dlg_show(text, value):
    return osa('activate\ndisplay dialog %s with title %s default answer %s buttons {"取消", "我已存好"} '
               'cancel button "取消"' % (q(text), q(TITLE), q(value))) is not None


# ---------- 卡片 ----------
def read_card(cid):
    if not ID.fullmatch(cid):
        raise Stop("卡片 id 只能用小写字母、数字和连字符：%s" % cid)
    p = BOX / "卡片" / (cid + ".md")
    if not p.exists():
        near = [c["id"] for c in all_cards() if cid.split("-")[0] in c["id"]]
        raise Stop("没有这张卡片：%s%s" % (cid, "。相近的有：" + "、".join(near) if near else "。用 key find 查一下"))
    return parse(p)


def parse(p):
    m = re.match(r"---\n(.*?)\n---\n?(.*)", p.read_text(encoding="utf8"), re.S)
    if not m:
        raise Stop("卡片格式不对，开头要有 --- 属性区：%s" % p)
    f = {}
    for line in m.group(1).splitlines():
        if line.strip() and not line.lstrip().startswith("#"):
            k, sep, v = line.partition(":")
            if not sep:
                raise Stop("卡片 %s 有一行看不懂：%s" % (p.name, mask(line)))
            f[k.strip()] = v.strip()
    f["id"] = p.stem
    return {"id": p.stem, "f": f, "body": m.group(2).strip(), "path": p}


def all_cards():
    return [parse(p) for p in sorted((BOX / "卡片").glob("*.md"))]


def secret_names(c):
    return [k for k, v in c["f"].items() if VAR.fullmatch(k) and v == "secret"]


def plain_vars(c):
    return {k: v for k, v in c["f"].items() if VAR.fullmatch(k) and v != "secret"}


# ---------- 密文 ----------
def store(cid):
    return BOX / "密文" / (cid + ".toml")


ROW = re.compile(r'^([A-Z][A-Z0-9_]+) = \{ provider = "(auto|ask)", value = "([^"]+)", json_path = "\1", '
                 r'description = "([^"]*)"(, as_file = true)? \}$', re.M)


def stored(cid):
    p = store(cid)
    return {m[1]: {"level": m[2], "value": m[3], "date": m[4]} for m in ROW.finditer(p.read_text())} if p.exists() else {}


def write_private(p, text):
    fd, tmp = tempfile.mkstemp(dir=str(p.parent))
    with os.fdopen(fd, "w", encoding="utf8") as h:
        h.write(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, str(p))


def write_store(cid, rows):
    lines = ['import = ["./providers.toml"]', "", "[secrets]"]
    for k, r in sorted(rows.items()):
        lines.append('%s = { provider = "%s", value = "%s", json_path = "%s", description = "%s"%s }' % (
            k, r["level"], r["value"], k, r["date"], ", as_file = true" if k == "SSH_PRIVATE_KEY" else ""))
    write_private(store(cid), "\n".join(lines) + "\n")


def fnox_env(**extra):
    e = {k: v for k, v in os.environ.items() if not k.startswith("FNOX_")}
    e["PATH"] = "%s/.local/bin:%s:/opt/homebrew/bin" % (HOME, e.get("PATH", "/usr/bin:/bin"))
    e.update(FNOX_CONFIG_DIR=str(KEYS / "no-global"), FNOX_DAEMON="off", FNOX_AUDIT="off", **extra)
    return e


def encrypt(level, data, extra=None):
    """一次填的几个密钥加密成一份，使用时只需确认一次。extra 是导入时当场核对用的一次性公钥。"""
    with tempfile.TemporaryDirectory(dir=str(BOX / "密文")) as d:
        t = Path(d) / "new.toml"
        t.write_text('import = ["../providers.toml"]\n' if not extra else
                     '[providers.%s]\ntype = "age"\nrecipients = %s\n' % (level, json.dumps(recipients(level) + [extra])))
        r = subprocess.run(["fnox", "-c", str(t), "set", "BUNDLE", "-p", level], input=json.dumps(data),
                           capture_output=True, text=True, env=fnox_env())
        m = re.search(r'value = "([^"]+)"', t.read_text())
        if r.returncode or not m:
            raise Stop("加密失败：" + mask(r.stderr.strip()[-300:]))
        return m.group(1)


def encrypt_checked(level, data):
    """加密后马上解开比对。用一把只在内存里、用完就丢的钥匙，免得每张卡都要用户输登录密码。"""
    once = bech32("age-secret-key-", os.urandom(32)).upper()
    value = encrypt(level, data, public_of(once))
    if decrypt_with(once, level, value) != data:
        raise Stop("加密后解开的内容和原文不一致，已停止。")
    # 再确认这份密文认得本机的钥匙：头部要有本机公钥的标记
    pub = next(r for r in recipients(level) if r.startswith("age1se1"))
    tag = base64.b64encode(hashlib.sha256(unbech32(pub)[1]).digest()[:4]).decode().rstrip("=")
    head = base64.b64decode(value + "=" * (-len(value) % 4)).split(b"\n---")[0].decode("latin1")
    if "-> piv-p256 %s " % tag not in head or head.count("-> X25519 ") != 2:
        raise Stop("密文里缺少本机钥匙或恢复钥匙，已停止。")
    return value


def decrypt_with(identity, level, value):
    with tempfile.TemporaryDirectory(dir=str(BOX / "密文")) as d:
        t = Path(d) / "one.toml"
        t.write_text('[providers.%s]\ntype = "age"\nrecipients = %s\n[secrets]\nBUNDLE = { provider = "%s", value = "%s" }\n'
                     % (level, json.dumps(recipients(level)), level, value))
        r = subprocess.run(["fnox", "-c", str(t), "get", "BUNDLE"], capture_output=True, text=True,
                           env=fnox_env(FNOX_AGE_KEY=identity))
        return json.loads(r.stdout) if r.returncode == 0 else None


# ---------- 钥匙 ----------
def x25519(k, u=9):
    """RFC 7748。只用来算恢复钥匙的公钥。"""
    p, k = 2 ** 255 - 19, bytearray(k)
    k[0] &= 248; k[31] = k[31] & 127 | 64
    k = int.from_bytes(k, "little")
    x2, z2, x3, z3, swap = 1, 0, u, 1, 0
    for t in range(254, -1, -1):
        b = k >> t & 1
        if swap ^ b:
            x2, x3, z2, z3 = x3, x2, z3, z2
        swap = b
        a, b2 = x2 + z2, x2 - z2
        aa, bb = a * a % p, b2 * b2 % p
        e, da, cb = aa - bb, (x3 - z3) * a % p, (x3 + z3) * b2 % p
        x3, z3 = (da + cb) ** 2 % p, u * (da - cb) ** 2 % p
        x2, z2 = aa * bb % p, e * (aa + 121665 * e) % p
    if swap:
        x2, z2 = x3, z3
    return (x2 * pow(z2, p - 2, p) % p).to_bytes(32, "little")


B32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def polymod(vals):
    c = 1
    for v in vals:
        b = c >> 25
        c = (c & 0x1ffffff) << 5 ^ v
        for i, g in enumerate((0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)):
            c ^= g if b >> i & 1 else 0
    return c


def regroup(data, a, b, pad):
    acc = bits = 0
    out = []
    for v in data:
        acc, bits = acc << a | v, bits + a
        while bits >= b:
            bits -= b
            out.append(acc >> bits & (1 << b) - 1)
    if pad and bits:
        out.append(acc << b - bits & (1 << b) - 1)
    return out


def bech32(hrp, data):
    d = regroup(data, 8, 5, True)
    h = [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp]
    chk = polymod(h + d + [0] * 6) ^ 1
    return hrp + "1" + "".join(B32[v] for v in d + [chk >> 5 * (5 - i) & 31 for i in range(6)])


def unbech32(s):
    hrp, _, rest = s.strip().lower().rpartition("1")
    if not hrp or any(c not in B32 for c in rest):
        return None, b""
    d = [B32.index(c) for c in rest]
    if polymod([ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp] + d) != 1:
        return None, b""
    return hrp, bytes(regroup(d[:-6], 5, 8, False))


def public_of(identity):
    hrp, raw = unbech32(identity)
    return bech32("age", x25519(raw)) if hrp == "age-secret-key-" and len(raw) == 32 else None


def local_key(level):
    p = KEYS / (level + ".txt")
    if not p.exists():
        KEYS.mkdir(parents=True, exist_ok=True, mode=0o700)
        policy = {"auto": "none", "ask": "any-biometry-or-passcode"}[level]
        r = subprocess.run(["age-plugin-se", "keygen", "--access-control=" + policy, "-o", str(p)],
                           capture_output=True, text=True, env=fnox_env())
        if r.returncode:
            raise Stop("生成本机钥匙失败：" + r.stderr.strip())
        os.chmod(str(p), 0o600)
    return re.search(r"public key: (\S+)", p.read_text()).group(1)


def recipients(level):
    p = BOX / "密文/providers.toml"
    m = p.exists() and re.search(r"\[providers\.%s\][^\[]*recipients = (\[[^\]]*\])" % level, p.read_text())
    return json.loads(m.group(1)) if m else []


def write_providers(rec):
    t = 'env = "exec"\nredact_exec = true\nif_missing = "error"\n'
    for level in ("auto", "ask"):
        t += '\n[providers.%s]\ntype = "age"\nrecipients = %s\nkey_file = "%s"\n' % (
            level, json.dumps(rec[level]), str(KEYS / (level + ".txt")).replace(str(HOME) + "/", "~/"))
    write_private(BOX / "密文/providers.toml", t)


def make_dirs():
    for d in ("卡片", "密文"):
        (BOX / d).mkdir(parents=True, exist_ok=True)
    os.chmod(str(BOX), 0o700)
    g = BOX / ".gitignore"
    if not g.exists():
        g.write_text("使用记录.log\n密文/tmp*\n.DS_Store\n")


def choose_box(args):
    """init 和 restore 可以指定目录，记在 ~/.config/knokey/box，桌面软件也读它。"""
    global BOX
    if args:
        BOX = Path(args[0]).expanduser().resolve()
        KEYS.mkdir(parents=True, exist_ok=True, mode=0o700)
        write_private(KEYS / "box", "%s\n" % BOX)
    make_dirs()


def cmd_init(args):
    if recipients("ask"):
        print("已经初始化过，目录是 %s。换电脑请用 key restore。" % BOX)
        return 0
    choose_box(args)
    if recipients("ask"):
        raise Stop("这个目录里已经有密文，请用 key restore。")
    local = {lv: local_key(lv) for lv in ("auto", "ask")}
    identity = bech32("age-secret-key-", os.urandom(32)).upper()
    if not dlg_show("这是恢复钥匙。这台 Mac 坏了，只能靠它找回全部密钥。\n\n请全选复制，存进「密码」App，或者抄在纸上。"
                    "它不会保存在这台电脑的文件里，也不会再显示第二次。\n\n不要发到聊天里。", identity):
        raise Stop("已取消，什么都没有保存。")
    again = dlg_secret("为了确认真的存好了，请从你存的地方把恢复钥匙复制回来，粘贴在这里。")
    if (again or "").strip().upper() != identity:
        raise Stop("粘贴的内容和恢复钥匙不一致，没有启用。请重新运行 key init，会换一把新的。")
    write_providers({lv: [local[lv], public_of(identity)] for lv in local})
    for lv in local:  # 当场演练：只用恢复钥匙能不能解开
        if decrypt_with(again.strip().upper(), lv, encrypt(lv, {"T": "ok"})) != {"T": "ok"}:
            (BOX / "密文/providers.toml").unlink()
            raise Stop("恢复演练没有通过，没有启用。")
    log("init", "", "恢复演练通过")
    print("初始化完成，恢复钥匙已演练通过。下一步：key ask <卡片>")
    return 0


def cmd_restore(args):
    choose_box(args)
    if not recipients("ask"):
        raise Stop("%s 里没有密文。先把原来的整个目录拷过来，或者用 key init 从头开始。" % BOX)
    identity = (dlg_secret("粘贴恢复钥匙（AGE-SECRET-KEY- 开头）。") or "").strip().upper()
    if public_of(identity) not in recipients("ask"):
        raise Stop("恢复钥匙不对，或者不是这一套密文的。没有改动任何东西。")
    old, plain = {p.stem: stored(p.stem) for p in (BOX / "密文").glob("*.toml") if p.stem != "providers"}, {}
    for cid, rows in old.items():
        for r in rows.values():
            if r["value"] not in plain:
                plain[r["value"]] = decrypt_with(identity, r["level"], r["value"])
                if plain[r["value"]] is None:
                    raise Stop("%s 解不开，没有改动任何东西。" % cid)
    rec = {}
    for lv in ("auto", "ask"):
        me = local_key(lv)
        rec[lv] = recipients(lv) + ([me] if me not in recipients(lv) else [])
    write_providers(rec)
    for cid, rows in old.items():
        new = {}
        for r in rows.values():
            if r["value"] not in new:
                new[r["value"]] = encrypt(r["level"], plain[r["value"]])
            r["value"] = new[r["value"]]
        write_store(cid, rows)
    log("restore", "", "%d 张卡片" % len(old))
    print("已在这台电脑启用，%d 张卡片的密钥可以使用。" % len(old))
    return 0


# ---------- 使用 ----------
def caller():
    pid = os.getppid()
    for _ in range(12):
        r = subprocess.run(["/bin/ps", "-o", "ppid=,comm=", "-p", str(pid)], capture_output=True, text=True).stdout.split(None, 1)
        if len(r) < 2:
            break
        for word, name in (("ai-keybox.app", "管理软件"), ("knokey.app", "管理软件"), ("claude", "Claude"), ("codex", "Codex"), ("cursor", "Cursor")):
            if word in r[1].lower():
                return name
        pid = int(r[0])
        if pid <= 1:
            break
    return "终端"


def log(action, cid, detail):
    p = BOX / "使用记录.log"
    line = json.dumps({"时间": datetime.datetime.now().isoformat(timespec="seconds"), "谁": caller(), "动作": action,
                       "卡片": cid, "详情": mask(detail)[:500]}, ensure_ascii=False)
    with open(str(p), "a", encoding="utf8") as h:
        h.write(line + "\n")
    os.chmod(str(p), 0o600)


def expand(ids, seen=None):
    """卡片可以用「引用: a, b」共用别的卡片，密钥只存一份。"""
    seen = seen if seen is not None else {}
    for cid in ids:
        if cid not in seen:
            c = seen[cid] = read_card(cid)
            expand([x.strip() for x in re.split(r"[,，、]", c["f"].get("引用", "")) if x.strip()], seen)
    return list(seen.values())


def level_of(c):
    v = c["f"].get("权限", "问我")
    if v not in ("自动", "问我", "禁止"):
        raise Stop("卡片 %s 的权限只能写 自动、问我、禁止，现在是：%s" % (c["id"], v))
    return v


def approve(cards, target, command):
    """禁止的直接拒绝；写着问我、或密文按问我加密的，都要用户放行。"""
    need = False
    for c in cards:
        if level_of(c) == "禁止":
            raise Stop("「%s」设为禁止，AI 和命令都不能用，请用户自己处理。" % c["f"].get("名称", c["id"]))
        have = stored(c["id"])
        miss = [n for n in secret_names(c) if n not in have]
        if miss:
            raise Stop("「%s」还缺：%s。运行 key ask %s，让用户在弹窗里填。" % (c["f"].get("名称", c["id"]), "、".join(miss), c["id"]))
        need |= level_of(c) == "问我" or any(have[n]["level"] == "ask" for n in secret_names(c))
    if need:
        short = command if len(command) <= 400 else command[:400] + "…\n（命令太长，共 %d 字，只显示前 400 字）" % len(command)
        system = any(stored(c["id"])[n]["level"] == "ask" for c in cards for n in secret_names(c))
        text = "%s 想使用：%s\n目标：%s\n\n要执行：\n%s%s" % (
            caller(), "、".join(c["f"].get("名称", c["id"]) for c in cards), target, short,
            "\n\n放行后，系统还会要你输登录密码。" if system else "")
        ok = dlg_confirm(text)
        if not ok:
            log("没人点" if ok is None else "被拒绝", ",".join(c["id"] for c in cards), command)
            raise Stop("窗口等了 5 分钟没人点，已取消。用户可能不在电脑前，先问用户再试。" if ok is None else
                       "用户点了拒绝。不要重复请求，先问用户。")


def pump(src, dst):
    in_key = False
    for line in iter(src.readline, b""):
        s = line.decode("utf8", "surrogateescape")
        if in_key:  # 私钥有很多行，从 BEGIN 到 END 都不输出
            in_key = "-----END" not in s
            continue
        in_key = bool(re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", s)) and "-----END" not in s
        dst.write(mask(s).encode("utf8", "surrogateescape"))
        dst.flush()


def launch(cards, argv, env, interactive=False):
    for c in reversed([c for c in cards if secret_names(c)]):
        only = [x for n in secret_names(c) for x in ("--only", n)]
        argv = ["fnox", "-c", str(store(c["id"])), "--non-interactive", "exec"] + only + ["--"] + argv
    try:
        if interactive:
            return subprocess.call(argv, env=env)
        p = subprocess.Popen(argv, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except FileNotFoundError:
        raise Stop("找不到命令：%s" % argv[0])
    ts = [threading.Thread(target=pump, args=a) for a in ((p.stdout, sys.stdout.buffer), (p.stderr, sys.stderr.buffer))]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    return p.wait()


def split_command(args):
    return (args[:args.index("--")], args[args.index("--") + 1:]) if "--" in args else (args, [])


def cmd_run(args):
    ids, command = split_command(args)
    if not ids or not command:
        raise Stop("用法：key run <卡片…> -- <命令>")
    cards = expand(ids)
    approve(cards, "这台电脑上的命令", shlex.join(command))
    env = fnox_env()
    for c in reversed(cards):
        env.update(plain_vars(c))
    log("run", ",".join(c["id"] for c in cards), shlex.join(command))
    return launch(cards, command, env)


def field(c, name, pattern, default=None):
    v = c["f"].get(name, "") or default
    if v is None:
        raise Stop("卡片 %s 缺少 %s" % (c["id"], name))
    if not re.fullmatch(pattern, v):
        raise Stop("卡片 %s 的 %s 写得不对：%s" % (c["id"], name, v))
    return v


def cmd_connect(args):
    ids, command = split_command(args)
    if len(ids) != 1:
        raise Stop("用法：key connect <卡片> [-- 命令]")
    c = read_card(ids[0])
    if c["f"].get("私钥文件") and "SSH_PRIVATE_KEY" not in secret_names(c):  # 有本机私钥就用私钥，卡里的密码只作备用，不解开
        c = dict(c, f={k: v for k, v in c["f"].items() if k not in secret_names(c)})
    kind, have = c["f"].get("类型", ""), secret_names(c)
    env, interactive = fnox_env(), not command and sys.stdin.isatty() and sys.stdout.isatty()
    if not command and not interactive:
        raise Stop("这里不是交互终端，请带上要执行的命令：key connect %s -- <命令>" % c["id"])
    host = field(c, "host", r"[A-Za-z0-9][A-Za-z0-9.:-]*")
    user = field(c, "user", r"[A-Za-z0-9_][A-Za-z0-9_.@-]*", None if kind == "服务器" else "default")
    if kind == "服务器":
        port = field(c, "port", r"\d{1,5}", "22")
        argv = ["ssh", "-p", port, "-o", "ConnectTimeout=15"]
        if "SSH_PRIVATE_KEY" in have:
            argv = ["/bin/sh", "-c", 'exec "$@" -i "$SSH_PRIVATE_KEY" -o IdentitiesOnly=yes "$KNOKEY_AT" ${KNOKEY_CMD:+"$KNOKEY_CMD"}', "sh"] + argv
            env.update(KNOKEY_AT="%s@%s" % (user, host), KNOKEY_CMD=" ".join(command))
        else:
            if "SSH_PASSWORD" in have:
                env.update(SSH_ASKPASS=str(TOOLS / "askpass.sh"), SSH_ASKPASS_REQUIRE="force")
                argv += ["-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "NumberOfPasswordPrompts=1"]
            else:
                if c["f"].get("私钥文件"):
                    argv += ["-i", os.path.expanduser(c["f"]["私钥文件"])]
                if not interactive:
                    argv += ["-o", "BatchMode=yes"]
            argv += ["%s@%s" % (user, host)] + ([" ".join(command)] if command else [])
        target = "%s@%s:%s" % (user, host, port)
    elif kind == "数据库":
        engine = field(c, "引擎", "postgres|mysql|redis")
        port = field(c, "port", r"\d{1,5}", {"postgres": "5432", "mysql": "3306", "redis": "6379"}[engine])
        db, sql = c["f"].get("数据库", ""), " ".join(command)
        var, argv = {
            "postgres": ("PGPASSWORD", ["psql", "-h", host, "-p", port, "-U", user] + (["-d", db] if db else []) + (["-c", sql] if sql else [])),
            "mysql": ("MYSQL_PWD", ["mysql", "-h", host, "-P", port, "-u", user] + (["-D", db] if db else []) + (["-e", sql] if sql else [])),
            "redis": ("REDISCLI_AUTH", ["redis-cli", "-h", host, "-p", port] + command)}[engine]
        if not shutil.which(argv[0], path=env["PATH"]):
            raise Stop("这台电脑没有装 %s，连不了数据库。" % argv[0])
        if "DB_PASSWORD" in have:
            argv = ["/bin/sh", "-c", 'export %s="$DB_PASSWORD"; exec "$@"' % var, "sh"] + argv
        target = "%s %s@%s:%s/%s" % (engine, user, host, port, db)
    else:
        raise Stop("「%s」是%s，不能直接连接。用 key show 看说明，或 key run 执行命令。" % (c["f"].get("名称", c["id"]), kind or "未知类型"))
    shown = " ".join(command) or "打开交互会话"
    approve([c], target, shown)
    log("connect", c["id"], shown)
    return launch([c], argv, env, interactive)


# ---------- 查看和维护 ----------
def brief(c):
    f = c["f"]
    where = "%s%s" % (f["user"] + "@" if f.get("user") else "", f["host"]) if f.get("host") else ""
    miss = [n for n in secret_names(c) if n not in stored(c["id"])]
    return {"id": c["id"], "名称": f.get("名称", ""), "类型": f.get("类型", ""), "环境": f.get("环境", ""), "权限": level_of(c),
            "地址": where, "缺密钥": miss}


def cmd_find(args):
    words = [a.lower() for a in args if a != "--json"]
    hits = [brief(c) for c in all_cards() if all(w in (c["path"].read_text(encoding="utf8")).lower() for w in words)]
    if "--json" in args:
        print(json.dumps(hits, ensure_ascii=False))
        return 0
    for h in hits:
        tags = "·".join(x for x in (h["类型"], h["环境"], h["权限"]) if x)
        print(mask("%-22s %s（%s）%s%s" % (h["id"], h["名称"], tags, " " + h["地址"] if h["地址"] else "",
                                        "  缺密钥：" + "、".join(h["缺密钥"]) if h["缺密钥"] else "")))
    if not hits:
        print("没有找到。key find 不带词可以列出全部卡片。")
    return 0 if hits else 1


def cmd_show(args):
    ids = [a for a in args if a != "--json"]
    if len(ids) != 1:
        raise Stop("用法：key show <卡片>")
    c = read_card(ids[0])
    have, out = stored(c["id"]), {}
    for k, v in c["f"].items():
        if VAR.fullmatch(k) and v == "secret":
            v = "已存，内容不可读（%s 更新，%s）" % (have[k]["date"], {"auto": "自动", "ask": "每次要登录密码"}[have[k]["level"]]) if k in have \
                else "未存，用 key ask %s %s 让用户填" % (c["id"], k)
        out[k] = mask("%s: %s" % (k, v))[len(k) + 2:]
    body = mask(c["body"])
    if "--json" in args:
        print(json.dumps({"字段": out, "说明": body}, ensure_ascii=False))
    else:
        print("\n".join("%s: %s" % kv for kv in out.items()) + ("\n\n" + body if body else ""))
    if any(True for _ in matches(c["path"].read_text(encoding="utf8"))):
        print("提醒：这张卡片里有疑似明文密钥，已遮盖。请移到密文里：key ask %s" % c["id"], file=sys.stderr)
    return 0


def save_secrets(c, new, check=False):
    lv, have = LEVELS[level_of(c)], stored(c["id"])
    cipher, today = (encrypt_checked if check else encrypt)(lv, new), datetime.date.today().isoformat()
    have.update({n: {"level": lv, "value": cipher, "date": today} for n in new})
    write_store(c["id"], have)
    fields = list(c["f"].items())
    missing = [(n, "secret") for n in new if n not in secret_names(c)]
    if missing:
        write_card(c["path"], fields + missing, c["body"])


def write_card(path, fields, body):
    write_private(path, "---\n%s\n---\n\n%s\n" % ("\n".join("%s: %s" % (k, v) for k, v in fields if k != "id"), body.strip()))


def cmd_ask(args):
    why, rest, it = "", [], iter(args)
    for a in it:
        if a == "--why":
            why = next(it, "")
        else:
            rest.append(a)
    flags, rest = {a for a in rest if a.startswith("--")}, [a for a in rest if not a.startswith("--")]
    if not rest or flags - {"--replace", "--file"}:
        raise Stop("用法：key ask <卡片> [字段…] [--why 用途] [--replace] [--file]")
    c, names = read_card(rest[0]), rest[1:]
    if not recipients("ask"):
        raise Stop("还没有初始化。请用户先运行 key init，保存恢复钥匙。")
    lv = level_of(c)
    if lv == "禁止":
        raise Stop("「%s」设为禁止，不能存密钥。" % c["f"].get("名称", c["id"]))
    bad = [n for n in names if not VAR.fullmatch(n)]
    if bad:
        raise Stop("字段名要用大写字母、数字和下划线：%s" % "、".join(bad))
    plain = [n for n in names if n in plain_vars(c)]
    if plain:
        raise Stop("这些字段在卡片里是普通配置，不是密钥：%s" % "、".join(plain))
    have = stored(c["id"])
    names = names or [n for n in secret_names(c) if n not in have or "--replace" in flags]
    exist = [n for n in names if n in have and "--replace" not in flags]
    if exist:
        raise Stop("已经存过：%s。要换新值请加 --replace。" % "、".join(exist))
    if not names:
        print("「%s」的密钥都已存好。" % c["f"].get("名称", c["id"]))
        return 0
    new = {}
    for i, n in enumerate(names):
        text = "%s 请你填写「%s」的 %s（%d/%d）\n%s\n填完会加密保存，AI 看不到内容。%s" % (
            caller(), c["f"].get("名称", c["id"]), n, i + 1, len(names), "对方说的用途：%s\n" % why if why else "",
            "\n\n这会覆盖原来的值。" if n in have else "")
        v = dlg_file(text) if "--file" in flags or n == "SSH_PRIVATE_KEY" else dlg_secret(text)
        if v is None or not v.strip():
            log("没有填", c["id"], n)
            raise Stop("用户没有填 %s，什么都没有保存。" % n)
        new[n] = v if "\n" in v.strip() else v.strip()
    save_secrets(c, new)
    log("ask", c["id"], "已存 " + "、".join(new))
    print("已存：%s（权限：%s）" % ("、".join(new), lv))
    return 0


# ---------- 从旧笔记导入 ----------
def section(text, title):
    """返回小节的起止位置，到下一个同级或更高级的标题为止。title 为空就是全文。"""
    if not title:
        return 0, len(text)
    hits = [m for m in re.finditer(r"(?m)^(#{1,6}) +(.+?) *$", text) if m[2] == title]
    if len(hits) != 1:
        raise Stop("小节「%s」找到 %d 处，应该正好 1 处。" % (title, len(hits)))
    end = re.compile(r"(?m)^#{1,%d} " % len(hits[0][1])).search(text, hits[0].end())
    return hits[0].start(), end.start() if end else len(text)


def locate(text, item):
    """找到要搬走的值。返回：值，值的起止，要替换的起止。报错时不带出值。"""
    a, b = section(text, item.get("小节", ""))
    name = item.get("字段")
    where = "%s / %s / %s" % (item["笔记"], item.get("小节") or "全文", name or "正则")
    if name:
        n = re.escape(name)
        rx = r"(?m)^[ \t]*(?:[-*] +)?\**%s\** *[:：]\**[ \t]*(\S.*?)[ \t]*$|^[ \t]*\| *%s *\|[ \t]*([^|\n]*?)[ \t]*\|" % (n, n)
    else:
        rx = item["正则"]
    hits = [m for m in re.compile(rx).finditer(text) if a <= m.start() and m.end() <= b]
    if len(hits) != 1:
        raise Stop("%s：找到 %d 处，应该正好 1 处。" % (where, len(hits)))
    m = hits[0]
    g = 1 if m.group(1) is not None else 2
    s, t = m.span(g)
    cut = m.span(0) if item.get("改成") else (s, t)
    if t - s > 2 and text[s] == text[t - 1] == "`":
        s, t = s + 1, t - 1
    value = text[s:t]
    if len(value) < 4 or re.search(r"[\s`\u4e00-\u9fff]", value):
        raise Stop("%s：这里不像一个密钥（可能已经搬走，或后面带了说明），请人工看一下。" % where)
    return value, (s, t), cut


def cmd_import(args):
    """计划文件只写位置，不写密钥。不加 --apply 只检查位置。"""
    paths = [a for a in args if a != "--apply"]
    if len(paths) != 1:
        raise Stop("用法：key import <计划.json> [--apply]")
    root, plan = BOX.parent, json.loads(Path(paths[0]).read_text(encoding="utf8"))
    notes, jobs = {}, []
    for it in plan:
        if it["笔记"] not in notes:
            notes[it["笔记"]] = (root / it["笔记"]).read_bytes()
        value, at, cut = locate(notes[it["笔记"]].decode("utf8"), it)
        read_card(it["卡片"])
        if not VAR.fullmatch(it["变量"]):
            raise Stop("变量名不对：%s" % it["变量"])
        jobs.append(dict(it, 值=value, at=at, cut=cut))
    for p in notes:  # 位置不能重叠
        spans = sorted(j["cut"] for j in jobs if j["笔记"] == p)
        if any(x[1] > y[0] for x, y in zip(spans, spans[1:])):
            raise Stop("%s：有两条计划指向同一个位置。" % p)
    if "--apply" not in args:
        for j in jobs:
            print("找到  %s / %s  ->  %s.%s" % (j["笔记"], j.get("小节") or "全文", j["卡片"], j["变量"]))
        print("共 %d 处。没有改动任何东西，加 --apply 才执行。" % len(jobs))
        return 0
    # 1. 写着「比对」的，先和已存的比；不同就按「否则」存到另一张卡
    old = {}
    for cid in sorted({j["卡片"] for j in jobs if j.get("比对")}):
        c, have = read_card(cid), stored(cid)
        if any(r["level"] == "ask" for r in have.values()) and not dlg_confirm(
                "要核对旧笔记里的密钥和「%s」已存的是不是同一把。\n\n放行后，系统会要你输登录密码。核对结果只显示一样或不一样。" % c["f"].get("名称", cid)):
            raise Stop("没有放行，已停止。笔记没有改动。")
        old[cid] = {}
        for value, lv in {r["value"]: r["level"] for r in have.values()}.items():
            old[cid].update(decrypt_local(lv, value))
        log("核对", cid, "和旧笔记比对")
    for key_ in {(j["笔记"], j.get("小节", ""), j["卡片"]) for j in jobs if j.get("比对")}:
        group = [j for j in jobs if j.get("比对") and (j["笔记"], j.get("小节", ""), j["卡片"]) == key_]
        same = all(old[j["卡片"]].get(j["变量"]) == j["值"] for j in group)  # ID 和密钥是一对，要一起比
        print("%s / %s：和 %s 已存的%s" % (key_[0], key_[1] or "全文", key_[2], "一样" if same else "不一样"))
        for j in group:
            if same:
                j["done"] = True
            elif not j.get("否则"):
                raise Stop("和已存的不一样，又没写「否则」存到哪里，已停止。笔记没有改动。")
            else:
                j["卡片"] = j["否则"]
    # 2. 加密，并当场解开比对
    todo = {}
    for j in jobs:
        if not j.get("done") and todo.setdefault(j["卡片"], {}).setdefault(j["变量"], j["值"]) != j["值"]:
            raise Stop("%s.%s 在不同笔记里的值不一样，已停止。笔记没有改动。" % (j["卡片"], j["变量"]))
    for cid, new in todo.items():
        if set(new) & set(stored(cid)):
            raise Stop("%s 已经有 %s，不覆盖，已停止。笔记没有改动。" % (cid, "、".join(set(new) & set(stored(cid)))))
    for cid, new in todo.items():
        save_secrets(read_card(cid), new, check=True)
        log("导入", cid, "已存 " + "、".join(new))
        print("已加密并比对一致：%s（%s）" % (cid, "、".join(new)))
    # 3. 改笔记：换回去必须和原文逐字节一致，才写入
    for p, raw in notes.items():
        text, out, back, pos = raw.decode("utf8"), "", "", 0
        for j in sorted((j for j in jobs if j["笔记"] == p), key=lambda j: j["cut"]):
            (s, t), (a, b) = j["at"], j["cut"]
            out += text[pos:a] + (j.get("改成") or ("见 key show %s" if j.get("纯文本") else "见 `key show %s`") % j["卡片"])
            back += text[pos:a] + text[a:s] + j["值"] + text[t:b]
            pos = b
        out, back = out + text[pos:], back + text[pos:]
        f = root / p
        if back.encode("utf8") != raw or f.read_bytes() != raw:
            raise Stop("%s：核对没通过，或刚被别处改过，没有写入。密钥已经存好，请人工处理这篇。" % p)
        mode = f.stat().st_mode & 0o777
        write_private(f, out)
        os.chmod(str(f), mode)
        print("已改笔记：%s（%d 处）" % (p, sum(j["笔记"] == p for j in jobs)))
    # 4. 看别处还有没有同样的明文
    left, short = [], sum(len(j["值"]) < 8 for j in jobs)
    values = {j["值"].encode("utf8"): "%s.%s" % (j["卡片"], j["变量"]) for j in jobs if len(j["值"]) >= 8}
    where = [root]
    if root == HOME:  # AI KeyBox 直接放在用户目录下时，只搜笔记所在的文件夹，不扫整个用户目录
        where = [BOX] + sorted({root / p if (root / p).parent == HOME else (root / p).parent for p in notes})
    for f in dict.fromkeys(f for w in where for f in scan_files([str(w)])):
        if not Path(f).is_file() or Path(f).stat().st_size > 20_000_000:
            continue
        data = Path(f).read_bytes()
        if not any(v in data for v in values):
            continue
        for n, line in enumerate(data.split(b"\n"), 1):
            left += ["  %s 第 %d 行  %s" % (os.path.relpath(str(f), str(root)), n, name) for v, name in values.items() if v in line]
    print("别处还有同样的明文 %d 处%s" % (len(left), "：" if left else "。"))
    print("\n".join(left) + ("\n有 %d 个密钥太短，搜了会误报，没有搜。" % short if short else ""))
    return 0


# ---------- 桌面软件用的本地接口：从标准输入收 JSON，不返回任何密钥原文 ----------
def rev(c):
    return hashlib.sha256(c["path"].read_bytes()).hexdigest()


def decrypt_local(level, value):
    """用本机钥匙解开一份密文。「问我」类会弹出系统的登录密码窗口。只在本进程内使用。"""
    with tempfile.TemporaryDirectory(dir=str(BOX / "密文")) as d:
        t = Path(d) / "one.toml"
        t.write_text('import = ["../providers.toml"]\n[secrets]\nBUNDLE = { provider = "%s", value = "%s" }\n' % (level, value))
        r = subprocess.run(["fnox", "-c", str(t), "--non-interactive", "get", "BUNDLE"], capture_output=True, text=True, env=fnox_env())
        if r.returncode:
            raise Stop("没有解开，可能是取消了登录密码窗口。没有改动任何东西。")
        return json.loads(r.stdout)


def api_list(q):
    out = []
    for c in all_cards():
        out.append(dict(brief(c), 归属=c["f"].get("归属", ""), 文本=mask(" ".join(list(c["f"].values()) + list(c["f"]) + [c["body"]])).lower()))
    return {"cards": out, "ready": bool(recipients("ask")), "types": list(FIELDS), "open": opened() is not None}


def api_card(q):
    c = read_card(q["id"])
    have = stored(c["id"])
    names = secret_names(c)
    return {"id": c["id"], "rev": rev(c), "权限": level_of(c), "body": c["body"],
            "fields": [[k, v] for k, v in c["f"].items() if k not in ("id", "权限") and k not in names],
            "secrets": [{"name": n, "stored": n in have, "level": have[n]["level"] if n in have else "", "date": have[n]["date"] if n in have else "", "cipher": have[n]["value"] if n in have else ""} for n in names]}


def api_save(q):
    c = read_card(q["id"])
    if rev(c) != q["rev"]:
        raise Stop("这张卡片刚被别处改过，可能是 AI 改的，所以没有保存。请先复制你改的内容，再点「还原」载入最新的。")
    fields, seen = [], set(secret_names(c)) | {"id", "权限"}
    for k, v in q["fields"]:
        k, v = k.strip(), v.strip()
        if not k and not v:
            continue
        if not k or re.search(r"[:\n]", k) or k.startswith(("#", "-")) or "\n" in v:
            raise Stop("字段名不能为空，也不能有冒号；内容不能换行：%s" % (k or "（空）"))
        if k in seen:
            raise Stop("字段重复了：%s" % k)
        if VAR.fullmatch(k) and v == "secret":
            raise Stop("%s 是密钥，请在「密钥」一栏添加。" % k)
        seen.add(k)
        fields.append((k, v))
    if not dict(fields).get("名称"):
        raise Stop("「名称」不能删，也不能留空。")
    text = "\n".join("%s: %s" % kv for kv in fields) + "\n" + q["body"]
    found = sorted({n for n, _, _ in matches(text)})
    if found and not q.get("force"):
        return {"warn": "内容里有疑似明文密钥（%s）。卡片是 AI 能直接读的，密钥请放到「密钥」一栏。" % "、".join(found)}
    if "\n---\n" in "\n" + q["body"] + "\n":
        raise Stop("说明里不能有单独一行的 ---。")
    write_card(c["path"], fields[:1] + [("权限", level_of(c))] + fields[1:] + [(n, "secret") for n in secret_names(c)], q["body"])
    log("改卡片", c["id"], "字段和说明")
    return api_card(q)


def api_new(q):
    new_card(q["id"], q["type"], q["name"])
    log("新建", q["id"], q["type"])
    return api_card(q)


def api_set(q):
    c, new = read_card(q["id"]), {}
    if not recipients("ask"):
        raise Stop("还没有启用。请先在终端运行 key init，保存恢复钥匙。")
    for n, v in q["values"].items():
        if not VAR.fullmatch(n):
            raise Stop("密钥名要用大写字母、数字和下划线，例如 API_KEY。")
        if n in plain_vars(c):
            raise Stop("%s 已经是普通字段，请先删掉那个字段。" % n)
        if not v.strip():
            raise Stop("%s 还没有填内容。" % n)
        new[n] = v if "\n" in v.strip() else v.strip()
    save_secrets(c, new)
    log("填密钥", c["id"], "已存 " + "、".join(new))
    return api_card(q)


def api_forget(q):
    c, n = read_card(q["id"]), q["name"]
    have = stored(c["id"])
    if have.pop(n, None):
        write_store(c["id"], have)
    write_card(c["path"], [(k, v) for k, v in c["f"].items() if k != n or v != "secret"], c["body"])
    log("删密钥", c["id"], n)
    return api_card(q)


def api_level(q):
    c, want = read_card(q["id"]), q["level"]
    if want not in LEVELS:
        raise Stop("权限只能是 自动、问我、禁止。")
    have, name = stored(c["id"]), c["f"].get("名称", c["id"])
    todo = {r["value"]: r["level"] for r in have.values() if r["level"] != LEVELS[want]}
    if ["禁止", "问我", "自动"].index(want) > ["禁止", "问我", "自动"].index(level_of(c)):  # 放宽才确认
        if not dlg_confirm("「%s」改成%s？\n\n%s" % (name, want, "以后 AI 可以直接使用，不再问你。" if want == "自动" else "以后 AI 可以请求使用，每次问你。")):
            raise Stop("没有确认，权限没变。")
    if todo:
        plain = {}
        for value, lv in todo.items():
            plain.update(decrypt_local(lv, value))
        cipher = encrypt(LEVELS[want], {n: plain[n] for n, r in have.items() if r["value"] in todo})
        for r in have.values():
            if r["value"] in todo:
                r.update(level=LEVELS[want], value=cipher)
        write_store(c["id"], have)
    write_card(c["path"], [(k, want if k == "权限" else v) for k, v in c["f"].items()] + ([] if "权限" in c["f"] else [("权限", want)]), c["body"])
    log("改权限", c["id"], want)
    return api_card(q)


def opened():
    """「全部放行」时改过的卡片。没有打开就是 None。"""
    p = KEYS / "open-all.json"
    return json.loads(p.read_text(encoding="utf8")) if p.exists() else None


def api_sealed(q):
    """「问我」类的密文，给桌面软件解锁后一次解开。这里仍然是密文。"""
    return {"cards": [{"id": c["id"], "values": {n: r["value"] for n, r in stored(c["id"]).items() if r["level"] == "ask"}}
                      for c in all_cards() if level_of(c) == "问我"], "open": opened() is not None}


def api_open_all(q):
    """全部放行。要带上每张卡的原文，所以只有本人在桌面软件里输过登录密码才做得到。"""
    todo = [c for c in all_cards() if level_of(c) == "问我"]
    for c in todo:  # 先全部核对，再动手
        need = {n for n, r in stored(c["id"]).items() if r["level"] == "ask"}
        if need != set(q["values"].get(c["id"], {})):
            raise Stop("「%s」刚有改动，没有放行任何卡片，请再试一次。" % c["f"].get("名称", c["id"]))
    done = opened() or []
    for c in todo:
        have, new = stored(c["id"]), q["values"].get(c["id"], {})
        if new:
            cipher = encrypt_checked("auto", new)
            for n in new:
                have[n].update(level="auto", value=cipher)
            write_store(c["id"], have)
        done.append(c["id"])
        write_private(KEYS / "open-all.json", json.dumps(done))
        write_card(c["path"], [(k, "自动" if k == "权限" else v) for k, v in c["f"].items()] + ([] if "权限" in c["f"] else [("权限", "自动")]), c["body"])
    write_private(KEYS / "open-all.json", json.dumps(done))
    log("全部放行", "", "%d 张卡片" % len(todo))
    return {"count": len(todo)}


def api_close_all(q):
    """恢复每次询问。只收紧，不用确认；原来就是自动的不动。"""
    ids, n = opened() or [], 0
    for c in all_cards():
        if c["id"] not in ids or level_of(c) != "自动":
            continue
        have = stored(c["id"])
        for value in {r["value"] for r in have.values() if r["level"] == "auto"}:
            cipher = encrypt_checked("ask", decrypt_local("auto", value))
            for r in have.values():
                if r["value"] == value:
                    r.update(level="ask", value=cipher)
        if have:
            write_store(c["id"], have)
        write_card(c["path"], [(k, "问我" if k == "权限" else v) for k, v in c["f"].items()], c["body"])
        n += 1
    (KEYS / "open-all.json").unlink(missing_ok=True)
    log("恢复询问", "", "%d 张卡片" % n)
    return {"count": n}


def api_log(q):
    p = BOX / "使用记录.log"
    lines = p.read_text(encoding="utf8").splitlines()[-500:] if p.exists() else []
    return {"log": [json.loads(x) for x in reversed(lines)]}


def api_note(q):
    log(q["action"], read_card(q["id"])["id"] if q.get("id") else "", q.get("detail", ""))
    return {}


def cmd_api(args):
    ops = {"list": api_list, "card": api_card, "save": api_save, "new": api_new, "set": api_set, "forget": api_forget,
           "level": api_level, "sealed": api_sealed, "open_all": api_open_all, "close_all": api_close_all, "log": api_log, "note": api_note}
    try:
        if len(args) != 1 or args[0] not in ops:
            raise Stop("没有这个接口。")
        out = ops[args[0]](json.loads(sys.stdin.read() or "{}"))
    except Stop as e:
        out = {"error": str(e)}
    print(json.dumps(out, ensure_ascii=False))
    return 0


FIELDS = {"服务器": "host: \nport: 22\nuser: \n私钥文件: \n", "机器配置": "型号: \n系统: \n", "环境配置": "引用: \n",
          "数据库": "引擎: postgres\nhost: \nport: \nuser: \n数据库: \nDB_PASSWORD: secret\n", "云账号": "控制台: \n",
          "Webhook": "WEBHOOK_URL: secret\n", "网页账号": "网址: \n账号: \n"}


def cmd_new(args):
    if len(args) != 3 or args[1] not in FIELDS:
        raise Stop("用法：key new <卡片id> <类型> <名称>。类型：" + " ".join(FIELDS))
    p = new_card(*args)
    print("已建：%s\n密钥字段写成「大写名: secret」，再运行 key ask %s。" % (p, args[0]))
    return 0


def new_card(cid, kind, name):
    if kind not in FIELDS or not name.strip():
        raise Stop("请选一个类型，并填写名称。")
    if not ID.fullmatch(cid) or cid == "providers":
        raise Stop("卡片 id 只能用小写字母、数字和连字符：%s" % cid)
    make_dirs()
    p = BOX / "卡片" / (cid + ".md")
    if p.exists():
        raise Stop("已经有这张卡片：%s" % cid)
    p.write_text("---\n名称: %s\n类型: %s\n环境: \n归属: 个人\n权限: %s\n%s核验: %s\n---\n\n用途和注意事项写在这里。\n" % (
        name.replace("\n", " "), kind, "问我" if opened() is None else "自动", FIELDS[kind], datetime.date.today().isoformat()), encoding="utf8")
    if opened() is not None:  # 全部放行期间新建的，关掉时一起恢复
        write_private(KEYS / "open-all.json", json.dumps(opened() + [cid]))
    return p


SKIP = {".git", "node_modules", ".dart_tool", "build", "Pods", "__pycache__", ".venv", "venv"}
BINARY = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".pdf", ".docx", ".xlsx", ".pptx", ".zip", ".gz", ".mp4", ".mov", ".mp3",
          ".wav", ".ttf", ".woff", ".woff2", ".db", ".sqlite", ".blend", ".ico", ".icns", ".glb"}


def scan_files(paths):
    for a in paths:
        a = Path(a).expanduser()
        if a.is_file():
            yield a
        elif not a.is_dir():
            raise Stop("没有这个目录或文件：%s" % a)
        for d, ds, fs in os.walk(str(a)):
            ds[:] = [x for x in ds if x not in SKIP]
            for f in fs:
                if os.path.splitext(f)[1].lower() not in BINARY:
                    yield Path(d) / f


def cmd_scan(args):
    if not args:
        raise Stop("用法：key scan <目录或文件…>")
    files = hits = 0
    for p in scan_files(args):
        try:
            if p.stat().st_size > 2_000_000:
                continue
            raw = p.read_bytes()
        except OSError:
            continue
        if b"\0" in raw[:4096]:
            continue
        text, seen = raw.decode("utf8", "ignore"), {}
        for name, m, g in matches(text):
            s = m.start(g)
            if s not in seen:
                seen[s] = (text.count("\n", 0, s) + 1, name)
        if seen:
            files, hits = files + 1, hits + len(seen)
            print(p)
            for line, name in sorted(set(seen.values())):
                print("  第 %d 行  %s" % (line, name))
    print("共 %d 个文件、%d 处疑似明文密钥。按格式匹配，会有误报和漏报。" % (files, hits) if hits else "没有发现明文密钥。")
    return 1 if hits else 0


COMMANDS = {"find": cmd_find, "show": cmd_show, "connect": cmd_connect, "run": cmd_run, "ask": cmd_ask, "new": cmd_new,
            "scan": cmd_scan, "init": cmd_init, "restore": cmd_restore, "import": cmd_import, "api": cmd_api}


def main(argv):
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(__doc__.strip())
        return 0
    if argv[0] not in COMMANDS:
        print("没有这个命令：%s。运行 key 看用法。" % argv[0], file=sys.stderr)
        return 2
    try:
        return COMMANDS[argv[0]](argv[1:])
    except Stop as e:
        print(str(e), file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
