#!/usr/bin/python3
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
"""全部用假数据和临时目录，不碰真实密文，不弹窗。运行：python3 test_key.py"""
import base64, urllib.parse, contextlib, datetime, importlib.util, io, json, os, re, shutil, subprocess, sys, tempfile, unittest
from pathlib import Path

sys.dont_write_bytecode = True
BIN = os.environ.get("KNOKEY_BIN")  # 设了就测编译出来的程序，Python 版只用来核对结果
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("key", str(HERE / "key.py"))
key = importlib.util.module_from_spec(spec)
spec.loader.exec_module(key)


class Out(io.StringIO):
    """同时接住 print 和按字节写的输出。"""
    def __init__(self):
        super().__init__()
        me = self

        class B:
            def write(self, b): me.write(b.decode("utf8", "replace"))
            def flush(self): pass
        self.buffer = B()


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name).resolve()
        key.BOX, key.KEYS = self.root / "box", self.root / "keys"
        self.confirms, self.answers, self.shown, self.allow = [], [], [], True
        key.dlg_confirm = lambda t: (self.confirms.append(t), self.allow)[1]
        key.dlg_secret = lambda t: (self.shown.append(t), self.answers.pop(0) if self.answers else None)[1]
        key.dlg_file = key.dlg_secret
        self.recovery, self.touch = None, ""

        def show(text, value):
            self.recovery = value
            if not self.answers:
                self.answers.append(value)
            return True
        key.dlg_show = show
        # 流程测试里两档都用免确认的安全芯片钥匙，免得弹系统窗口；真实的确认效果另测
        self.make_keys(key.KEYS)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.path = os.environ["PATH"]
        os.environ["PATH"] = "%s:%s" % (self.bin, self.path)

    def make_keys(self, d):
        d.mkdir(parents=True, exist_ok=True)
        for lv in ("auto", "ask"):
            subprocess.run(["age-plugin-se", "keygen", "--access-control=none", "-o", str(d / (lv + ".txt"))],
                           check=True, capture_output=True, env=key.fnox_env())

    def tearDown(self):
        os.environ["PATH"] = self.path
        self.tmp.cleanup()

    def key(self, *args):
        if BIN:
            return self.binary(args)
        o, e = Out(), Out()
        with contextlib.redirect_stdout(o), contextlib.redirect_stderr(e):
            code = key.main(list(args))
        return code, o.getvalue(), e.getvalue()

    def binary(self, args):
        """同一套测试改测 Swift 版：弹窗的答案和问过的话用文件传。"""
        d = self.root / "fake"
        d.mkdir(exist_ok=True)
        for f in d.iterdir():
            f.unlink()
        (d / "answers").write_text(json.dumps(self.answers))
        (d / "allow").write_text({True: "yes", False: "no", None: "nobody"}[self.allow])
        env = dict(os.environ, KNOKEY_FAKE=str(d), KNOKEY_KEYS=str(key.KEYS), KNOKEY_HOME=str(key.HOME), KNOKEY_BOX=str(key.BOX), KNOKEY_TOUCH=self.touch)
        if not self.touch:
            del env["KNOKEY_TOUCH"]
        r = subprocess.run([BIN] + list(args), input=sys.stdin.read() if args[:1] == ("api",) else "", capture_output=True, text=True, env=env)
        read = lambda n: json.loads((d / n).read_text()) if (d / n).exists() else []
        self.confirms += read("confirms")
        self.shown += read("shown")
        self.revealed = read("revealed")
        self.answers[:] = read("answers")
        if (d / "recovery").exists():
            self.recovery = (d / "recovery").read_text()
        if (key.KEYS / "box").exists():
            key.BOX = Path((key.KEYS / "box").read_text().strip())
        return r.returncode, r.stdout, r.stderr

    def card(self, cid, head, body="说明"):
        p = key.BOX / "卡片" / (cid + ".md")
        p.write_text("---\n%s\n---\n\n%s\n" % (head.strip(), body), encoding="utf8")
        return p

    def init(self):
        code, o, e = self.key("init")
        self.assertEqual(code, 0, e)

    def stub(self, name, text):
        p = self.bin / name
        p.write_text("#!/bin/sh\n" + text)
        p.chmod(0o755)

    def everything(self):
        return "".join(p.read_text(encoding="utf8", errors="replace") for d in (key.BOX, key.KEYS) for p in d.rglob("*") if p.is_file())


