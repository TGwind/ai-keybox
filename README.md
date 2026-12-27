<div align="center">

# AI KeyBox

**Let AI agents use your servers, databases and API keys without ever reading the secrets.**

A local, open-source secrets manager for Claude Code, Codex and other coding agents on macOS, backed by the Secure Enclave.

[Install](#install) · [How it works](#how-it-works) · [Security limits](#security-limits) · [中文](README.zh-CN.md)

![License: MIT](https://img.shields.io/badge/license-MIT-blue) ![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black) ![Apple silicon](https://img.shields.io/badge/Apple-silicon-black)

![AI KeyBox desktop app, showing sample data](docs/screenshot.png)

</div>

A key box for your AI agents: they can get the door opened, but never hold the key.

## Why

To look after your servers, an agent needs to know how to connect. So passwords end up in notes, in `.env` files or pasted into the chat, and from there in transcripts and Git history.

With AI KeyBox the agent finds what it needs and gets the job done, and the password stays out of the conversation:

```console
$ key find production                      # the agent looks up the card
$ key connect prod-server -- df -h         # you approve once; it gets the disk usage, not the password
$ key run aliyun -- python3 check_cost.py  # the secret goes to this one command, and its output is masked
```

## How it works

| | Holds | What the agent can do |
| --- | --- | --- |
| **Cards** (plain Markdown) | host, port, user, purpose, warnings | read and search freely |
| **Ciphertext** ([age](https://age-encryption.org) format) | passwords, tokens, private keys | use through `key`; no command prints them |

- **Local only.** No account, no cloud, no telemetry. The only network use is Git, if you choose to back up to your own repository.
- **Secure Enclave.** The private keys never leave your Mac's security chip, so copied files cannot be decrypted elsewhere.
- **You set the rules for each card:** automatic, ask, always ask, or never.
- **Trust one agent, not all of them.** Allow Claude Code to stop asking, identified by its code signature, while everything else still has to ask.
- **Works with your agent's own rules file.** One switch adds instructions to `CLAUDE.md` or `AGENTS.md`; switching it off removes only those lines.
- **Cleans up old notes.** `key scan` finds plaintext secrets, and `key import` encrypts them and leaves a reference behind.
- **Recovery key.** Every secret is also encrypted to an offline key, so a dead Mac is not the end.
- **No dependencies.** Written in Swift with Apple's CryptoKit.

## Install

You need an Apple silicon Mac with macOS 15 or later, and Xcode. There is no notarized download yet, so you build it yourself:

```bash
git clone https://github.com/TGwind/ai-keybox.git ~/ai-keybox
```

```bash
sh ~/ai-keybox/app/build.sh /Applications && open /Applications/AI-KeyBox.app
```

The app walks you through setup and shows the recovery key once. Store it somewhere other than this Mac.

To use `key` in your own terminal:

```bash
mkdir -p ~/.local/bin && ln -s /Applications/AI-KeyBox.app/Contents/Helpers/key ~/.local/bin/key
```

The app, the `key` command and its dialogs are in English and Chinese. They follow your system language; change it in **Settings → General**.

## Quick start

Create a card, then fill in the host and user in the app:

```bash
key new prod-server server "Production server"
```

A card is a plain Markdown file, so you can also edit it by hand:

```markdown
---
name: Production server
type: server
env: production
owner: company
permission: ask
host: 192.0.2.10
port: 22
user: root
SSH_PASSWORD: secret
---

Back up before changing config.
```

`secret` only marks that a secret belongs here; the real value is encrypted elsewhere. Store the password through a dialog, never through the terminal or the chat:

```bash
key ask prod-server SSH_PASSWORD
```

Then open **Settings → Agents**, turn on the first switch for your agent, and ask it: *“How much disk space is left on the production server?”*

## Commands

| Command | What it does |
| --- | --- |
| `key find [words…]` | search cards |
| `key show <card>` | show notes, config and whether each secret is stored |
| `key connect <card> [-- command]` | connect over SSH, or to PostgreSQL, MySQL or Redis |
| `key run <cards…> -- <command>` | pass secrets to one command and mask its output |
| `key ask <card> [fields…]` | ask you for a secret in a dialog |
| `key reveal <card> [fields…]` | show a secret to you in a window, never to the agent |
| `key new <id> <type> <name>` | create a card: `server` `machine` `environment` `database` `cloud` `webhook` `login` |
| `key scan <paths…>` | find plaintext secrets, reporting only location and kind |
| `key import <plan.json> [--apply]` | move secrets out of old notes; a dry run without `--apply` |
| `key init`, `key restore` | first-time setup, or move to a new Mac |

`key find` and `key show` accept `--json`.

## Security limits

AI KeyBox protects against secrets landing in chats, notes and Git, against someone copying your files, and against an agent using an “ask” secret without your approval.

It does **not** protect against:

- **A command you approve.** Once it has the secret it can send it anywhere, so read the command first.
- **An agent you told to stop asking.** It and the programs it runs can use secrets freely. Mark the costly ones “always ask”.
- **Deliberate evasion of masking.** Plain, base64 and URL-encoded copies are masked, but reversing a secret, splitting it or printing it as hex gets through.
- **Misuse of “automatic” secrets.** Any program running under your account can use them.
- **A tampered tool, or an agent that can see your screen** while the app is showing secrets.

This is an early personal project without a third-party security audit, used so far on one Mac mini (M4, macOS 27). Keep a separate copy of anything important.

## Development

```text
core/   the key command and encryption (Swift)
app/    the desktop app (SwiftUI), build scripts and self-test
cli/    the original Python version, kept as a cross-check, and the tests
```

Tests use fake data and temporary folders. The Python ones need `brew install fnox age-plugin-se`.

```bash
sh app/selftest.sh
```

```bash
KNOKEY_LANG=en sh app/selftest.sh
```

```bash
python3 cli/test_key.py
```

Interface text is written in Chinese in the source and translated in [core/English.swift](core/English.swift). `python3 cli/test_words.py` checks that nothing is missing.

Issues and pull requests are welcome. **Never include real secrets, cards or usage logs.**

If AI KeyBox keeps a password out of your chat history, a ⭐ helps other people find it.

## License

Code and documentation: [MIT](LICENSE), © 2026 TGwind. Keep the copyright notice in copies and forks.

The project name and icon are not covered by the MIT license; see [TRADEMARKS.md](TRADEMARKS.md).
