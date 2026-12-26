#!/usr/bin/python3
"""全部用假数据和临时目录，不碰真实密文，不弹窗。运行：python3 test_key.py"""
import contextlib, importlib.util, io, json, os, re, subprocess, sys, tempfile, unittest
from pathlib import Path

sys.dont_write_bytecode = True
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
        self.recovery = None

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
        o, e = Out(), Out()
        with contextlib.redirect_stdout(o), contextlib.redirect_stderr(e):
            code = key.main(list(args))
        return code, o.getvalue(), e.getvalue()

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
        self.stub("ssh", '[ -n "$SSH_ASKPASS" ] && [ "$("$SSH_ASKPASS")" = dummy-pw-1 ] && echo 密码对\n'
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
        """Knokey 直接放在用户目录下时，导入后不扫整个用户目录。"""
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
        try:
            self.assertIn("不一致", self.key("import", self.plan(self.ITEMS[0]), "--apply")[2])
        finally:
            key.decrypt_with = real
        self.assertEqual((self.note.read_bytes(), key.stored("web")), (self.raw, {}))
        # 加密期间别处改了笔记：密钥存好，笔记不写
        real, changed = key.save_secrets, self.raw + "新的一行\n".encode("utf8")
        key.save_secrets = lambda *a, **k: (real(*a, **k), self.note.write_bytes(changed))
        try:
            self.assertIn("刚被别处改过", self.key("import", self.plan(self.ITEMS[0]), "--apply")[2])
        finally:
            key.save_secrets = real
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


if __name__ == "__main__":
    unittest.main()
