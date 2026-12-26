# Knokey

**给 AI Agent 用的密钥管理工具。Agent 能查到怎么连、能直接干活，但看不到密钥。**

[English](README.en.md)

名字由 knock（敲门）和 key（钥匙）拼成，读音同 “no key”：Agent 敲门，门开了，手里没有钥匙。

![Knokey 桌面软件，图中是示例数据](docs/screenshot.png)

## 解决什么问题

让 Claude Code、Codex 这类 Agent 帮你管服务器、查数据库，它就得知道怎么连。常见做法是把密码写进笔记、`.env`，或者直接发到聊天里。于是密码进了对话记录，也进了 Git 历史。

Knokey 把连接信息拆成两半：

| | 放什么 | Agent 能做什么 |
| --- | --- | --- |
| **卡片** | 地址、端口、账号、用途、注意事项 | 随便读、搜索、帮你更新 |
| **密文** | 密码、令牌、私钥 | 只能让 `key` 代为使用，没有查看命令 |

比如你说「看看生产服务器的磁盘」：

1. Agent 运行 `key find 生产`，找到卡片，读到注意事项。
2. Agent 运行 `key connect prod-server -- df -h`。
3. 你的 Mac 弹出窗口，写着谁要用、连哪台、执行什么。你放行并输入登录密码。
4. Agent 拿到磁盘信息，全程没有见过服务器密码。

## 特点

- **本机运行**：不用注册，没有云端，桌面软件不联网。
- **钥匙在安全芯片里**：解密用的私钥由 Mac 的安全芯片保管，拷走文件也解不开。
- **每张卡一个权限**：自动、问我、禁止。
- **卡片是普通 Markdown**：可以用 Git 管理，用 Obsidian 搜索。
- **丢了电脑能恢复**：每份密文同时加密给一把离线的恢复钥匙。
- **能清理旧账**：扫描笔记里的明文密码，加密存好、核对一致后，把原处换成引用。

## 安装

需要 Apple 芯片的 Mac。桌面软件需要 macOS 15 以上，编译时要装 Xcode。

```bash
brew install fnox age-plugin-se
```

```bash
git clone https://github.com/TGwind/open-knokey.git ~/open-knokey
```

```bash
mkdir -p ~/.local/bin && ln -s ~/open-knokey/cli/key.py ~/.local/bin/key
```

如果提示找不到 `key`，把 `~/.local/bin` 加进 PATH：

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
```

第一次启用。会显示一次恢复钥匙，请存到这台电脑以外的地方，再按提示粘贴回来核对：

```bash
key init
```

卡片和密文默认放在 `~/Knokey`，想换地方就写 `key init 目录`。

桌面软件（可选）：

```bash
sh ~/open-knokey/app/build.sh /Applications
```

## 开始用

建一张卡片，按提示的路径打开文件，填好 `host` 和 `user`：

```bash
key new prod-server 服务器 生产服务器
```

存密码。会弹出窗口让你填，不经过终端和聊天：

```bash
key ask prod-server SSH_PASSWORD
```

使用：

```bash
key connect prod-server -- df -h
```

### 让 Agent 知道它

把这段放进项目的 `AGENTS.md` 或 `CLAUDE.md`：

```markdown
- 连接信息：服务器、数据库、环境配置和密钥先用 `key find`、`key show` 查，用法运行 `key`。
  不从笔记里读密码，不让用户在对话里发密钥。缺密钥就用 `key ask` 让用户在弹窗里填。
```

## 卡片长什么样

```markdown
---
名称: 生产服务器
类型: 服务器
环境: 生产
权限: 问我
host: 192.0.2.10
port: 22
user: root
SSH_PASSWORD: secret
核验: 2026-12-26
---

