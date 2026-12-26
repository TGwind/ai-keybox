#!/usr/bin/python3 -I
"""自检用：让 key.py 改用临时目录和假数据，不碰真实密文，不弹窗。"""
import importlib.util, io, json, os, subprocess, sys
from contextlib import redirect_stdout
from pathlib import Path
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location("key", str(Path(__file__).resolve().parent.parent / "cli/key.py"))
key = importlib.util.module_from_spec(s); s.loader.exec_module(key)
key.BOX = Path(os.environ["KNOKEY_BOX"]); key.KEYS = key.BOX.parent / "keys"
assert key.BOX.parts[1] in ("var", "private", "tmp"), "只能用临时目录"
key.dlg_confirm = lambda t: not (key.BOX.parent / "deny").exists()

def api(op, **q):
    old, sys.stdin, o = sys.stdin, io.StringIO(json.dumps(q)), io.StringIO()
    with redirect_stdout(o): key.main(["api", op])
    sys.stdin = old
    d = json.loads(o.getvalue()); assert "error" not in d, d
    return d

if sys.argv[1:] == ["fixture"]:
    key.KEYS.mkdir(parents=True)
    for lv in ("auto", "ask"):
        subprocess.run(["age-plugin-se", "keygen", "--access-control=none", "-o", str(key.KEYS / (lv + ".txt"))], check=True, capture_output=True, env=key.fnox_env())
    got = []
    key.dlg_show = lambda t, v: got.append(v) or True
    key.dlg_secret = lambda t: got[0]
    with redirect_stdout(io.StringIO()): assert key.main(["init"]) == 0
    for cid, kind, name, own, vals, body in (
        ("demo-server", "服务器", "示例生产服务器", "公司", {"host": "192.0.2.10", "user": "root"}, "跑示例网站和数据库。\n\n- 改配置前先备份\n- 重启服务会断线约 10 秒"),
        ("demo-db", "数据库", "示例业务数据库", "公司", {"host": "db-example-very-long-hostname.internal.example.com"}, "只读账号，查报表用。"),
        ("demo-cloud", "云账号", "示例云账号", "个人", {}, "域名解析用。"),
        ("demo-web", "网页账号", "示例网页账号", "个人", {}, "每月导一次账单。")):
        c = api("new", id=cid, type=kind, name=name)
        api("save", id=cid, rev=c["rev"], body=body, fields=[[k, own if k == "归属" else "生产" if k == "环境" else vals.get(k, v)] for k, v in c["fields"]])
    api("set", id="demo-server", values={"SSH_PASSWORD": "dummy-ssh-1"})
    api("set", id="demo-db", values={"DB_PASSWORD": "dummy-db-2"})
    api("set", id="demo-cloud", values={"ACCESS_KEY_ID": "dummy-id-3", "ACCESS_KEY_SECRET": "dummy-secret-4"})
    api("level", id="demo-cloud", level="自动")
    p = key.BOX / "卡片/demo-web.md"
    p.write_text(p.read_text(encoding="utf8").replace("\n---\n\n", "\nWEB_PASSWORD: secret\n---\n\n", 1), encoding="utf8")
else:
    sys.exit(key.main(sys.argv[1:]))
