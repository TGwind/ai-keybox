# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
"""新旧两套加密互相解。全部是假数据和临时钥匙。用法：python3 cli/test_cross.py <core/Age.swift 和 core/agetest.swift 编译出的程序>"""
import base64,importlib.util,json,os,subprocess,sys,tempfile
from pathlib import Path
sys.dont_write_bytecode=True
s=importlib.util.spec_from_file_location("key",os.path.join(os.path.dirname(os.path.abspath(__file__)),"key.py")); key=importlib.util.module_from_spec(s); s.loader.exec_module(key)
T=os.path.abspath(sys.argv[1])
def t(*a,i=b""): return subprocess.run([T,*a],input=i,capture_output=True)
root=Path(tempfile.mkdtemp()); key.BOX,key.KEYS=root/"box",root/"keys"; key.KEYS.mkdir(parents=True); key.make_dirs()
ok=bad=0
def check(x,w):
    global ok,bad; ok+=bool(x); bad+=not x; print("通过" if x else "失败",w)
rec=t("recovery").stdout.decode().strip(); check(key.public_of(rec)==t("pub",rec).stdout.decode().strip(),"恢复钥匙的公钥两边算得一样")
(key.KEYS/"auto.txt").write_bytes(t("new").stdout)                                                   # 新程序建的钥匙
subprocess.run(["age-plugin-se","keygen","--access-control=none","-o",str(key.KEYS/"ask.txt")],check=True,capture_output=True,env=key.fnox_env())  # 旧工具建的钥匙
pub={l:key.local_key(l) for l in("auto","ask")}; key.write_providers({l:[pub[l],key.public_of(rec)] for l in pub})
vals={"A":"dummy-1","B":"多行\n中文 p\"a\\s$s\n","C":"x"*200000}
for l,who in(("auto","新程序建的钥匙"),("ask","age-plugin-se 建的钥匙")):
    c=key.encrypt(l,vals)
    check(json.loads(t("dec",str(key.KEYS/(l+".txt")),i=c.encode()).stdout or b"0")==vals,"旧工具加密 → 新程序用本机钥匙解，"+who)
    check(json.loads(t("dec",rec,i=c.encode()).stdout or b"0")==vals,"旧工具加密 → 新程序用恢复钥匙解，"+who)
    n=t("enc",*key.recipients(l),i=json.dumps(vals).encode()).stdout.decode().strip()
    check(key.decrypt_local(l,n)==vals,"新程序加密 → 旧工具用本机钥匙解，"+who)
    check(key.decrypt_with(rec,l,n)==vals,"新程序加密 → 旧工具用恢复钥匙解，"+who)
for size in(0,1,65535,65536,65537,131072):
    p=os.urandom(size); n=t("enc",*key.recipients("auto"),i=p).stdout; check(t("dec",str(key.KEYS/"auto.txt"),i=n).stdout==p,"长度 %d 来回一致"%size)
raw=bytearray(base64.b64decode(n)); hits=0
for at in(30,len(raw)//2,len(raw)-1,raw.index(b"\n---")+8):
    x=bytearray(raw); x[at]^=1; hits+=t("dec",str(key.KEYS/"auto.txt"),i=base64.b64encode(bytes(x))).returncode!=0
check(hits==4,"改动一个字节就拒绝解密")
check(t("dec",key.bech32("age-secret-key-",os.urandom(32)).upper(),i=n).returncode!=0,"别人的恢复钥匙解不开")
print("通过 %d 失败 %d"%(ok,bad))