跑网站和数据库。改配置前先备份。
```

- 文件名就是卡片 id。
- 大写字段是环境变量。写成 `secret` 的存在密文里，其他的是普通配置。
- 类型有七种：服务器、机器配置、环境配置、数据库、云账号、Webhook、网页账号。
- 几个项目共用一个密钥时，写 `引用: 另一张卡片的 id`，密钥只存一份。

## 命令

| 命令 | 作用 |
| --- | --- |
| `key find [词…]` | 搜卡片，不带词就列出全部 |
| `key show <卡片>` | 看说明、配置，以及密钥存没存 |
| `key connect <卡片> [-- 命令]` | 连服务器（SSH）或数据库（PostgreSQL、MySQL、Redis） |
| `key run <卡片…> -- <命令>` | 把密钥作为环境变量交给这一条命令，输出里自动遮盖 |
| `key ask <卡片> [字段…]` | 弹窗让用户填密钥 |
| `key new <id> <类型> <名称>` | 新建卡片 |
| `key scan <目录或文件…>` | 找明文密钥，只报位置和类型，不显示内容 |
| `key import <计划.json> [--apply]` | 把旧笔记里的明文迁进来。不加 `--apply` 只试跑 |
| `key init`、`key restore` | 第一次启用、换电脑时恢复 |

`key find` 和 `key show` 可以加 `--json`。连数据库要先装对应的客户端。

`key import` 的计划文件只写位置，不写密钥。先建好对应的卡片，再试跑：

```json
[{"笔记": "/Users/me/notes/servers.md", "小节": "生产服务器", "字段": "密码", "卡片": "prod-server", "变量": "SSH_PASSWORD"}]
```

## 三档权限

| 权限 | Agent 要用时 | 适合 |
| --- | --- | --- |
| 自动 | 直接用，留下记录 | 测试环境、只读令牌 |
| 问我（默认） | 弹窗问你，并要登录密码 | 生产服务器、数据库、云账号 |
| 禁止 | 一律拒绝 | 只给自己看的账号 |

「自动」和「问我」用的是两把不同的钥匙。Agent 把卡片上的「问我」改成「自动」没有用，密文仍然要你确认才能解开。

## 桌面软件

给人用的管理界面：搜索、改卡片、填密钥、改权限、看使用记录。输一次登录密码，1 小时内直接显示明文，到时间自动锁上，按 ⌘L 可以提前锁。拷贝的内容 30 秒后从剪贴板清掉。

## 能防什么，不能防什么

**能防**

- 密钥出现在对话、笔记和 Git 里。
- 别人拿到你的卡片和密文文件。
- Agent 没经过你同意，就使用「问我」类密钥。

**不能防**

- **放行之后的命令**：密钥交给一条命令后，这条命令想往外传是做得到的。放行前请看清要执行什么。
- **故意绕过遮盖**：输出遮盖只防误泄露，把密钥转成 base64 再打印就遮不住。
- **「自动」类密钥**：等于信任你账号下运行的所有程序，只放低风险的。
- **被改过的工具**：Agent 和 `key` 在同一个账号下运行，它能改 `key` 的代码。发现代码无故变化，先别放行。
- **能看屏幕的 Agent**：桌面软件显示明文时，能截屏的程序也看得到。
- **已经泄露的密码**：迁进来不会让旧密码失效，Git 历史里也还在，该换的要换。

加密由 [fnox](https://github.com/jdx/fnox) 和 [age-plugin-se](https://github.com/remko/age-plugin-se) 完成，密文是标准的 [age](https://age-encryption.org) 格式。桌面软件用系统自带的 CryptoKit 解密，代码在 [`app/Vault.swift`](app/Vault.swift)。

这是个人项目的早期版本，没有做过第三方安全审计。重要的密钥请另外留一份备份。

## 备份和换电脑

`~/Knokey` 整个目录可以放进**私有** Git 仓库。密钥是加密的，但卡片里有服务器地址和账号，不要公开。使用记录默认不进 Git。

换电脑时，按上面装好工具，把目录拷过去，运行下面的命令并粘贴恢复钥匙：

```bash
key restore ~/Knokey
```

**恢复钥匙丢了，这台 Mac 又坏了，密钥就找不回来。**

## 已知限制

- 只支持 Mac，界面、命令提示和卡片字段都是中文。
- 只在 Mac mini（M4，macOS 27）上用过，用登录密码确认。带指纹的 Mac 应该可以用指纹，还没有实测。
- 还不能把密钥写到远程服务器，也不检查密钥是否过期。

## 开发

```text
cli/   key 命令（Python 标准库，没有第三方依赖）和测试
app/   桌面软件（SwiftUI）、编译脚本和自检
```

测试全部用假数据和临时目录，不碰真实密钥，不弹窗：

```bash
python3 cli/test_key.py
```

```bash
sh app/selftest.sh
```

欢迎提 Issue 和 PR。**请不要在里面贴真实的密钥、卡片或使用记录。**

## 许可

[MIT](LICENSE)
