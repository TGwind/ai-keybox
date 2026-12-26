# Knokey

**Secrets for AI agents. The agent can look up how to connect and get the job done, but never sees the secret.**

[中文](README.md)

*Knock* + *key*, pronounced “no key”: the agent knocks, the door opens, and it never holds the key.

![Knokey desktop app with sample data](docs/screenshot.png)

> The interface, command output and card field names are in Chinese for now.

## Why

An agent such as Claude Code or Codex needs connection details to look after your servers and databases. Those usually end up in notes, in `.env` files or pasted into the chat, and from there in transcripts and Git history.

Knokey splits them in two:

| | Holds | What the agent can do |
| --- | --- | --- |
| **Cards** | host, port, user, purpose, warnings | read, search and update freely |
| **Ciphertext** | passwords, tokens, private keys | use through `key`; there is no command to print them |

When you ask for the disk usage of your production server, the agent finds the card with `key find` and runs `key connect prod-server -- df -h`. Your Mac shows who is asking, which host and which command. You approve and enter your login password. The agent gets the output, not the password.

## Features

- **Local only.** No account and no cloud. The desktop app makes no network connections.
- **Keys stay in the Secure Enclave.** Copied files cannot be decrypted on another machine.
- **A permission on every card:** automatic (`自动`), ask me (`问我`, the default) or forbidden (`禁止`).
- **Plain Markdown cards** that work with Git and Obsidian.
- **Offline recovery key.** Every secret is also encrypted to it, so a dead Mac is not the end.
- **Cleans up old notes.** Finds plaintext secrets, encrypts them, checks the result and replaces the original with a reference.

## Install

You need a Mac with Apple silicon. The desktop app needs macOS 15 or later, and Xcode to build it.

```bash
brew install fnox age-plugin-se
```

```bash
git clone https://github.com/TGwind/open-knokey.git ~/open-knokey
```

```bash
mkdir -p ~/.local/bin && ln -s ~/open-knokey/cli/key.py ~/.local/bin/key
```

Make sure `~/.local/bin` is in your `PATH`, then set it up. The recovery key is shown once, so store it somewhere other than this Mac:

```bash
key init
```

Optional desktop app:

```bash
sh ~/open-knokey/app/build.sh /Applications
```

## Use

Create a card (`服务器` means server), then fill in `host` and `user` in the file it prints:

```bash
key new prod-server 服务器 "Production server"
```

Store the password through a dialog, never through the terminal or the chat:

```bash
key ask prod-server SSH_PASSWORD
```

```bash
key connect prod-server -- df -h
```

Add this to your `AGENTS.md` or `CLAUDE.md`:

```markdown
- For servers, databases, environment config and secrets, run `key find` and `key show` first; run `key` for usage.
  Never read passwords from notes or ask the user to paste secrets into the chat. If one is missing, use `key ask`.
```

| Command | What it does |
| --- | --- |
| `key find [words…]` | search cards |
| `key show <card>` | show notes, config and whether each secret is stored |
| `key connect <card> [-- command]` | connect over SSH, or to PostgreSQL, MySQL or Redis |
| `key run <cards…> -- <command>` | pass secrets to one command as environment variables and mask its output |
| `key ask <card> [fields…]` | ask the user for a secret in a dialog |
| `key new <id> <type> <name>` | create a card |
| `key scan <paths…>` | find plaintext secrets, reporting only location and kind |
| `key import <plan.json> [--apply]` | move secrets out of old notes; a dry run without `--apply` |
| `key init`, `key restore` | first-time setup, or move to a new Mac |

## Security limits

It protects against secrets landing in chats, notes and Git, against someone copying your files, and against an agent using an “ask me” secret without your approval.

It does **not** protect against:

- **A command you approve.** Once it has the secret it can send it anywhere, so read the command first.
- **Deliberate evasion of masking.** Printing a secret as base64 gets through.
- **Misuse of “automatic” secrets.** Any program running under your account can use them.
- **A tampered tool.** The agent runs under the same account as `key` and could edit its code.
- **An agent that can see your screen** while the desktop app is showing secrets.

Encryption is done by [fnox](https://github.com/jdx/fnox) and [age-plugin-se](https://github.com/remko/age-plugin-se) in the standard [age](https://age-encryption.org) format. The desktop app decrypts with Apple's CryptoKit; see [`app/Vault.swift`](app/Vault.swift).

This is an early personal project and has not had a third-party security audit. It has only been used on one Mac mini (M4, macOS 27). Keep a separate copy of anything important.

## Development

Tests use fake data and temporary folders, and never open a dialog.

```bash
python3 cli/test_key.py
```

```bash
sh app/selftest.sh
```

Issues and pull requests are welcome. **Never include real secrets, cards or usage logs.**

## License

[MIT](LICENSE)
