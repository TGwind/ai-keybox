# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
"""英文界面的测试，只测编译出来的程序。用法：KNOKEY_BIN=…/Contents/Helpers/key python3 cli/test_english.py"""
import json, os, re, shutil, unittest
from pathlib import Path
import test_key
from test_key import Api, BIN, key

CJK = re.compile("[\u3000-\u303f\u4e00-\u9fff\uff00-\uffef]")


@unittest.skipUnless(BIN, "只测编译出来的程序")
class English(Api):
    test_open_all = test_edit = test_secret_and_level = None

    def setUp(self):
        super().setUp()
        self.home, key.HOME = key.HOME, self.root / "home"
        self.addCleanup(setattr, key, "HOME", self.home)
        (key.HOME / ".claude").mkdir(parents=True)
        self.lang("en")

    def lang(self, l):
        os.environ["KNOKEY_LANG"] = l
        self.addCleanup(os.environ.pop, "KNOKEY_LANG", None)

    def ok(self, *args, code=0):
        c, o, e = self.key(*args)
        self.assertEqual(c, code, o + e)
        self.assertIsNone(CJK.search(o + e), o + e)
        return o + e

    def asked(self):
        for t in self.confirms + self.shown:
            self.assertIsNone(CJK.search(t), t)
        t, self.confirms[:], self.shown[:] = "\n".join(self.confirms + self.shown), [], []
        return t

    def names(self):
        return sorted(p.name for p in key.BOX.iterdir() if not p.name.startswith("."))

    def test_all(self):
        """从头用一遍，全程没有中文。"""
        self.assertIn("Setup complete", self.ok("init"))
        self.assertEqual(self.names(), ["cards", "secrets", "usage.log"])
        self.assertEqual((key.BOX / ".gitignore").read_text().split(), ["usage.log", "secrets/tmp*", ".DS_Store"])
        self.assertIn("key find", self.ok())
        for kind in "server machine environment database cloud webhook login".split():
            self.assertIn("Created", self.ok("new", "t-" + kind, kind, "Test " + kind))
            t = (key.BOX / "cards" / ("t-%s.md" % kind)).read_text()
            self.assertIn("\ntype: %s\nenv: \nowner: personal\npermission: ask\n" % kind, t)
            self.assertIsNone(CJK.search(t), t)
        self.assertIn("server machine", self.ok("new", "x", "nothing", "X", code=2))
        self.answers[:] = ["dummy-hook-1"]
        self.assertIn("Stored: WEBHOOK_URL (permission: ask)", self.ok("ask", "t-webhook", "--why", "alerts"))
        self.assertIn("Stated reason: alerts", self.asked())
        self.assertIn("missing: DB_PASSWORD", self.ok("find", "database"))
        self.assertIn("Nothing found", self.ok("find", "zzz", code=1))
        row = json.loads(self.ok("find", "webhook", "--json"))[0]
        self.assertEqual((row["name"], row["type"], row["permission"], row["missing"]), ("Test webhook", "webhook", "ask", []))
        one = json.loads(self.ok("show", "t-webhook", "--json"))
        self.assertEqual((one["fields"]["type"], one["fields"]["owner"], sorted(one)), ("webhook", "personal", ["fields", "notes"]))
        self.assertIn("stored, not readable", self.ok("show", "t-webhook"))
        self.assertIn("[masked]", self.ok("run", "t-webhook", "--", "sh", "-c", 'echo "$WEBHOOK_URL"'))
        self.assertIn("wants to use a secret\nTest webhook", self.asked())
        self.allow = False
        self.assertIn("denied", self.ok("run", "t-webhook", "--", "true", code=2))
        self.allow = None
        self.assertIn("5 minutes", self.ok("run", "t-webhook", "--", "true", code=2))
        self.allow = True
        self.assertIn("No such card", self.ok("show", "nope", code=2))
        self.assertIn("No such command", self.ok("nope", code=2))
        self.assertIn("has no host", self.ok("connect", "t-cloud", "--", "true", code=2))
        self.ok("reveal", "t-webhook")
        note = self.root / "note.md"
        note.write_text("# A\npassword: Abc12345!\n")
        self.assertIn("1 possible plaintext secret in 1 file.", self.ok("scan", str(note), code=1))
        self.asked()
        self.assertIsNone(CJK.search((key.BOX / "usage.log").read_text()), "使用记录里有中文")
        # 软件读到的还是内部的词
        log = self.api("log")["log"]
        self.assertTrue({"被拒绝", "没人点", "弹窗显示"} <= {x["动作"] for x in log})
        self.assertEqual({tuple(sorted(x)) for x in log}, {tuple(sorted(("时间", "谁", "动作", "卡片", "详情")))})

    def test_edit(self):
        self.ok("init")
        self.api("new", id="srv", type="服务器", name="Web")
        c = self.api("card", id="srv")
        self.assertEqual((dict(c["fields"])["类型"], c["权限"]), ("服务器", "问我"))
        f = [[k, {"host": "192.0.2.9", "user": "root", "归属": "公司"}.get(k, v)] for k, v in c["fields"]] + [["note", "a # b: c"]]
        d = self.api("save", id="srv", rev=c["rev"], fields=f, body="Hello")
        t = (key.BOX / "cards/srv.md").read_text()
        self.assertIn("\ntype: server\n", t); self.assertIn("\nowner: company\n", t); self.assertIn("\nnote: a # b: c\n", t)
        self.assertEqual(d["fields"], self.api("card", id="srv")["fields"])
        self.assertIn("Duplicate", self.api("save", id="srv", rev=d["rev"], fields=f + [["name", "x"]], body="")["error"])
        self.assertIn("just changed", self.api("save", id="srv", rev=c["rev"], fields=f, body="")["error"])
        self.assertIn("plaintext", self.api("save", id="srv", rev=d["rev"], fields=f, body="password: Abc12345!")["warn"])
        self.api("level", id="srv", level="必问")
        self.assertIn("\npermission: always-ask\n", (key.BOX / "cards/srv.md").read_text())
        self.asked()

    def test_switch(self):
        """中文建的数据换成英文照常用，写回去还是中文；反过来也一样。存密码时记下的地址不受语言影响。"""
        stub = 'test "$SSH_ASKPASS_REQUIRE" = force && "$SSH_ASKPASS" "root@x password:"\n'
        self.stub("ssh", stub)
        for first, other, folder, kind, line in (("zh", "en", "卡片", "服务器", "权限: 问我"), ("en", "zh", "cards", "server", "permission: ask")):
            with self.subTest(first):
                for d in (key.BOX, key.KEYS):
                    shutil.rmtree(d, ignore_errors=True)
                self.make_keys(key.KEYS); self.answers.clear()
                self.lang(first); self.init()
                self.assertEqual(self.key("new", "srv", kind, "Web")[0], 0)
                p = key.BOX / folder / "srv.md"
                p.write_text(p.read_text().replace("host: ", "host: 192.0.2.9").replace("user: ", "user: root"))
                self.api("set", id="srv", values={"SSH_PASSWORD": "dummy-ssh-1"})
                before = p.read_text()
                self.lang(other); self.confirms.clear()
                code, o, e = self.key("connect", "srv", "--", "true")
                self.assertEqual((code, len(self.confirms)), (0, 1), o + e)   # 只问一次使用，不说地址变了
                self.assertIn("[masked]" if other == "en" else "[已遮盖]", o)
                self.api("set", id="srv", values={"B_KEY": "dummy-b"})
                self.assertEqual(p.read_text().replace("B_KEY: secret\n", ""), before)
                self.assertIn(line, p.read_text())
                self.assertEqual(len(self.names()), 3)
                self.assertEqual(self.key("new", "two", "服务器" if other == "zh" else "server", "Two")[0], 0)
                self.assertTrue((key.BOX / folder / "two.md").exists())
                p.write_text(p.read_text().replace("192.0.2.9", "192.0.2.66"))
                self.confirms.clear(); self.key("connect", "srv", "--", "true")
                self.assertEqual(len(self.confirms), 2)   # 一次使用，一次地址变了
                said = self.confirms[1]
                self.assertIn("192.0.2.66", said)
                self.assertIn("has changed since" if other == "en" else "地址和存密码时不一样", said)
                if other == "en":
                    self.assertIsNone(CJK.search(said), said)

    def test_old_log(self):
        """中文的数据文件夹里，记录照旧用中文写。"""
        self.lang("zh"); self.init(); self.lang("en")
        self.api("new", id="a", type="云账号", name="A")
        self.assertIn('"动作": "新建"', (key.BOX / "使用记录.log").read_text())
        self.assertEqual(self.api("log")["log"][0]["动作"], "新建")

    def test_import(self):
        self.ok("init"); self.ok("new", "a", "cloud", "A")
        n = self.root / "n.md"; n.write_text("# X\ntoken = dummy-tok-123456\n")
        plan = self.root / "plan.json"
        plan.write_text(json.dumps([{"note": str(n), "card": "a", "variable": "A_TOKEN", "regex": r"token = (\S+)"}]))
        self.assertIn("Nothing was changed", self.ok("import", str(plan)))
        self.ok("import", str(plan), "--apply")
        self.assertNotIn("dummy-tok", n.read_text()); self.assertIn("see `key show a`", n.read_text())

    def test_agents(self):
        """换语言后，说明换成新语言的，不会写两份，也能干净地拿掉。"""
        md = key.HOME / ".claude/CLAUDE.md"
        md.write_text("# Mine\n")
        self.lang("zh"); self.api("agent", id="claude", on=True)
        self.assertIn("连接信息和密钥", md.read_text())
        self.lang("en"); self.assertTrue(self.api("agents")["agents"][0]["on"])
        self.api("agent", id="claude", on=True)
        self.assertIsNone(CJK.search(md.read_text())); self.assertEqual(md.read_text().count("AI KeyBox start"), 1)
        self.api("agent", id="claude", on=False)
        self.assertEqual(md.read_text(), "# Mine\n")

    def test_choice(self):
        """软件里选的语言，命令也跟着用。"""
        os.environ.pop("KNOKEY_LANG")
        for l, word in (("en", "Nothing found"), ("zh", "没有找到")):
            (key.KEYS / "lang").write_text(l)
            self.assertIn(word, "".join(map(str, self.key("find", "zzz"))))


if __name__ == "__main__":
    unittest.main(verbosity=1)