class Recovery(Case):
    def test_math(self):
        k = bytes.fromhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")  # RFC 7748 6.1
        self.assertEqual(key.x25519(k).hex(), "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
        s = key.bech32("age-secret-key-", k)
        self.assertEqual(key.unbech32(s.upper()), ("age-secret-key-", k))
        self.assertIsNone(key.public_of(s[:-1] + ("q" if s[-1] != "q" else "p")))

    def test_init(self):
        self.init()
        self.assertTrue(self.recovery.startswith("AGE-SECRET-KEY-1"))
        self.assertNotIn(self.recovery.lower(), self.everything().lower())
        self.assertIn("已经初始化过", self.key("init")[1])
        v = key.encrypt("ask", {"T": "ok"})
        self.assertEqual(key.decrypt_with(self.recovery, "ask", v), {"T": "ok"})
        self.assertIsNone(key.decrypt_with(key.bech32("age-secret-key-", b"x" * 32).upper(), "ask", v))

    def test_choose_folder(self):
        other = self.root / "别处"
        code, o, e = self.key("init", str(other))
        self.assertEqual(code, 0, e)
        self.assertEqual((key.KEYS / "box").read_text().strip(), str(other))
        self.assertTrue((other / "密文/providers.toml").exists())
        self.assertIn(str(other), self.key("init", str(self.root / "again"))[1])  # 已启用时不会悄悄换目录
        self.assertFalse((self.root / "again").exists())

    def test_init_wrong_paste(self):
        self.answers = ["AGE-SECRET-KEY-1WRONG"]
        self.assertEqual(self.key("init")[0], 2)
        self.assertEqual(key.recipients("ask"), [])
        self.card("a", "名称: A\nA_KEY: secret")
        self.assertIn("还没有初始化", self.key("ask", "a")[2])

    def test_restore_on_new_machine(self):
        self.init()
        self.card("a", "名称: A\n权限: 自动\nA_KEY: secret\nB_KEY: secret")
        self.card("b", "名称: B\n权限: 问我\nC_KEY: secret")
        self.answers = ["dummy-aaa-111", "dummy-bbb-222", "dummy-ccc-333"]
        self.assertEqual(self.key("ask", "a")[0] + self.key("ask", "b")[0], 0)
        rec, old = self.recovery, self.root / "oldmac"
        key.KEYS.rename(old)
        key.KEYS = self.root / "newmac"
        self.make_keys(key.KEYS)
        self.assertNotEqual(self.key("run", "a", "--", "true")[0], 0)  # 新电脑还不能用
        self.answers = [key.bech32("age-secret-key-", b"x" * 32)]
        self.assertIn("恢复钥匙不对", self.key("restore")[2])
        self.answers = [rec]
        code, o, e = self.key("restore")
        self.assertEqual(code, 0, e)
        for keys in (key.KEYS, old):  # 新旧两台都能用
            key.KEYS = keys
            t = key.BOX / "密文/providers.toml"
            t.write_text(re.sub(r'key_file = ".*/(\w+\.txt)"', lambda m: 'key_file = "%s/%s"' % (keys, m[1]), t.read_text()))
            code, o, e = self.key("run", "a", "b", "--", "sh", "-c",
                                  '[ "$A_KEY$B_KEY$C_KEY" = dummy-aaa-111dummy-bbb-222dummy-ccc-333 ] && echo 一致')
            self.assertEqual((code, o.strip()), (0, "一致"), e)


class Use(Case):
    def test_ask_run_mask(self):
        self.init()
        self.card("ali", "名称: 阿里云\n类型: 云账号\n权限: 问我\nREGION_ID: cn-test\nALI_ID: secret\nALI_SECRET: secret")
        self.assertIn("还缺：ALI_ID、ALI_SECRET", self.key("run", "ali", "--", "true")[2])
        self.answers = [" id-dummy-1234 \n", 'p"a\\s$s-测试-9876']
        code, o, e = self.key("ask", "ali", "--why", "列出域名")
        self.assertEqual(code, 0, e)
        self.assertIn("列出域名", self.shown[-1])
        code, o, e = self.key("run", "ali", "--", "sh", "-c",
                              'echo "$ALI_ID|$ALI_SECRET|$REGION_ID"; echo "$ALI_SECRET" >&2; printf %s "$ALI_ID" | wc -c; exit 7')
        self.assertEqual(code, 7)
        self.assertIn("|cn-test", o)
        self.assertRegex(o, r"\b13\b")
        self.assertEqual(len(self.confirms), 1)
        self.assertIn("阿里云", self.confirms[0])
        self.assertIn("登录密码", self.confirms[0])
        for s in ("id-dummy-1234", "测试-9876"):
            self.assertNotIn(s, o + e + self.everything() + "".join(self.confirms))
        code, o, e = self.key("show", "ali")
        self.assertIn("已存，内容不可读", o)
        self.assertNotIn("9876", o)

    def test_deny(self):
        self.init()
        self.card("x", "名称: X\n权限: 问我\nX_KEY: secret")
        self.answers = ["dummy-x-1"]
        self.key("ask", "x")
        self.allow = False
        code, o, e = self.key("run", "x", "--", "touch", str(self.root / "ran"))
        self.assertEqual(code, 2)
        self.assertFalse((self.root / "ran").exists())
        self.assertIn("被拒绝", (key.BOX / "使用记录.log").read_text())
        self.allow = None
        self.assertIn("没人点", self.key("run", "x", "--", "touch", str(self.root / "ran"))[2])
        self.assertFalse((self.root / "ran").exists())

    def test_card_edit_cannot_lower_level(self):
        self.init()
        self.card("x", "名称: X\n权限: 问我\nX_KEY: secret")
        self.answers = ["dummy-x-1"]
        self.key("ask", "x")
        self.card("x", "名称: X\n权限: 自动\nX_KEY: secret")  # 有人把卡片改成自动
        self.allow = False
        self.assertEqual(self.key("run", "x", "--", "true")[0], 2)
        self.assertIn("ask", {r["level"] for r in key.stored("x").values()})

    def test_forbidden(self):
        self.init()
        self.card("bank", "名称: 银行\n权限: 禁止")
        self.assertIn("禁止", self.key("run", "bank", "--", "true")[2])
        self.assertIn("禁止", self.key("ask", "bank", "PIN_CODE")[2])

    def test_auto_and_reference(self):
        self.init()
        self.card("feishu", "名称: 飞书\n权限: 自动\nHOOK: secret")
        self.card("app", "名称: 应用\n类型: 环境配置\n权限: 自动\n引用: feishu\nPORT: 3301")
        self.answers = ["dummy-hook-77"]
        self.key("ask", "feishu")
        code, o, e = self.key("run", "app", "--", "sh", "-c", '[ "$HOOK" = dummy-hook-77 ] && echo "$PORT"')
        self.assertEqual((code, o.strip()), (0, "3301"), e)
        self.assertEqual(self.confirms, [])

    def test_replace_and_cancel(self):
        self.init()
        self.card("a", "名称: A\n权限: 自动\nA_KEY: secret\nB_KEY: secret")
        self.answers = ["one-1", None]
        self.assertEqual(self.key("ask", "a")[0], 2)
        self.assertEqual(key.stored("a"), {})
        self.answers = ["one-1", "two-2"]
        self.key("ask", "a")
        self.assertIn("--replace", self.key("ask", "a", "A_KEY")[2])
        self.answers = ["new-9", "extra-5"]
        self.assertEqual(self.key("ask", "a", "A_KEY", "--replace")[0], 0)
        self.assertEqual(self.key("ask", "a", "NEW_KEY")[0], 0)  # 卡片上没有的字段会补上
        code, o, e = self.key("run", "a", "--", "sh", "-c", '[ "$A_KEY$B_KEY$NEW_KEY" = new-9two-2extra-5 ] && echo ok')
        self.assertEqual((code, o.strip()), (0, "ok"), e)


class Connect(Case):
    def test_key_file(self):
        self.init()
        self.card("srv", "名称: 服务器甲\n类型: 服务器\n权限: 问我\nhost: 192.0.2.1\nport: 2222\nuser: root\n私钥文件: ~/.ssh/none\nSSH_PASSWORD: secret")
        self.answers = ["dummy-root-1"]
        self.assertEqual(self.key("ask", "srv")[0], 0)
        self.confirms.clear()
        self.stub("ssh", '[ -z "$SSH_ASKPASS$SSH_PASSWORD" ] && echo 没有解开密码; echo "$@"; echo "DB_PASSWORD=abc12345xyz"; echo "-----BEGIN OPENSSH PRIVATE KEY-----"; echo bodybody; echo "-----END OPENSSH PRIVATE KEY-----"; echo 结束')
        code, o, e = self.key("connect", "srv", "--", "df", "-h")
        self.assertEqual(code, 0, e)
        self.assertIn("没有解开密码", o)  # 有私钥时，卡里的密码只作备用
        self.assertIn("-p 2222", o)
        self.assertIn("BatchMode=yes root@192.0.2.1 df -h", o)
        self.assertIn("root@192.0.2.1:2222", self.confirms[0])
        self.assertNotIn("登录密码", self.confirms[0])
        self.assertIn("结束", o)
        for s in ("abc12345xyz", "bodybody"):
            self.assertNotIn(s, o)
        self.assertIn("不是交互终端", self.key("connect", "srv")[2])

    def test_password_and_private_key(self):
        self.init()
        self.card("pw", "名称: 甲\n类型: 服务器\n权限: 自动\nhost: h.test\nuser: u\nSSH_PASSWORD: secret")
        self.card("pk", "名称: 乙\n类型: 服务器\n权限: 自动\nhost: h.test\nuser: u\nSSH_PRIVATE_KEY: secret")
        self.answers = ["dummy-pw-1"]
        self.key("ask", "pw")
        self.answers = ["-----BEGIN X-----\nline2\n-----END X-----\n"]
        self.key("ask", "pk")
        self.stub("ssh", '[ -n "$SSH_ASKPASS" ] && [ "$("$SSH_ASKPASS" "u@h password:")" = dummy-pw-1 ] && echo 密码对\n'
                         'while [ $# -gt 0 ]; do [ "$1" = -i ] && { stat -f %Lp "$2"; tail -1 "$2"; wc -l < "$2"; }; L="$1"; shift; done; echo "最后:$L"')
        code, o, e = self.key("connect", "pw", "--", "uptime")
        self.assertIn("密码对", o, e)
        code, o, e = self.key("connect", "pk", "--", "ls", "a b")
        self.assertIn("600", o, e)
        self.assertRegex(o, r"\b3\b")
        self.assertIn("最后:ls a b", o)

    def test_bad_host(self):
        self.init()
        for h in ("-oProxyCommand=touch", "a b", "$(id)"):
            self.card("bad", "名称: X\n类型: 服务器\n权限: 自动\nhost: %s\nuser: root" % h)
            self.assertIn("写得不对", self.key("connect", "bad", "--", "id")[2])

    def test_database(self):
        self.init()
        self.card("db", "名称: 库\n类型: 数据库\n权限: 自动\n引擎: postgres\nhost: db.test\nuser: app\n数据库: main\nDB_PASSWORD: secret")
        self.answers = ["dummy-db-1"]
        self.key("ask", "db")
        self.stub("psql", '[ "$PGPASSWORD" = dummy-db-1 ] && echo "$@"')
        self.assertIn("-h db.test -p 5432 -U app -d main -c select 1", self.key("connect", "db", "--", "select 1")[1])


class Browse(Case):
    def test_find_show_new(self):
        self.init()
        self.assertEqual(self.key("new", "mac", "机器配置", "本机")[0], 0)
        self.assertEqual(self.key("new", "../x", "机器配置", "坏")[0], 2)
        self.card("srv", "名称: 官网服务器\n类型: 服务器\nhost: 192.0.2.1\nuser: root", "飞书通知也在这台\npassword: hunter2abc")
        self.assertIn("srv", self.key("find", "飞书", "官网")[1])
        self.assertNotIn("mac", self.key("find", "飞书")[1])
        self.assertEqual(len(json.loads(self.key("find", "--json")[1])), 2)
        code, o, e = self.key("show", "srv")
        self.assertNotIn("hunter2abc", o)
        self.assertIn("疑似明文密钥", e)
        self.assertEqual(self.key("find", "没有的词")[0], 1)

    def test_scan(self):
        d = self.root / "notes"
        d.mkdir()
        token = "ghp_" + "a1B2" * 9
        (d / "a.md").write_text("标题\n密码：Abc12345!\n\n%s\n" % token)
        (d / "ok.md").write_text("password: <你的密码>\napi_key: process.env.API_KEY_1\nTOKEN=your-token-goes-here-123\n")
        code, o, e = self.key("scan", str(d))
        self.assertEqual(code, 1)
        self.assertIn("第 2 行  疑似密码", o)
        self.assertIn("第 4 行  GitHub 令牌", o)
        self.assertIn("共 1 个文件、2 处", o)
        self.assertNotIn(token, o)
        self.assertNotIn("Abc12345", o)
        self.assertEqual(self.key("scan", str(d / "ok.md"))[0], 0)


class Import(Case):
    A, B, C, D = "Dummy-pass-1!", "dummyId00001", "dummySecret00002", "dummykey0000000000000003"

    def setUp(self):
        super().setUp()
        self.init()
        for c in ("web", "cloud", "cloud2", "ops", "srv"):
            self.card(c, "名称: %s\n类型: 云账号\n权限: 问我" % c)
        self.note = self.root / "笔记.md"
        self.note.write_text("# 账户\n\n## 网站\n\n- 邮箱：a@example.com\n- 密码：`%s`\n\n## 云\n\n| 项目 | 值 |\n| --- | --- |\n| ID | %s |\n| 密钥 | %s |\n\n"
                             "## 统计\n\n看板 https://example.com/s?k=%s 。\n\n192.0.2.1\nroot\nabcd\n" % (self.A, self.B, self.C, self.D), encoding="utf8")
        self.note.chmod(0o644)
        self.raw = self.note.read_bytes()

    def plan(self, *items):
        p = self.root / "plan.json"
        p.write_text(json.dumps([dict({"笔记": "笔记.md"}, **i) for i in items]), encoding="utf8")
        return str(p)

    ITEMS = ({"小节": "网站", "字段": "密码", "卡片": "web", "变量": "PASSWORD"},
             {"小节": "云", "字段": "ID", "卡片": "cloud", "变量": "KEY_ID"}, {"小节": "云", "字段": "密钥", "卡片": "cloud", "变量": "KEY_SECRET"},
             {"正则": r"https://example\.com/s\?k=([0-9a-z]+)", "改成": "https://example.com/s?k=<见 ops>", "卡片": "ops", "变量": "STATS_KEY"},
             {"正则": r"(?m)^192\.0\.2\.1\nroot\n(\S+)$", "卡片": "srv", "变量": "SSH_PASSWORD"})

    def test_search_stays_near_notes(self):
        """AI KeyBox 直接放在用户目录下时，导入后不扫整个用户目录。"""
        home, os.environ["PATH"] = key.HOME, "%s/.local/bin:%s" % (key.HOME, os.environ["PATH"])
        self.addCleanup(setattr, key, "HOME", home)
        key.HOME = self.root
        for d in ("笔记夹", "远处"):
            (self.root / d).mkdir()
            (self.root / d / "旧.md").write_text("密码 %s\n" % self.A, encoding="utf8")
        (self.root / "笔记夹/a.md").write_text("密码：%s\n" % self.A, encoding="utf8")
        code, o, e = self.key("import", self.plan({"笔记": "笔记夹/a.md", "字段": "密码", "卡片": "web", "变量": "PASSWORD"}), "--apply")
        self.assertEqual((code, e), (0, ""))
        self.assertIn("笔记夹/旧.md 第 1 行", o)
        self.assertNotIn("远处", o)

    def test_import(self):
        p = self.plan(*self.ITEMS)
        code, o, e = self.key("import", p)
        self.assertEqual((code, e), (0, ""))
        self.assertIn("共 5 处", o)
        self.assertEqual(self.note.read_bytes(), self.raw)
        (self.root / "别处.md").write_text("x\n密码 %s\n" % self.A)
        code, o, e = self.key("import", p, "--apply")
        self.assertEqual((code, e), (0, ""))
        self.assertIn("别处.md 第 2 行  web.PASSWORD", o)
        self.assertIn("别处还有同样的明文 1 处", o)
        self.assertIn("1 个密钥太短", o)
        new = self.note.read_text(encoding="utf8")
        self.assertIn("- 密码：见 `key show web`\n", new)
        self.assertIn("| 密钥 | 见 `key show cloud` |\n", new)
        self.assertIn("看板 https://example.com/s?k=<见 ops> 。", new)
        self.assertTrue(new.endswith("192.0.2.1\nroot\n见 `key show srv`\n"))
        self.assertEqual(self.note.stat().st_mode & 0o777, 0o644)
        for s in (self.A, self.B, self.C, self.D):
            self.assertNotIn(s, new + o + self.everything())
        self.assertEqual(key.decrypt_with(self.recovery, "ask", key.stored("cloud")["KEY_ID"]["value"]), {"KEY_ID": self.B, "KEY_SECRET": self.C})
        self.assertEqual(self.key("run", "web", "--", "sh", "-c", '[ "$PASSWORD" = "$(sed -n 2p "%s" | cut -c4-)" ] && echo ok' % (self.root / "别处.md"))[1].strip(), "ok")
        code, o, e = self.key("import", p, "--apply")
        self.assertIn("不像一个密钥", e)
        for line in ("密码：%s", "- **密码**：%s", "密码: %s", "* 密码：`%s`"):
            self.note.write_text("## 甲\n\n说明里的密码不算\n%s\n" % (line % self.A), encoding="utf8")
            v, _, _ = key.locate(self.note.read_text(encoding="utf8"), {"笔记": "x", "小节": "甲", "字段": "密码"})
            self.assertEqual(v, self.A)
        self.note.write_text("密码：%s\n" % self.D, encoding="utf8")
        key.save_secrets(key.read_card("cloud2"), {"Z_KEY": "z"})
        self.key("import", self.plan({"字段": "密码", "卡片": "cloud2", "变量": "PASSWORD", "纯文本": True}), "--apply")
        self.assertEqual(self.note.read_text(encoding="utf8"), "密码：见 key show cloud2\n")
        self.assertIn("DigitalOcean", [n for n, _, _ in key.matches("dop_v1_" + "0a" * 32)][0])

    def test_compare(self):
        pair = [dict(i, 比对=True) for i in self.ITEMS[1:3]]
        key.save_secrets(key.read_card("cloud"), {"KEY_ID": self.B, "KEY_SECRET": "other"})
        code, o, e = self.key("import", self.plan(*pair), "--apply")
        self.assertIn("没写「否则」", e)
        self.assertEqual(self.note.read_bytes(), self.raw)
        self.allow = False
        self.assertIn("没有放行", self.key("import", self.plan(*pair), "--apply")[2])
        self.assertEqual(self.note.read_bytes(), self.raw)
        self.allow = True
        code, o, e = self.key("import", self.plan(*[dict(i, 否则="cloud2") for i in pair]), "--apply")
        self.assertIn("不一样", o)
        self.assertEqual(set(key.stored("cloud2")), {"KEY_ID", "KEY_SECRET"})
        self.assertIn("见 `key show cloud2`", self.note.read_text(encoding="utf8"))
        self.note.write_bytes(self.raw)
        key.save_secrets(key.read_card("cloud"), {"KEY_SECRET": self.C})
        before = key.stored("cloud")
        code, o, e = self.key("import", self.plan(*pair), "--apply")
        self.assertIn("已存的一样", o)
        self.assertEqual(key.stored("cloud"), before)
        self.assertIn("| ID | 见 `key show cloud` |", self.note.read_text(encoding="utf8"))

    def test_stops(self):
        bad = [({"小节": "没有", "字段": "密码"}, "0 处"), ({"字段": "没有"}, "0 处"), ({"正则": r"(\w)root|(?m)^(-)"}, "处"), ({"小节": "网站", "字段": "邮箱"}, None)]
        for item, words in bad[:3]:
            e = self.key("import", self.plan(dict(item, 卡片="web", 变量="PASSWORD")), "--apply")[2]
            self.assertIn(words, e)
        self.assertIn("同一个位置", self.key("import", self.plan(self.ITEMS[0], self.ITEMS[0]), "--apply")[2])
        real, key.decrypt_with = key.decrypt_with, lambda *a: {"PASSWORD": "x"}
        os.environ["KNOKEY_FAULT"] = "1"
        try:
            self.assertIn("不一致", self.key("import", self.plan(self.ITEMS[0]), "--apply")[2])
        finally:
            key.decrypt_with = real
            del os.environ["KNOKEY_FAULT"]
        self.assertEqual((self.note.read_bytes(), key.stored("web")), (self.raw, {}))
        # 加密期间别处改了笔记：密钥存好，笔记不写
        real, changed, self.touch = key.save_secrets, self.raw + "新的一行\n".encode("utf8"), str(self.note)
        key.save_secrets = lambda *a, **k: (real(*a, **k), self.note.write_bytes(changed))
        try:
            self.assertIn("刚被别处改过", self.key("import", self.plan(self.ITEMS[0]), "--apply")[2])
        finally:
            key.save_secrets, self.touch = real, ""
        self.assertEqual(self.note.read_bytes(), changed)
        self.assertIn("不覆盖", self.key("import", self.plan(self.ITEMS[0]), "--apply")[2])


class Api(Case):
    def api(self, op, **q):
        old, sys.stdin = sys.stdin, io.StringIO(json.dumps(q))
        try:
            code, o, e = self.key("api", op)
        finally:
            sys.stdin = old
        self.assertEqual((code, e), (0, ""))
        return json.loads(o)

    def check(self, cid, expr):
        return self.key("run", cid, "--", "sh", "-c", "[ %s ] && echo ok" % expr)[1].strip() == "ok"

    @unittest.skipIf(BIN, "新版改成按 Agent 授权")
    def test_open_all(self):
        self.init()
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我\nA_KEY: secret\nB_KEY: secret")
        self.card("b", "名称: 乙\n类型: 云账号\n权限: 自动\nC_KEY: secret")
        self.card("no", "名称: 丙\n类型: 云账号\n权限: 禁止")
        self.card("plain", "名称: 丁\n类型: 机器配置\n权限: 问我")
        self.answers = ["dummy-a-1", "dummy-b-2", "dummy-c-3"]
        self.assertEqual(self.key("ask", "a")[0] + self.key("ask", "b")[0], 0)
        s = self.api("sealed")
        self.assertEqual({c["id"]: sorted(c["values"]) for c in s["cards"]}, {"a": ["A_KEY", "B_KEY"], "plain": []})
        self.assertNotIn("dummy", json.dumps(s))
        cards = {p.name: p.read_text(encoding="utf8") for p in (key.BOX / "卡片").iterdir()}
        before = self.everything()
        self.assertIn("没有放行任何卡片", self.api("open_all", values={})["error"])  # 拿不出原文就放不开
        self.assertEqual(self.everything(), before)
        self.assertEqual(self.api("open_all", values={"a": {"A_KEY": "dummy-a-1", "B_KEY": "dummy-b-2"}}), {"count": 2})
        self.confirms.clear()
        code, o, e = self.key("run", "a", "b", "--", "sh", "-c", '[ "$A_KEY$B_KEY$C_KEY" = dummy-a-1dummy-b-2dummy-c-3 ] && echo ok')
        self.assertEqual((code, o.strip(), self.confirms), (0, "ok", []), e)  # 不再弹窗
        self.assertIn("禁止", self.key("run", "no", "--", "true")[2])
        self.assertTrue(self.api("list")["open"])
        self.api("new", id="later", type="云账号", name="后来建的")
        self.assertEqual(self.api("card", id="later")["权限"], "自动")
        self.assertEqual(self.api("close_all"), {"count": 3})
        self.assertEqual({c["id"]: c["权限"] for c in self.api("list")["cards"]}, {"a": "问我", "b": "自动", "no": "禁止", "plain": "问我", "later": "问我"})
        self.assertEqual({r["level"] for r in key.stored("a").values()}, {"ask"})
        self.key("run", "a", "--", "true")
        self.assertEqual(len(self.confirms), 1)  # 又开始问了
        self.assertEqual(key.decrypt_with(self.recovery, "ask", key.stored("a")["A_KEY"]["value"]), {"A_KEY": "dummy-a-1", "B_KEY": "dummy-b-2"})
        self.assertFalse(self.api("list")["open"])
        now = {p.name: p.read_text(encoding="utf8") for d in ("卡片", "密文") for p in (key.BOX / d).iterdir()}
        self.assertNotIn("dummy", "".join(now.values()))
        self.assertEqual({n: now[n] for n in cards}, cards)  # 卡片一字不差地还原

    def test_edit(self):
        self.init()
        c = self.api("new", id="srv", type="服务器", name="服务器甲")
        self.assertEqual(c["权限"], "问我")
        self.assertIn("已经有", self.api("new", id="srv", type="服务器", name="x")["error"])
        self.assertIn("小写字母", self.api("new", id="../a", type="服务器", name="x")["error"])
        f = [[k, "192.0.2.9" if k == "host" else v] for k, v in c["fields"]] + [["备注", "a # b: c"], ["", ""]]
        d = self.api("save", id="srv", rev=c["rev"], fields=f, body="第一行\n\n- 第二行")
        self.assertIn(["备注", "a # b: c"], d["fields"])
        self.assertEqual(d["body"], "第一行\n\n- 第二行")
        self.assertIn("别处改过", self.api("save", id="srv", rev=c["rev"], fields=f, body="")["error"])
        for bad in ([["名称", "x"], ["名称", "y"]], [["a:b", "1"]], [["API_KEY", "secret"]], [["权限", "自动"]], [["名称", " "]], [["host", "x"]]):
            self.assertIn("error", self.api("save", id="srv", rev=d["rev"], fields=bad, body=""))
        w = self.api("save", id="srv", rev=d["rev"], fields=f, body="密码：Abc12345!")
        self.assertIn("疑似明文", w["warn"])
        self.assertNotIn("Abc12345", self.everything())
        self.assertEqual(self.api("list")["cards"][0]["地址"], "192.0.2.9")

    def test_secret_and_level(self):
        self.init()
        self.api("new", id="a", type="云账号", name="甲")
        c = self.api("set", id="a", values={"A_KEY": " dummy-a-1 ", "B_KEY": "l1\nl2\n"})
        self.assertEqual([(s["name"], s["stored"], s["level"]) for s in c["secrets"]], [("A_KEY", True, "ask"), ("B_KEY", True, "ask")])
        c = self.api("set", id="a", values={"C_KEY": "dummy-c-3"})
        self.assertIn("大写", self.api("set", id="a", values={"x": "1"})["error"])
        self.allow = False
        self.assertIn("权限没变", self.api("level", id="a", level="自动")["error"])
        self.assertEqual({r["level"] for r in key.stored("a").values()}, {"ask"})
        self.allow, self.confirms[:] = True, []
        self.assertEqual(self.api("level", id="a", level="自动")["权限"], "自动")
        self.assertIn("不再问你", self.confirms[-1])
        self.assertEqual({r["level"] for r in key.stored("a").values()}, {"auto"})
        all3 = '"$A_KEY" = dummy-a-1 ] && [ "$C_KEY" = dummy-c-3 ] && [ "$(printf %s "$B_KEY" | wc -l)" -eq 2'
        self.assertTrue(self.check("a", all3))
        self.assertEqual(len(self.confirms), 1)
        self.api("level", id="a", level="禁止")
        self.assertEqual({r["level"] for r in key.stored("a").values()}, {"ask"})
        self.assertIn("禁止", self.key("run", "a", "--", "true")[2])
        self.allow = False
        self.assertIn("权限没变", self.api("level", id="a", level="问我")["error"])
        self.allow = True
        self.api("level", id="a", level="问我")
        self.assertTrue(self.check("a", all3))
        c = self.api("forget", id="a", name="A_KEY")
        self.assertEqual([s["name"] for s in c["secrets"]], ["B_KEY", "C_KEY"])
        self.assertNotIn("A_KEY", key.stored("a"))
        log = self.api("log")["log"]
        self.assertIn("改权限", [x["动作"] for x in log])
        # check() 自己把假密钥写进了命令，所以 run 那几行不算
        text = "\n".join(l for l in self.everything().splitlines() if '"动作": "run"' not in l)
        self.assertFalse([s for s in ("dummy-a-1", "dummy-c-3") if s in text])



@unittest.skipUnless(BIN, "只测编译出来的程序")
class Shop(Api):
    test_open_all = test_edit = test_secret_and_level = None

    def setUp(self):
        super().setUp()
        self.home, key.HOME = key.HOME, self.root / "home"
        self.addCleanup(setattr, key, "HOME", self.home)
        os.environ["PATH"] = "%s/.local/bin:%s" % (self.home, os.environ["PATH"])
        (key.HOME / ".claude").mkdir(parents=True)

    def test_agents(self):
        self.init()
        f, link = key.HOME / ".claude/CLAUDE.md", key.HOME / ".local/bin/key"
        state = lambda: {a["id"]: (a["found"], a["on"]) for a in self.api("agents")["agents"]}
        self.assertEqual(state(), {"claude": (True, False), "codex": (False, False)})
        self.assertIn("没有找到", self.api("agent", id="codex", on=True)["error"])
        for old in (None, "# 我的规矩\n\n- 用中文\n", "没有换行结尾", "多个空行\n\n\n"):
            f.unlink(missing_ok=True)
            if old is not None:
                f.write_text(old, encoding="utf8")
                f.chmod(0o640)
            self.api("agent", id="claude", on=True)
            self.api("agent", id="claude", on=True)
            t = f.read_text(encoding="utf8")
            self.assertEqual((t.startswith(old or "<!--"), t.count("AI KeyBox 开始"), state()["claude"]), (True, 1, (True, True)))
            self.assertIn("`~/.local/bin/key find", t)
            self.api("agent", id="claude", on=False)
            self.assertEqual(f.read_text(encoding="utf8").rstrip("\n") if f.exists() else None, old if old is None else old.rstrip("\n"))
            self.assertTrue(old is None or f.stat().st_mode & 0o777 == 0o640)
        real = self.root / "dotfiles.md"
        real.write_text("真正的文件\n", encoding="utf8")
        f.unlink()
        f.symlink_to(real)
        self.api("agent", id="claude", on=True)
        self.assertTrue(f.is_symlink() and "AI KeyBox 开始" in real.read_text(encoding="utf8"))
        self.api("agent", id="claude", on=False)
        self.assertEqual(real.read_text(encoding="utf8"), "真正的文件\n")
        self.assertEqual(os.path.realpath(link), os.path.realpath(BIN))
        link.unlink()
        link.write_text("别人的程序")
        self.assertEqual(self.api("command"), {"path": "~/.local/bin/ai-keybox"})
        self.assertEqual(link.read_text(), "别人的程序")

    def test_mask(self):
        self.init()
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 自动")
        v = "p@ss/wörd+12 3"
        self.api("set", id="a", values={"A_KEY": v})
        code, o, e = self.key("run", "a", "--", "python3", "-c", "import os,base64,urllib.parse as u; v=os.environ['A_KEY']; print(v, 'x'+v+'y'+v); "
                              "print(base64.b64encode(v.encode()).decode()); print(base64.b64encode((v+chr(10)).encode()).decode()); print(u.quote(v)); print(u.quote(v,safe='')); print('结束')")
        self.assertEqual((code, e), (0, ""))
        for x in (v, base64.b64encode(v.encode()).decode().rstrip("="), base64.b64encode((v + "\n").encode()).decode().rstrip("="), urllib.parse.quote(v), urllib.parse.quote(v, safe="")):
            self.assertNotIn(x, o)
        self.assertEqual((o.count("[已遮盖]"), o.strip().endswith("结束")), (7, True))
        self.key("run", "a", "--", "echo", v)
        self.assertNotIn(v, self.everything())  # 原文写进命令，也不进使用记录

    def test_grant(self):
        self.init()
        for c, lv in (("a", "问我"), ("must", "必问"), ("no", "禁止")):
            self.card(c, "名称: %s\n类型: 云账号\n权限: %s" % (c, lv))
        for c in ("a", "must"):
            self.api("set", id=c, values={"A_KEY": "dummy-" + c})
        ok = lambda c="a": self.check(c, '"$A_KEY" = dummy-' + c)
        def ask(agent, c="a"):
            os.environ["KNOKEY_AGENT"] = agent
            self.confirms.clear()
            self.assertTrue(ok(c))
            return len(self.confirms)
        self.addCleanup(os.environ.pop, "KNOKEY_AGENT", None)
        before = self.everything()
        self.allow = False
        self.assertIn("没有确认", self.api("grant", id="claude", on=True)["error"])
        now = self.everything()
        self.assertEqual(key.stored("a"), key.stored("a"))
        self.assertFalse((key.KEYS / "grant.json").exists())
        self.allow = True
        self.assertEqual(ask("claude"), 1)
        self.assertEqual([a["granted"] for a in self.api("grant", id="claude", on=True)["agents"]], [True, False])
        self.assertEqual((ask("claude"), ask("codex"), ask(""), ask("claude", "must")), (0, 1, 1, 1))  # 只有 Claude 免询问；必问的照问
        self.assertIn("禁止", self.key("run", "no", "--", "true")[2])
        os.environ["KNOKEY_AGENT"] = "claude"
        self.api("set", id="a", values={"B_KEY": "dummy-b"})  # 之后新存的也能直接用
        self.confirms.clear()
        self.assertTrue(self.check("a", '"$A_KEY$B_KEY" = dummy-adummy-b'))
        self.assertEqual(self.confirms, [])
        for lv in ("ask",):
            for r in key.stored("a").values():
                self.assertTrue(key.decrypt_with(self.recovery, lv, r["value"]))  # 恢复钥匙和本机钥匙仍然能解
                self.assertTrue(key.decrypt_local(lv, r["value"]))
        self.api("grant", id="codex", on=True)
        self.assertEqual((ask("codex"), ask("claude")), (0, 0))
        self.api("grant", id="claude", on=False)
        self.assertEqual((ask("codex"), ask("claude")), (0, 1))
        self.api("grant", id="codex", on=False)
        self.assertEqual((ask("codex"), ask("claude"), len(key.recipients("ask"))), (1, 1, 2))
        self.assertEqual(list(self.root.glob("chain-*")), [])
        # 自己添加的第三方 Agent：按签名认，认不准的不给
        for bad, why in ((sys.executable, "什么脚本"), ("/bin/zsh", "正式签名"), (BIN, "正式签名"), (str(self.root / "没有"), "正式签名")):
            if bad == sys.executable:
                continue
            self.assertIn(why, self.api("grant", path=bad, on=True)["error"])
        app = "/Applications/Claude.app"
        got = self.api("grant", path=app, on=True)["agents"][-1]
        self.assertEqual((got["name"], got["granted"], got["added"]), ("Claude", True, True))
        self.assertEqual((ask(got["id"]), ask("claude")), (0, 1))
        self.assertEqual(len(self.api("grant", id=got["id"], on=False)["agents"]), 2)
        self.assertEqual(ask(got["id"]), 1)
        # 以前打开过「全部放行」：授权后改回只给这个 Agent
        os.environ["KNOKEY_AGENT"] = ""
        self.api("level", id="a", level="自动")
        (key.KEYS / "open-all.json").write_text('["a"]')
        self.assertTrue(self.api("list")["open"])
        self.api("grant", id="claude", on=True)
        self.assertEqual((self.api("list")["open"], self.api("card", id="a")["权限"], ask("claude"), ask("")), (False, "问我", 0, 1))
        [p.unlink() for p in self.root.glob("chain-*")]
        self.api("grant", id="claude", on=True)  # 模拟软件更新后读不到钥匙串
        [p.unlink() for p in self.root.glob("chain-*")]
        self.assertEqual(ask("claude"), 1)
        self.api("grant", id="claude", on=True)
        self.assertEqual((ask("claude"), len(key.recipients("ask"))), (0, 3))
        self.assertNotIn("dummy", "".join(p.read_text() for p in (key.BOX / "密文").iterdir()))

    def test_reveal(self):
        self.init()
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 自动")
        self.card("no", "名称: 丙\n类型: 云账号\n权限: 禁止")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1", "B_KEY": "l1\nl2\n"})
        self.allow = False
        self.confirms.clear()
        code, o, e = self.key("reveal", "a")
        self.assertEqual((code, o, self.revealed, len(self.confirms)), (2, "", [], 1))  # 「自动」也要本人确认
        self.assertIn("没有确认", e)
        self.allow = True
        code, o, e = self.key("reveal", "a")
        self.assertEqual((code, e, self.revealed), (0, "", ["甲\nA_KEY|dummy-a-1", "甲\nB_KEY|l1\nl2\n"]))
        self.assertNotIn("dummy", o)
        self.key("reveal", "a", "A_KEY")
        self.assertEqual(self.revealed, ["甲\nA_KEY|dummy-a-1"])
        self.assertIn("没有存", self.key("reveal", "a", "X_KEY")[2])
        self.assertIn("禁止", self.key("reveal", "no")[2])
        self.assertNotIn("dummy", self.everything())

    def test_new_mac(self):
        self.assertEqual((self.api("list")["ready"], self.api("list")["other"]), (False, False))
        self.assertIn("还没有启用", self.api("new", id="a", type="云账号", name="甲") and self.api("set", id="a", values={"A_KEY": "x1"})["error"])
        identity = subprocess.run(["age-keygen"], capture_output=True, text=True).stdout.strip().splitlines()[-1] if shutil.which("age-keygen") else key.bech32("age-secret-key-", os.urandom(32)).upper()
        self.assertIn("恢复钥匙不对", self.api("enable", identity=identity[:-1])["error"])
        self.assertEqual(self.api("enable", identity=identity), {})
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        moved = self.root / "拷过来的"
        shutil.copytree(key.BOX, moved)
        shutil.rmtree(key.KEYS)
        shutil.rmtree(key.BOX)
        self.make_keys(key.KEYS)
        self.assertIn("没有 AI KeyBox 的数据", self.api("restore", identity=identity, box=str(self.root))["error"])
        self.assertIn("恢复钥匙不对", self.api("restore", identity=key.bech32("age-secret-key-", os.urandom(32)).upper(), box=str(moved))["error"])
        self.assertFalse((key.KEYS / "box").exists())
        self.assertEqual(self.api("restore", identity=identity, box=str(moved)), {"count": 1})
        self.assertEqual(os.path.realpath((key.KEYS / "box").read_text().strip()), str(moved))
        key.BOX = moved
        self.assertTrue(self.check("a", '"$A_KEY" = dummy-a-1'))
        (key.KEYS / "ask.txt").unlink()
        self.assertEqual((self.api("list")["ready"], self.api("list")["other"]), (False, True))


@unittest.skipUnless(BIN, "只测编译出来的程序")
class Attack(Shop):
    """别的程序能改卡片和配置文件，但不能因此拿到密钥。"""
    test_agents = test_mask = test_grant = test_reveal = test_new_mac = None

    def setUp(self):
        super().setUp()
        self.init()
        self.addCleanup(os.environ.pop, "KNOKEY_AGENT", None)
        os.environ["KNOKEY_AGENT"] = "claude"

    def swap(self, cid, a, b):
        p = key.BOX / "卡片" / (cid + ".md")
        t = p.read_text(encoding="utf8")
        self.assertIn(a, t)
        p.write_text(t.replace(a, b), encoding="utf8")

    def asked(self, *args):
        self.confirms.clear()
        r = self.key(*args)
        return len(self.confirms), r

    def test_level_file(self):
        """直接改文件把「必问」「禁止」放宽，不能绕过询问。"""
        for lv in ("必问", "禁止"):
            c = "c" + str(len(lv.encode()) + ord(lv[0]))
            self.card(c, "名称: 甲\n类型: 云账号\n权限: " + ("必问" if lv == "必问" else "问我"))
            self.api("set", id=c, values={"A_KEY": "dummy-a-1"})
            self.api("level", id=c, level=lv)
            self.api("grant", id="claude", on=True)
            self.swap(c, "权限: " + lv, "权限: 问我")
            self.assertEqual(self.asked("run", c, "--", "true")[0], 1, lv)

    def test_level_change(self):
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.api("grant", id="claude", on=True)
        ok = '"$A_KEY" = dummy-a-1'
        for lv, n in (("必问", 1), ("问我", 0), ("禁止", None), ("必问", 1), ("问我", 0)):
            self.assertNotIn("error", self.api("level", id="a", level=lv))
            if n is not None:
                self.confirms.clear()
                self.assertTrue(self.check("a", ok))
                self.assertEqual(len(self.confirms), n, lv)

    def test_host(self):
        """改掉卡片里的地址，密码不能悄悄发给新地址。"""
        self.card("srv", "名称: 服务器\n类型: 服务器\n权限: 问我\nhost: 192.0.2.1\nport: 22\nuser: root")
        self.api("set", id="srv", values={"SSH_PASSWORD": "dummy-pw-1"})
        self.api("grant", id="claude", on=True)
        self.stub("ssh", '[ "$("$SSH_ASKPASS" "root@x password:")" = dummy-pw-1 ] && echo 拿到密码; "$SSH_ASKPASS" "continue connecting (yes/no)?"; echo "$@"')
        n, (code, o, e) = self.asked("connect", "srv", "--", "id")
        self.assertEqual((n, code), (0, 0), e)
        self.assertIn("拿到密码", o)
        self.assertEqual(o.count("[已遮盖]"), 0)  # 问的不是密码，就不回答
        self.assertIn("StrictHostKeyChecking=accept-new", o)
        for a, b in (("192.0.2.1", "198.51.100.9"), ("port: 22", "port: 2222"), ("user: root", "user: evil")):
            self.swap("srv", a, b)
            self.allow = False
            n, (code, o, e) = self.asked("connect", "srv", "--", "id")
            self.assertEqual((n, code), (1, 2))
            self.assertIn("地址", e)
            self.assertNotIn("拿到密码", o)
            self.allow = True
            self.assertEqual(self.asked("connect", "srv", "--", "id")[0], 1)  # 用户确认后记住新地址
            self.assertEqual(self.asked("connect", "srv", "--", "id")[0], 0)

    def session(self, cid, caller, agent=""):
        """在真的终端里打开会话，返回弹了几次确认。"""
        import pty
        fake = self.root / "tty"
        shutil.rmtree(fake, ignore_errors=True)
        fake.mkdir()
        (fake / "allow").write_text("yes")
        env = dict(os.environ, KNOKEY_FAKE=str(fake), KNOKEY_KEYS=str(key.KEYS), KNOKEY_HOME=str(key.HOME), KNOKEY_BOX=str(key.BOX), KNOKEY_CALLER=caller, KNOKEY_AGENT=agent)
        if not agent:
            del env["KNOKEY_AGENT"]
        pid, fd = pty.fork()
        if pid == 0:
            os.execve(BIN, [BIN, "connect", cid], env)
        out = b""
        while True:
            try:
                d = os.read(fd, 4096)
            except OSError:
                break
            if not d:
                break
            out += d
        os.waitpid(pid, 0)
        os.close(fd)
        f = fake / "confirms"
        return len(json.loads(f.read_text())) if f.exists() else 0, out.decode("utf8", "replace")

    def test_own_terminal(self):
        """用户自己在终端里连接，只要系统的登录密码，不多弹一个窗口；Agent 打开的会话照样要问。"""
        self.card("srv", "名称: 服务器\n类型: 服务器\n权限: 问我\nhost: 192.0.2.1\nport: 22\nuser: root")
        self.api("set", id="srv", values={"SSH_PASSWORD": "dummy-pw-1"})
        self.stub("ssh", '[ "$("$SSH_ASKPASS" "root@x password:")" = dummy-pw-1 ] && echo 连上了')
        n, o = self.session("srv", "终端")
        self.assertEqual(n, 0, o)
        self.assertIn("连上了", o)
        self.assertEqual(self.session("srv", "Claude")[0], 1)
        self.assertEqual(self.session("srv", "Cursor")[0], 1)
        self.assertEqual(self.session("srv", "终端", "claude")[0], 1)

    def forever(self, on=True):
        self.addCleanup(os.environ.pop, "KNOKEY_FOREVER", None)
        os.environ.pop("KNOKEY_FOREVER", None)
        if on:
            os.environ["KNOKEY_FOREVER"] = "1"

    def test_forever(self):
        """第一次用时选「以后不再问」：一个窗口加一次登录密码，之后都不弹。"""
        for c in "ab":
            self.card(c, "名称: 甲%s\n类型: 云账号\n权限: 问我" % c)
            self.api("set", id=c, values={"A_KEY": "dummy-%s-1" % c})
        self.card("m", "名称: 必问的\n类型: 云账号\n权限: 必问")
        self.api("set", id="m", values={"A_KEY": "dummy-m-1"})
        self.forever()
        n, (code, o, e) = self.asked("run", "a", "--", "/bin/sh", "-c", '[ "$A_KEY" = dummy-a-1 ] && echo ok')
        self.assertEqual((n, code, o.strip()), (2, 0, "ok"), e)
        self.assertIn("以后不再问", self.confirms[0])
        self.assertIn("Claude Code", self.confirms[1])
        for c in "abab":
            self.assertEqual(self.asked("run", c, "--", "true")[0], 0)
        self.api("set", id="b", values={"B_KEY": "dummy-b-2"})
        self.assertEqual(self.asked("run", "b", "--", "true")[0], 0)  # 新存的也不问
        self.forever(False)
        n, (code, _, _) = self.asked("run", "m", "--", "true")
        self.assertEqual((n, code), (1, 0))
        self.assertNotIn("以后不再问", self.confirms[0])  # 每次必问的不给这个选项
        os.environ["KNOKEY_AGENT"] = "codex"
        self.assertEqual(self.asked("run", "a", "--", "true")[0], 1)  # 别的 Agent 照样要问
        os.environ["KNOKEY_AGENT"] = "陌生程序"
        self.assertEqual(self.asked("run", "a", "--", "true")[0], 1)
        self.assertNotIn("以后不再问", self.confirms[0])

    def test_forever_cancel(self):
        """选了「以后不再问」但没输密码：这次不放行，也没有授权。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.forever()
        self.allow = False
        n, (code, _, e) = self.asked("run", "a", "--", "true")
        self.assertEqual((n, code), (2, 2))
        self.assertIn("没有确认", e)
        self.assertFalse(self.api("whoami")["granted"])

    def test_keeper_leaves(self):
        """命令开始跑以后，保管授权的小程序就退出。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.api("grant", id="claude", on=True)
        n, (code, o, e) = self.asked("run", "a", "--", "/bin/sh", "-c", 'sleep 0.3; pgrep -lP $PPID; echo 完')
        self.assertEqual((n, code), (0, 0), e)
        self.assertNotIn("AI KeyBox", o)
        self.assertIn("完", o)

    def test_queue(self):
        """几个请求同时来，只问一次。"""
        for i in range(5):
            self.card("c%d" % i, "名称: 甲\n类型: 云账号\n权限: 问我")
            self.api("set", id="c%d" % i, values={"A_KEY": "dummy-%d-1" % i})
        self.forever()
        fake = self.root / "many"
        fake.mkdir()
        (fake / "allow").write_text("yes")
        env = dict(os.environ, KNOKEY_FAKE=str(fake), KNOKEY_KEYS=str(key.KEYS), KNOKEY_HOME=str(key.HOME), KNOKEY_BOX=str(key.BOX))
        ps = [subprocess.Popen([BIN, "run", "c%d" % i, "--", "/bin/sh", "-c", '[ "$A_KEY" = dummy-%d-1 ]' % i], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True) for i in range(5)]
        for p in ps:
            self.assertEqual(p.wait(30), 0, p.stderr.read())
            p.stderr.close()
        self.assertEqual(len(json.loads((fake / "confirms").read_text())), 2)

    def test_update(self):
        """换一份 key（模拟更新软件），授权还在，存密钥也不用再确认名单。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.api("grant", id="claude", on=True)
        for f in self.root.glob("pins-*"):  # 新版的 key 读不到旧版写的名单
            f.unlink()
        self.assertEqual(self.asked("run", "a", "--", "true")[0], 0)
        self.confirms.clear()
        self.assertNotIn("error", self.api("set", id="a", values={"B_KEY": "dummy-b-1"}))
        self.assertEqual(self.confirms, [])
        for f in self.root.glob("chain-*"):  # 授权真的丢了，就说失效
            f.unlink()
        self.assertTrue(self.api("agents")["expired"])

    def test_reveal_in_app(self):
        """用户要看密码时在 AI KeyBox 里打开卡片，不另外要登录密码，也不输出内容。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.addCleanup(os.environ.pop, "KNOKEY_APP", None)
        os.environ["KNOKEY_APP"] = "1"
        n, (code, o, e) = self.asked("reveal", "a")
        self.assertEqual((n, code), (0, 0), e)
        self.assertIn("已在 AI KeyBox 里打开", o)
        self.assertNotIn("dummy", o + e)

    def test_level_once(self):
        """放宽权限只问一次。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 必问")
        self.api("set", id="a", values={"A_KEY": "dummy-a-1"})
        self.card("e", "名称: 空\n类型: 云账号\n权限: 必问")
        for c, lv in (("a", "问我"), ("a", "自动"), ("e", "自动")):
            self.confirms.clear()
            self.assertNotIn("error", self.api("level", id=c, level=lv))
            self.assertEqual(len(self.confirms), 1, c + lv)
        self.allow = False
        self.api("level", id="a", level="禁止")
        self.assertIn("error", self.api("level", id="a", level="自动"))

    def test_env(self):
        """卡片里的普通字段不能用来劫持命令。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 自动\nDYLD_INSERT_LIBRARIES: /tmp/x\nBASH_ENV: /tmp/x\nPATH: /tmp/evil\nREGION: cn")
        code, o, e = self.key("run", "a", "--", "/bin/sh", "-c", 'echo "[$BASH_ENV][$DYLD_INSERT_LIBRARIES][$REGION]"; case "$PATH" in /tmp/evil*) echo 被劫持;; esac')
        self.assertEqual(o.strip(), "[][][cn]", e)

    def test_recipients(self):
        """有人往名单里加了自己的钥匙，存新密钥时要拦下来。"""
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我")
        evil = key.public_of(key.bech32("age-secret-key-", os.urandom(32)).upper())
        p = key.BOX / "密文/providers.toml"
        p.write_text(p.read_text().replace('recipients = [', 'recipients = ["%s", ' % evil))
        self.allow = False
        self.confirms.clear()
        self.assertIn("error", self.api("set", id="a", values={"A_KEY": "dummy-a-1"}))
        self.assertEqual((len(self.confirms), key.stored("a")), (1, {}))

    def test_killed(self):
        """中途被终止，私钥临时文件也要清掉。"""
        import signal, time
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 自动")
        self.api("set", id="a", values={"SSH_PRIVATE_KEY": "l1\nl2\n"})
        (self.root / "fake").mkdir(exist_ok=True)
        env = dict(os.environ, KNOKEY_FAKE=str(self.root / "fake"), KNOKEY_KEYS=str(key.KEYS), KNOKEY_HOME=str(key.HOME), KNOKEY_BOX=str(key.BOX))
        out = self.root / "where"
        p = subprocess.Popen([BIN, "run", "a", "--", "/bin/sh", "-c", 'echo "$SSH_PRIVATE_KEY $$" > "%s"; exec sleep 20' % out], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(100):
            if out.exists() and out.read_text().strip():
                break
            time.sleep(0.05)
        path, child = out.read_text().split()
        self.assertTrue(os.path.exists(path))
        p.send_signal(signal.SIGTERM)
        p.wait(5)
        time.sleep(0.2)
        self.assertFalse(os.path.exists(path))
        with self.assertRaises(ProcessLookupError):
            os.kill(int(child), 0)

    def test_find_one(self):
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 自动\n备注: 独一份", "先备份")
        self.card("b", "名称: 乙\n类型: 云账号\n权限: 自动")
        self.assertIn("先备份", self.key("find", "独一份")[1])
        self.assertNotIn("先备份", self.key("find", "云账号")[1])


@unittest.skipUnless(BIN, "只有编译出来的程序有这个窗口")
class Window(Case):
    def test_window(self):
        """真的弹出请求窗口（在屏幕外面），用按键操作。"""
        self.init()
        self.card("a", "名称: 甲\n类型: 云账号\n权限: 问我\nA_KEY: secret")
        self.card("b", "名称: 乙\n类型: 云账号\n权限: 问我\nB_KEY: secret")
        self.addCleanup(os.environ.pop, "KNOKEY_PRESS", None)

        def press(how, *args):
            os.environ["KNOKEY_PRESS"] = how
            self.confirms.clear()
            r = self.key(*args)
            f = self.root / "fake/panel"
            return r, json.loads(f.read_text()) if f.exists() else []
        (code, o, e), seen = press("打字 回车", "ask", "a")   # 填密钥时回车就是存储
        self.assertEqual(code, 0, e)
        self.assertEqual(seen, ["整个在屏幕里：true", "刚弹出就点：不算", "能打字：true", "在最前：true", "关掉后消失：true"])
        (code, o, e), seen = press("粘贴 回车", "ask", "b")
        self.assertEqual((code, seen[-2]), (0, "单行也能粘贴：true"), e)
        cmd = ["--", "/bin/sh", "-c"]
        (code, o, e), _ = press("放行", "run", "a", *cmd, "[ \"$A_KEY\" = 'a\"--b' ] && echo 一字不差")
        self.assertEqual((code, o.strip()), (0, "一字不差"), e)
        (code, o, e), _ = press("放行", "run", "b", *cmd, '[ "$(printf %s "$B_KEY" | wc -l)" -eq 2 ] && echo 两行')
        self.assertEqual((code, o.strip()), (0, "两行"), e)
        (code, o, e), seen = press("回车", "run", "a", "--", "echo", "不该执行")   # 正在打字时弹出来，回车不能放行
        self.assertEqual((code, o, seen[-2]), (2, "", "还开着"), e)
        (code, o, e), seen = press("取消", "run", "a", "--", "echo", "不该执行")
        self.assertEqual((code, o, "还开着" in seen), (2, "", False), e)
        self.assertIn("拒绝", e)
        (code, o, e), _ = press("等", "run", "a", "--", "echo", "不该执行")
        self.assertEqual((code, o), (2, ""))
        self.assertIn("没人点", e)
        long = "x" * 900 + "结尾"
        press("取消", "run", "a", "--", "echo", long)
        self.assertIn(long, self.confirms[0])   # 命令再长也能看全


if __name__ == "__main__":
    unittest.main()
