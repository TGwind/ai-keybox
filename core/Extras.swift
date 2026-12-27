// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 连接 Agent。
import CryptoKit
import Foundation

// MARK: 连接 Agent：把用法写进 Agent 每次都会读的说明文件，只动自己那一段
struct Agent { let id, name, folder, file: String }
let agents = [Agent(id: "claude", name: "Claude Code", folder: ".claude", file: "CLAUDE.md"),
              Agent(id: "codex", name: "Codex", folder: ".codex", file: "AGENTS.md")]
let ruleMarks = [("<!-- AI KeyBox 开始：由 AI KeyBox 写入，可以在它的设置里关掉 -->", "<!-- AI KeyBox 结束 -->"),
                 ("<!-- AI KeyBox start: added by AI KeyBox, can be turned off in its settings -->", "<!-- AI KeyBox end -->")]

func ruleText(_ cmd: String) -> String { english ? """
## Connection details and secrets

When you need a server, database, cloud account, API key or any other connection detail, look it up in AI KeyBox first. Do not search files for secrets, and do not ask the user to paste them into the chat.

- `\(cmd) find words`: search cards; `\(cmd) show card`: read notes and config (secret values are not readable)
- `\(cmd) connect card -- command`: connect to a server or database
- `\(cmd) run card -- command`: pass secrets to this one command as environment variables; its output is masked
- If a secret is missing, run `\(cmd) ask card --why reason`; the user fills it in a dialog
- If the user wants to see a secret, run `\(cmd) reveal card`; it appears on their screen and is not returned to you
- If the user refuses, do not ask again; talk to them first
""" : """
## 连接信息和密钥

需要服务器、数据库、云账号、API 密钥等连接信息时，先用 AI KeyBox 查。不要自己翻文件找密钥，也不要让用户把密钥发到聊天里。

- `\(cmd) find 关键词`：搜卡片；`\(cmd) show 卡片`：看说明和配置，密钥内容不可读
- `\(cmd) connect 卡片 -- 命令`：连服务器或数据库
- `\(cmd) run 卡片 -- 命令`：把密钥作为环境变量交给这一条命令，输出会自动遮盖
- 缺密钥就运行 `\(cmd) ask 卡片 --why 用途`，用户在弹窗里填
- 用户想看密钥原文，运行 `\(cmd) reveal 卡片`，会在用户屏幕上弹窗显示，不会输出给你
- 用户拒绝后不要重复请求，先问用户
""" }

/// 命令的固定入口。名字 key 被别的程序占用时改用 ai-keybox，不覆盖别人的。
func installCommand() throws -> String {
    let dir = Place.home + "/.local/bin", me = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().path
    // 安装包和系统临时隔离的位置都是只读磁盘，命令入口指过去会失效
    if (try? URL(fileURLWithPath: me).resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { throw fail(L("请先把 AI KeyBox 拖进「应用程序」，再从那里打开。")) }
    try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for name in ["key", "ai-keybox"] {
        let p = dir + "/" + name, to = try? fm.destinationOfSymbolicLink(atPath: p)
        if to == me { return "~/.local/bin/" + name }
        if to == nil && fm.fileExists(atPath: p) { continue }
        if let to, !to.contains("AI-KeyBox.app/"), !to.contains("Knokey.app/"), !to.hasSuffix("/cli/key.py"), fm.fileExists(atPath: p) { continue }
        let tmp = dir + "/.knokey-" + UUID().uuidString.prefix(8)
        try fm.createSymbolicLink(atPath: tmp, withDestinationPath: me)
        guard rename(tmp, p) == 0 else { try? fm.removeItem(atPath: tmp); throw fail(L("写不了 \(p)")) }
        return "~/.local/bin/" + name
    }
    throw fail(L("~/.local/bin 里的 key 和 ai-keybox 都被别的程序占用了。"))
}
private func ruleFile(_ a: Agent) -> URL { URL(fileURLWithPath: "\(Place.home)/\(a.folder)/\(a.file)").resolvingSymlinksInPath() }
private func ruleRange(_ t: String) -> Range<String.Index>? {
    for (head, tail) in ruleMarks { if let s = t.range(of: head), let e = t.range(of: tail, range: s.upperBound..<t.endIndex) { return s.lowerBound..<e.upperBound } }
    return nil
}
func agentList() -> [[String: Any]] {
    let s = Grant.state, given = s.agents ?? []
    return agents.map { a in
        let on = (try? String(contentsOf: ruleFile(a), encoding: .utf8)).map { ruleRange($0) != nil } ?? false
        return ["id": a.id, "name": a.name, "found": fm.fileExists(atPath: "\(Place.home)/\(a.folder)"), "on": on, "granted": given.contains(a.id), "added": false]
    } + (s.others ?? []).map { ["id": $0.id, "name": $0.name, "found": true, "on": false, "granted": given.contains($0.id), "added": true] }
}
func agentReply() -> [String: Any] {
    ["agents": agentList(), "text": ruleText("~/.local/bin/key"), "expired": Grant.state.lost == true, "before": Grant.state.lost == true ? agents.filter { Grant.state.before?.contains($0.id) == true }.map(\.name) : []]
}
func setAgent(_ id: String, _ on: Bool) throws {
    guard let a = agents.first(where: { $0.id == id }), fm.fileExists(atPath: "\(Place.home)/\(a.folder)") else { throw fail(L("这台 Mac 上没有找到这个 Agent。")) }
    let f = ruleFile(a), exists = fm.fileExists(atPath: f.path)
    guard let old = exists ? try? String(contentsOf: f, encoding: .utf8) : "" else { throw fail(L("读不了 \(f.path)，没有改动。")) }
    var t = old
    if let r = ruleRange(t) {   // 先去掉旧的一段，连同写入时加的空行，别的内容一个字不动
        var from = r.lowerBound, to = r.upperBound
        if to < t.endIndex, t[to] == "\n" { to = t.index(after: to) }
        if t[..<from].hasSuffix("\n\n") { from = t.index(before: from) }
        t.removeSubrange(from..<to)
    }
    if on { t += (t.isEmpty ? "" : t.hasSuffix("\n") ? "\n" : "\n\n") + ruleMarks[english ? 1 : 0].0 + "\n" + ruleText(try installCommand()) + "\n" + ruleMarks[english ? 1 : 0].1 + "\n" }
    if t == old { return }
    if t.isEmpty { try fm.removeItem(at: f); return }
    let mode = exists ? ((try? fm.attributesOfItem(atPath: f.path))?[.posixPermissions] as? Int) ?? 0o644 : 0o644
    try writePrivate(f.path, Data(t.utf8), mode: mode)
}
