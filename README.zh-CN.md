<div align="center">

# AI KeyBox

**让 AI Agent 能用你的服务器、数据库和 API 密钥，但看不到密钥。**

给 Claude Code、Codex 等 Agent 用的本地开源密钥管理工具，钥匙由 Mac 的安全芯片保管。

[安装](#安装) · [怎么做到的](#怎么做到的) · [不能防什么](#能防什么不能防什么) · [English](README.md)

![AI KeyBox 桌面软件，图中是示例数据](docs/screenshot.zh-CN.png)

</div>

给 AI 用的钥匙盒：门能打开，钥匙不交到它手里。

## 解决什么问题

让 Agent 帮你管服务器、查数据库，它就得知道怎么连。于是密码被写进笔记、`.env`，或者直接发到聊天里，最后进了对话记录和 Git 历史。

用了 AI KeyBox，Agent 自己查、自己连，密码不进对话：

```console
$ key find 生产                            # Agent 找到卡片
$ key connect prod-server -- df -h         # 你放行，它拿到磁盘信息，拿不到密码
$ key run aliyun -- python3 check_cost.py  # 密钥只交给这一条命令，输出自动遮盖
```

## 怎么做到的

| | 放什么 | Agent 能做什么 |
| --- | --- | --- |
| **卡片**（普通 Markdown） | 地址、端口、账号、用途、注意事项 | 随便读、随便搜 |
| **密文**（[age](https://age-encryption.org) 格式） | 密码、令牌、私钥 | 只能让 `key` 代为使用，没有打印密钥的命令 |

- **只在本机**：不用注册，没有云端，不收集数据。只有你选择备份到自己的 Git 仓库时才会联网。
- **钥匙在安全芯片里**：拷走文件，换台电脑也解不开。
- **每张卡片单独定规矩**：自动、问我、每次必问、禁止。
- **只信任指定的 Agent**：可以只让 Claude Code 不再询问，按数字签名认，别的程序照样要问你。
- **一个开关教会 Agent**：在 `CLAUDE.md` 或 `AGENTS.md` 里加一段用法，关掉时只删这一段。
- **能清理旧账**：`key scan` 找出笔记里的明文密码，`key import` 加密存好，原处换成引用。
- **丢了电脑能恢复**：每份密文同时加密给一把离线的恢复钥匙。
- **没有第三方依赖**：用 Swift 和系统自带的 CryptoKit 写成。

## 安装

需要 Apple 芯片的 Mac、macOS 15 以上和 Xcode。目前没有经过苹果公证的安装包，要自己编译：

```bash
git clone https://github.com/TGwind/ai-keybox.git ~/ai-keybox
```

```bash
sh ~/ai-keybox/app/build.sh /Applications && open /Applications/AI-KeyBox.app
```

软件会带你完成设置，并显示一次恢复钥匙，请存到这台电脑以外的地方。**恢复钥匙丢了，这台 Mac 又坏了，密钥就找不回来。**

想在自己的终端里用 `key`：

```bash
mkdir -p ~/.local/bin && ln -s /Applications/AI-KeyBox.app/Contents/Helpers/key ~/.local/bin/key
```

软件、命令和弹窗都有中文和英文，跟随系统语言，也可以在「设置 → 通用」里换。卡片的字段名中英文都认，原来的中文卡片不用改。

## 开始用

建一张卡片，在软件里填好地址和账号：

```bash
key new prod-server 服务器 生产服务器
```

存密码，会弹出窗口让你填，不经过终端和聊天：

```bash
key ask prod-server SSH_PASSWORD
```

再到「设置 → Agent」打开对应 Agent 的第一个开关，然后问它：「看看生产服务器还剩多少磁盘」。

## 命令

| 命令 | 作用 |
| --- | --- |
| `key find [词…]` | 搜卡片，不带词就列出全部 |
| `key show <卡片>` | 看说明、配置，以及密钥存没存 |
| `key connect <卡片> [-- 命令]` | 连服务器（SSH）或 PostgreSQL、MySQL、Redis |
| `key run <卡片…> -- <命令>` | 把密钥交给这一条命令，输出自动遮盖 |
| `key ask <卡片> [字段…]` | 弹窗让你填密钥 |
| `key reveal <卡片> [字段…]` | 弹窗给你本人看密钥，不输出给 Agent |
| `key new <id> <类型> <名称>` | 新建卡片 |
| `key scan <目录或文件…>` | 找明文密钥，只报位置和类型 |
| `key import <计划.json> [--apply]` | 把旧笔记里的明文迁进来，不加 `--apply` 只试跑 |
| `key init`、`key restore` | 第一次启用、换电脑时恢复 |

`key find` 和 `key show` 可以加 `--json`。

## 能防什么，不能防什么

**能防**：密钥出现在对话、笔记和 Git 里；别人拷走你的文件；Agent 没经你同意就用「问我」的密钥。

**不能防**：

- **放行之后的命令**：它拿到密钥后想往外传是做得到的，放行前请看清要执行什么。
- **设成不再询问的 Agent**：它和它运行的程序可以直接用密钥。出错代价大的，请设成「每次必问」。
- **故意绕过遮盖**：原样、base64 和网址编码的输出都会遮住，但倒序、拆开或转成十六进制再打印就遮不住。
- **「自动」类密钥**：你账号下的所有程序都能用，只放低风险的。
- **被改过的工具，以及能看屏幕的 Agent**：软件显示明文时，能截屏的程序也看得到。

这是个人项目的早期版本，没有做过第三方安全审计，目前只在一台 Mac mini（M4，macOS 27）上用过。重要的密钥请另外留一份备份。

卡片和密文默认放在 `~/AI-KeyBox`，可以放进**私有** Git 仓库。卡片里有服务器地址和账号，不要公开。

## 开发

```text
core/   key 命令和加解密（Swift）
app/    桌面软件（SwiftUI）、编译脚本和自检
cli/    最早的 Python 版，留作对照，以及测试
```

测试全部用假数据和临时目录。Python 测试要先运行 `brew install fnox age-plugin-se`。

```bash
sh app/selftest.sh
```

```bash
python3 cli/test_key.py
```

改了界面文字，要在 [core/English.swift](core/English.swift) 补上英文，再运行 `python3 cli/test_words.py` 检查。

欢迎提 Issue 和 PR。**请不要贴真实的密钥、卡片或使用记录。**

如果它帮你把密码挡在了聊天记录外面，点个 ⭐ 能让更多人看到。

## 许可

代码和文档采用 [MIT](LICENSE) 许可，© 2026 TGwind。复制和修改时请保留版权声明。

项目名称和图标不在 MIT 授权范围内，见 [TRADEMARKS.md](TRADEMARKS.md)。
