// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// key 命令。没有显示密钥的命令，密钥只能代为使用。
import AppKit
import Darwin
import Foundation

let usage = english ? """
key: the AI KeyBox command. Secrets for AI agents.

Notes live in cards that anyone can read. Secrets are encrypted separately and can only be used, not printed.

  key find [words…]              search cards; no words lists all of them
  key show <card>                show notes, config and whether each secret is stored
  key connect <card> [-- command]    connect to a server or database
  key run <cards…> -- <command>  pass config and secrets to this one command and mask its output
  key ask <card> [fields…] [--why reason] [--replace] [--file]   ask the user for secrets in a dialog
  key reveal <card> [fields…]    show a secret to the user on screen; nothing is printed here
  key new <id> <type> <name>     create a card. Types: \(typeNames())
  key scan <paths…>              find plaintext secrets; reports only location and kind
  key import <plan.json> [--apply]   encrypt secrets found in old notes, check them, then leave a reference
  key init [folder]              first-time setup: create this Mac's keys and a recovery key. Default: ~/AI-KeyBox
  key restore [folder]           set up again on a new Mac with the recovery key

For AI agents: run key find first when you need connection details. If a secret is missing, run key ask; never have the user paste it into the chat.
find and show accept --json.
""" : """
key：AI KeyBox 的命令。给 AI Agent 用的密钥管理工具。

说明写在卡片里，谁都能读；密钥单独加密，只能代为使用，没有显示密钥的命令。

  key find [词…]                 搜卡片，不带词列出全部
  key show <卡片>                看说明、配置和密钥状态
  key connect <卡片> [-- 命令]   连服务器或数据库
  key run <卡片…> -- <命令>      把卡片里的变量和密钥交给这一条命令，输出自动遮盖
  key ask <卡片> [字段…] [--why 用途] [--replace] [--file]   弹窗让用户填密钥
  key reveal <卡片> [字段…]      弹窗把密钥显示给用户本人看，每次都要登录密码，命令不输出内容
  key new <卡片id> <类型> <名称> 新建卡片，类型：\(typeNames())
  key scan <目录或文件…>         找明文密钥，只报位置和类型
  key import <计划.json> [--apply]   把旧笔记里的明文加密存好，比对一致后，笔记里换成引用
  key init [目录]                第一次使用：生成本机钥匙，保存恢复钥匙。卡片和密文默认放 ~/AI-KeyBox
  key restore [目录]             换电脑时用恢复钥匙重新启用

给 AI：需要连接信息先 key find；缺密钥就 key ask，不要让用户把密钥发到聊天里。
find 和 show 可加 --json。
"""
func out(_ s: String) { print(s) }
func warn(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func split(_ a: [String]) -> ([String], [String]) { a.firstIndex(of: "--").map { (Array(a[..<$0]), Array(a[($0 + 1)...])) } ?? (a, []) }

func find(_ a: [String]) throws -> Int32 {
    let words = a.filter { $0 != "--json" }.map { $0.lowercased() }
    let hits = try allCards().filter { c in let t = (try readText(c.path) + " " + D(c["类型"] ?? "")).lowercased(); return words.allSatisfy(t.contains) }.map(brief)
    if a.contains("--json") {
        let names = ["地址": "address", "缺密钥": "missing"]
        out(json(english ? hits.map { h in Dictionary(uniqueKeysWithValues: h.map { k, v in (names[k] ?? fileKeys[k] ?? k, (v as? String).map { toEnglish(k, $0).v } ?? v) }) } : hits)); return 0
    }
    for h in hits {
        func g(_ k: String) -> String { h[k] as? String ?? "" }
        let miss = h["缺密钥"] as! [String], id = g("id"), tags = ["类型", "环境", "权限"].map { english ? toEnglish($0, g($0)).v : g($0) }.filter { !$0.isEmpty }.joined(separator: "·")
        var line = id.padding(toLength: max(22, id.count), withPad: " ", startingAt: 0) + L(" \(g("名称"))（\(tags)）")
        if !g("地址").isEmpty { line += " " + g("地址") }
        if !miss.isEmpty { line += L("  缺密钥：") + miss.joined(separator: comma) }
        out(mask(line))
    }
    if hits.count == 1, !words.isEmpty { out(""); return try show([hits[0]["id"] as! String]) }   // 只有一张就直接给全，省一次查询
    if hits.isEmpty { out(L("没有找到。key find 不带词可以列出全部卡片。")) }
    return hits.isEmpty ? 1 : 0
}

func show(_ a: [String]) throws -> Int32 {
    let ids = a.filter { $0 != "--json" }
    guard ids.count == 1 else { throw fail(L("用法：key show <卡片>")) }
    let c = try readCard(ids[0]), have = stored(c.id), body = mask(c.body)
    let rows = (c.f + [("id", c.id)]).map { english ? toEnglish($0.k, $0.v) : $0 }.map { k, v -> (String, String) in
        guard isVar(k), v == "secret" else { return (k, String(mask("\(k): \(v)").dropFirst(k.count + 2))) }
        return (k, have[k].map { L("已存，内容不可读（\($0.date) 更新，\($0.level == "auto" ? D("自动") : L("每次要登录密码"))）") } ?? L("未存，用 key ask \(c.id) \(k) 让用户填"))
    }
    if a.contains("--json") { out(json([english ? "fields" : "字段": Dictionary(rows) { x, _ in x }, english ? "notes" : "说明": body])) }
    else { out(rows.map { "\($0): \($1)" }.joined(separator: "\n") + (body.isEmpty ? "" : "\n\n" + body)) }
    if try !matches(readText(c.path)).isEmpty { warn(L("提醒：这张卡片里有疑似明文密钥，已遮盖。请移到密文里：key ask \(c.id)")) }
    return 0
}

/// SSH_PRIVATE_KEY 要以文件形式交给命令，用完就删。
func withKeyFile<T>(_ values: inout [String: String], _ work: ([String: String]) throws -> T) throws -> T {
    guard let k = values["SSH_PRIVATE_KEY"] else { return try work(values) }
    let dir = NSTemporaryDirectory() + "knokey-" + UUID().uuidString
    try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(atPath: dir) }
    Cleanup.dir = dir; Cleanup.arm()
    try writePrivate(dir + "/key", k.hasSuffix("\n") ? k : k + "\n")
    var v = values; v["SSH_PRIVATE_KEY"] = dir + "/key"
    return try work(v)
}

/// 有人把密钥原文写进了命令，也不要记到使用记录里。
func scrub(_ s: String, _ values: [String]) -> String { String(decoding: Masker(values).line(Data(s.utf8)), as: UTF8.self) }

func run(_ a: [String]) throws -> Int32 {
    let (ids, command) = split(a)
    guard !ids.isEmpty, !command.isEmpty else { throw fail(L("用法：key run <卡片…> -- <命令>")) }
    let cards = try expand(ids), text = shellQuote(command)
    let pass = try approve(cards, nil, text)
    let ring = Keyring(L("使用 ") + cards.map(\.name).joined(separator: comma)); ring.pass = pass; var env = childEnv(), values: [String: String] = [:]
    for c in cards.reversed() { for p in c.plain where !dangerous(p.k) { env[p.k] = p.v } }
    for c in cards.reversed() { values.merge(try ring.values(c)) { $1 } }
    let hide = Array(values.values)
    log("run", cards.map(\.id).joined(separator: ","), scrub(text, hide))
    return try withKeyFile(&values) { try launch(command, env.merging($0) { $1 }, secrets: hide) }
}

func toEnglishIf(_ k: String) -> String { english ? toEnglish(k, "").k : k }
func field(_ c: Card, _ name: String, _ rx: String, _ def: String? = nil) throws -> String {
    guard let v = [c[name] ?? "", def ?? ""].first(where: { !$0.isEmpty }) else { throw fail(L("卡片 \(c.id) 缺少 \(toEnglishIf(name))")) }
    guard v.full(rx) else { throw fail(L("卡片 \(c.id) 的 \(toEnglishIf(name)) 写得不对：\(v)")) }
    return v
}

/// 地址里的类型是内部的词，给人看时换掉。
func shown(_ address: String) -> String { address.components(separatedBy: " ").map(D).joined(separator: " ") }
func connect(_ a: [String]) throws -> Int32 {
    let (ids, command) = split(a)
    guard ids.count == 1 else { throw fail(L("用法：key connect <卡片> [-- 命令]")) }
    var c = try readCard(ids[0])
    let keyFile = c["私钥文件"] ?? "", interactive = command.isEmpty && isatty(0) == 1 && isatty(1) == 1
    if !keyFile.isEmpty && !c.secrets.contains("SSH_PRIVATE_KEY") { let s = c.secrets; c.f.removeAll { s.contains($0.k) } }   // 有本机私钥就用私钥，密码只作备用，不解开
    guard interactive || !command.isEmpty else { throw fail(L("这里不是交互终端，请带上要执行的命令：key connect \(c.id) -- <命令>")) }
    let kind = c["类型"] ?? "", have = c.secrets
    let host = try field(c, "host", "[A-Za-z0-9][A-Za-z0-9.:-]*"), user = try field(c, "user", "[A-Za-z0-9_][A-Za-z0-9_.@-]*", kind == "服务器" ? nil : "default")
    var env = childEnv(), argv: [String], target: String, use: [String: String] = [:]   // use：密钥名 → 交给命令时的变量名
    let joined = command.joined(separator: " ")
    switch kind {
    case "服务器":
        let port = try field(c, "port", #"\d{1,5}"#, "22")
        argv = ["ssh", "-p", port, "-o", "ConnectTimeout=15", "-o", "StrictHostKeyChecking=accept-new"]   // 第一次连的记住，以后变了就拒绝
        if have.contains("SSH_PRIVATE_KEY") { use = ["SSH_PRIVATE_KEY": "SSH_PRIVATE_KEY"] }
        else if have.contains("SSH_PASSWORD") {
            use = ["SSH_PASSWORD": "SSH_PASSWORD"]   // ssh 需要密码时会反过来调用本程序，见文件末尾
            env["SSH_ASKPASS"] = Bundle.main.executablePath ?? CommandLine.arguments[0]; env["SSH_ASKPASS_REQUIRE"] = "force"; env["KNOKEY_ASKPASS"] = "1"
            argv += ["-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "NumberOfPasswordPrompts=1"]
        } else {
            if !keyFile.isEmpty { argv += ["-i", (keyFile as NSString).expandingTildeInPath] }
            if !interactive { argv += ["-o", "BatchMode=yes"] }
        }
        target = "\(user)@\(host):\(port)"
    case "数据库":
        let engine = try field(c, "引擎", "postgres|mysql|redis"), port = try field(c, "port", #"\d{1,5}"#, ["postgres": "5432", "mysql": "3306", "redis": "6379"][engine])
        let db = c["数据库"] ?? "", v: String
        switch engine {
        case "postgres": v = "PGPASSWORD"; argv = ["psql", "-h", host, "-p", port, "-U", user] + (db.isEmpty ? [] : ["-d", db]) + (joined.isEmpty ? [] : ["-c", joined])
        case "mysql": v = "MYSQL_PWD"; argv = ["mysql", "-h", host, "-P", port, "-u", user] + (db.isEmpty ? [] : ["-D", db]) + (joined.isEmpty ? [] : ["-e", joined])
        default: v = "REDISCLI_AUTH"; argv = ["redis-cli", "-h", host, "-p", port] + command
        }
        guard which(argv[0], env) != nil else { throw fail(L("这台电脑没有装 \(argv[0])，连不了数据库。")) }
        if have.contains("DB_PASSWORD") { use = ["DB_PASSWORD": v] }
        target = "\(engine) \(user)@\(host):\(port)/\(db)"
    default: throw fail(L("「\(c.name)」是\(kind.isEmpty ? L("未知类型") : D(kind))，不能直接连接。用 key show 看说明，或 key run 执行命令。"))
    }
    let what = joined.isEmpty ? L("打开交互会话") : joined
    let pass = try approve([c], target, joined, self: interactive), ring = Keyring(L("连接 \(c.name)（\(target)）")); ring.pass = pass
    let all = use.isEmpty ? [:] : try ring.values(c); var values: [String: String] = [:]
    for (from, to) in use { values[to] = all[from] }
    let have2 = stored(c.id), mine = Set(use.keys.compactMap { have2[$0]?.value })
    for v in mine {   // 密码存的时候是给哪个地址的，变了就先问
        let row = have2.values.first { $0.value == v }!, old = try ring.open(row)[boundKey]
        if old == address(c) { continue }
        var r = Request(title: L("「\(c.name)」的地址和存密码时不一样"), text: L("是你改的才放行，否则密码会发给别人。"), pairs: [[L("原来"), old.map(shown) ?? L("没有记录")], [L("现在"), visible(shown(address(c)))]])
        r.yes = L("是我改的，放行"); r.careful = true
        guard try dialog(r).reply == .yes else { log("被拒绝", c.id, L("地址变了")); throw fail(L("卡片的地址和存密码时不一样，用户没有确认，没有连接。")) }
        let s = try sealChecked(row.level, ring.open(row).merging(bound(c)) { $1 }, strict: strict(c)); var rows = stored(c.id)
        for (n, r) in rows where r.value == v { rows[n]!.value = s }
        try writeStore(c.id, rows); log("改地址", c.id, address(c))
    }
    let hide = Array(values.values)
    log("connect", c.id, scrub(what, hide))
    return try withKeyFile(&values) { v in
        var full = argv, e = env
        if let k = v["SSH_PRIVATE_KEY"] { full += ["-i", k, "-o", "IdentitiesOnly=yes"] } else { e.merge(v) { $1 } }
        if kind == "服务器" { full += ["\(user)@\(host)"] + (joined.isEmpty ? [] : [joined]) }
        return try launch(full, e, secrets: hide, interactive: interactive)
    }
}

func ask(_ a: [String]) throws -> Int32 {
    var why = "", rest: [String] = [], it = a.makeIterator()
    while let x = it.next() { if x == "--why" { why = it.next() ?? "" } else { rest.append(x) } }
    let flags = Set(rest.filter { $0.hasPrefix("--") }); rest.removeAll { $0.hasPrefix("--") }
    guard let id = rest.first, flags.isSubset(of: ["--replace", "--file"]) else { throw fail(L("用法：key ask <卡片> [字段…] [--why 用途] [--replace] [--file]")) }
    let c = try readCard(id), lv = try level(c), have = stored(c.id), replace = flags.contains("--replace"); var names = Array(rest.dropFirst())
    if recipients("ask").isEmpty { throw fail(L("还没有初始化。请用户先运行 key init，保存恢复钥匙。")) }
    if lv == "禁止" { throw fail(L("「\(c.name)」设为禁止，不能存密钥。")) }
    let bad = names.filter { !isVar($0) }, plain = names.filter { n in c.plain.contains { $0.k == n } }
    if !bad.isEmpty { throw fail(L("字段名要用大写字母、数字和下划线：\(bad.joined(separator: comma))")) }
    if !plain.isEmpty { throw fail(L("这些字段在卡片里是普通配置，不是密钥：\(plain.joined(separator: comma))")) }
    if names.isEmpty { names = c.secrets.filter { have[$0] == nil || replace } }
    let exist = names.filter { have[$0] != nil && !replace }
    if !exist.isEmpty { throw fail(L("已经存过：\(exist.joined(separator: comma))。要换新值请加 --replace。")) }
    if names.isEmpty { out(L("「\(c.name)」的密钥都已存好。")); return 0 }
    // 缺几个就在一个窗口里填完，不一个一个弹
    var r = Request(title: L("\(asker())请你填写密钥"), verified: Grant.state.caller != nil, icon: callerIcon(), text: why.isEmpty ? "" : L("对方说的用途：\(visible(why))"), cards: [item(c)])
    r.inputs = names.map { Request.Input(name: $0, file: flags.contains("--file") || $0 == "SSH_PRIVATE_KEY", replace: have[$0] != nil) }
    r.note = L("加密保存在这台 Mac，AI 看不到内容"); r.yes = L("存储"); r.no = L("取消"); r.limit = 600
    let got = try dialog(r)
    guard got.reply == .yes else { log("没有填", c.id, names.joined(separator: ",")); throw fail(L("用户没有填 \(names.joined(separator: comma))，什么都没有保存。")) }
    let new = got.values.mapValues { $0.trimmed.contains("\n") ? $0 : $0.trimmed }
    try saveSecrets(c, new); log("ask", c.id, L("已存 ") + names.joined(separator: comma))
    out(L("已存：\(names.joined(separator: comma))（权限：\(english ? toEnglish("权限", lv).v : lv)）")); return 0
}

/// 在 AI KeyBox 里打开这张卡片：里面解锁过就直接显示，不用每次输登录密码。开着的是旧版、不认识这个请求时，改用弹窗。
func openInApp(_ id: String) -> Bool {
    #if DEBUG
    if let d = Fake.dir { if Place.env["KNOKEY_APP"] != nil { Fake.note("opened", id); return true }; _ = d; return false }
    #endif
    let me = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
    let app = me.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app", let u = URL(string: "knokey://card/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? "")),
          let made = (try? fm.attributesOfItem(atPath: me.path))?[.creationDate] as? Date else { return false }
    for r in NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.tgwind.knokey") where (r.launchDate ?? .distantPast) < made { return false }
    let done = DispatchSemaphore(value: 0); var ok = false
    NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, e in ok = e == nil; done.signal() }
    return done.wait(timeout: .now() + 15) == .success && ok
}
func reveal(_ a: [String]) throws -> Int32 {
    guard let id = a.first, !id.hasPrefix("-") else { throw fail(L("用法：key reveal <卡片> [字段…]")) }
    let c = try readCard(id), have = stored(c.id), names = a.count > 1 ? Array(a.dropFirst()) : c.secrets.filter { have[$0] != nil }
    if try level(c) == "禁止" { throw fail(L("「\(c.name)」设为禁止，请用户自己在 AI KeyBox 里看。")) }
    if names.isEmpty { throw fail(L("「\(c.name)」还没有存密钥。")) }
    let miss = names.filter { !c.secrets.contains($0) || have[$0] == nil }
    if !miss.isEmpty { throw fail(L("「\(c.name)」没有存：\(miss.map(mask).joined(separator: comma))")) }
    let list = names.joined(separator: comma), who = D(caller()), ring: Keyring
    if openInApp(c.id) { log("弹窗显示", c.id, list); out(L("已在 AI KeyBox 里打开「\(c.name)」给用户看。内容不在这里输出。")); return 0 }
    do { ring = Keyring(try askOwner(L("在屏幕上显示「\(c.name)」的 \(list)（\(who) 请求）"))) } catch { log("被拒绝", c.id, L("弹窗显示 ") + list); throw error }
    log("弹窗显示", c.id, list)
    var r = Request(title: L("\(asker())请你查看密钥"), verified: Grant.state.caller != nil, icon: callerIcon(), cards: [item(c)], note: L("拷贝后 30 秒从剪贴板清除"), no: L("关闭"), limit: 60)
    r.shown = try names.map { n in guard let v = try ring.open(have[n]!)[n] else { throw fail(L("\(n) 解不开，请重新填一次。")) }; return [n, v] }
    _ = try dialog(r); Clip.clear()
    out(L("已在用户屏幕上显示：\(list)。内容不在这里输出。")); return 0
}

// MARK: 找明文、导入
let skipDirs: Set = [".git", "node_modules", ".dart_tool", "build", "Pods", "__pycache__", ".venv", "venv"]
let binary: Set = ["png", "jpg", "jpeg", "gif", "webp", "pdf", "docx", "xlsx", "pptx", "zip", "gz", "mp4", "mov", "mp3", "wav", "ttf", "woff", "woff2", "db", "sqlite", "blend", "ico", "icns", "glb"]
func scanFiles(_ paths: [String]) throws -> [String] {
    var found: [String] = []
    func walk(_ d: String) {
        for n in ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() {
            let p = d + "/" + n
            guard let t = (try? fm.attributesOfItem(atPath: p))?[.type] as? FileAttributeType else { continue }
            if t == .typeDirectory { if !skipDirs.contains(n) { walk(p) } }
            else if t == .typeRegular, !binary.contains((n as NSString).pathExtension.lowercased()) { found.append(p) }
        }
    }
    for a in paths {
        let p = (a as NSString).expandingTildeInPath; var dir: ObjCBool = false
        guard fm.fileExists(atPath: p, isDirectory: &dir) else { throw fail(L("没有这个目录或文件：\(p)")) }
        if dir.boolValue { walk(p) } else { found.append(p) }
    }
    return found
}
func scan(_ a: [String]) throws -> Int32 {
    guard !a.isEmpty else { throw fail(L("用法：key scan <目录或文件…>")) }
    var files = 0, hits = 0
    for p in try scanFiles(a) {
        guard let d = fm.contents(atPath: p), d.count <= 2_000_000, !d.prefix(4096).contains(0) else { continue }
        let t = String(decoding: d, as: UTF8.self); var seen: [Int: (Int, String)] = [:]
        for m in matches(t) where seen[m.range.location] == nil { seen[m.range.location] = (t.ns.substring(to: m.range.location).utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }, m.name) }
        if seen.isEmpty { continue }
        files += 1; hits += seen.count; out(p)
        for l in Set(seen.values.map { "\($0.0)|\($0.1)" }).map({ $0.components(separatedBy: "|") }).sorted(by: { (Int($0[0])!, $0[1]) < (Int($1[0])!, $1[1]) }) { out(L("  第 \(l[0]) 行  \(l[1])")) }
    }
    out(hits > 0 ? L("共 \(files) 个文件、\(hits) 处疑似明文密钥。按格式匹配，会有误报和漏报。") : L("没有发现明文密钥。"))
    return hits > 0 ? 1 : 0
}

struct Item: Decodable { let 笔记, 卡片, 变量: String; let 小节, 字段, 正则, 改成, 否则: String?; let 比对, 纯文本: Bool? }
/// 计划文件的字段名中英文都认。
func readPlan(_ d: Data) -> [Item]? {
    let names = ["note": "笔记", "card": "卡片", "variable": "变量", "section": "小节", "field": "字段", "regex": "正则", "replace": "改成", "otherwise": "否则", "compare": "比对", "plain": "纯文本"]
    guard let a = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return nil }
    let b = a.map { o in Dictionary(o.map { (names[$0.key] ?? $0.key, $0.value) }) { x, _ in x } }
    return (try? JSONSerialization.data(withJSONObject: b)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) }
}
struct Job { let it: Item; var card: String; let value: String; let at, cut: NSRange; var done = false }

func locate(_ t: String, _ it: Item) throws -> (String, NSRange, NSRange) {
    let ns = t.ns; var part = NSRange(location: 0, length: ns.length)
    if let h = it.小节, !h.isEmpty {
        let hits = regex("(?m)^(#{1,6}) +(.+?) *$").matches(in: t, range: part).filter { ns.substring(with: $0.range(at: 2)) == h }
        guard hits.count == 1 else { throw fail(L("小节「\(h)」找到 \(hits.count) 处，应该正好 1 处。")) }
        let s = hits[0].range.location, from = NSMaxRange(hits[0].range)
        let e = regex("(?m)^#{1,\(hits[0].range(at: 1).length)} ").firstMatch(in: t, range: NSRange(location: from, length: ns.length - from))?.range.location ?? ns.length
        part = NSRange(location: s, length: e - s)
    }
    let place = "\(it.笔记) / \((it.小节 ?? "").isEmpty ? L("全文") : it.小节!) / \(it.字段 ?? L("正则"))", rx: NSRegularExpression
    if let f = it.字段 {
        let n = NSRegularExpression.escapedPattern(for: f)
        rx = regex(#"(?m)^[ \t]*(?:[-*] +)?\**\#(n)\** *[:：]\**[ \t]*(\S.*?)[ \t]*$|^[ \t]*\| *\#(n) *\|[ \t]*([^|\n]*?)[ \t]*\|"#)
    } else {
        guard let r = it.正则.flatMap({ try? NSRegularExpression(pattern: $0) }), r.numberOfCaptureGroups > 0 else { throw fail(L("\(place)：正则写得不对，要带一个括号。")) }
        rx = r
    }
    let hits = rx.matches(in: t, range: NSRange(location: 0, length: ns.length)).filter { $0.range.location >= part.location && NSMaxRange($0.range) <= NSMaxRange(part) }
    guard hits.count == 1 else { throw fail(L("\(place)：找到 \(hits.count) 处，应该正好 1 处。")) }
    let g = hits[0].range(at: 1).location != NSNotFound || rx.numberOfCaptureGroups < 2 ? 1 : 2; var at = hits[0].range(at: g)
    let cut = (it.改成 ?? "").isEmpty ? at : hits[0].range
    if at.length > 2, ns.character(at: at.location) == 96, ns.character(at: NSMaxRange(at) - 1) == 96 { at = NSRange(location: at.location + 1, length: at.length - 2) }
    let v = ns.substring(with: at)
    if v.count < 4 || v.range(of: #"[\s`\x{4e00}-\x{9fff}]"#, options: .regularExpression) != nil { throw fail(L("\(place)：这里不像一个密钥（可能已经搬走，或后面带了说明），请人工看一下。")) }
    return (v, at, cut)
}

func importNotes(_ a: [String]) throws -> Int32 {
    let files = a.filter { $0 != "--apply" }
    guard files.count == 1 else { throw fail(L("用法：key import <计划.json> [--apply]")) }
    guard let d = fm.contents(atPath: files[0]), let plan = readPlan(d) else { throw fail(L("计划文件读不了，或者格式不对：\(files[0])")) }
    let root = (Place.box as NSString).deletingLastPathComponent, full = { (p: String) in p.hasPrefix("/") ? p : root + "/" + p }
    var notes: [(p: String, raw: Data, text: String)] = [], jobs: [Job] = []
    for it in plan {
        if !notes.contains(where: { $0.p == it.笔记 }) {
            guard let raw = fm.contents(atPath: full(it.笔记)), let t = String(data: raw, encoding: .utf8) else { throw fail(L("读不了笔记：\(it.笔记)")) }
            notes.append((it.笔记, raw, t))
        }
        let (v, at, cut) = try locate(notes.first { $0.p == it.笔记 }!.text, it)
        _ = try readCard(it.卡片)
        guard isVar(it.变量) else { throw fail(L("变量名不对：\(it.变量)")) }
        jobs.append(Job(it: it, card: it.卡片, value: v, at: at, cut: cut))
    }
    for n in notes {
        let s = jobs.filter { $0.it.笔记 == n.p }.map(\.cut).sorted { $0.location < $1.location }
        if zip(s, s.dropFirst()).contains(where: { NSMaxRange($0) > $1.location }) { throw fail(L("\(n.p)：有两条计划指向同一个位置。")) }
    }
    let head = { (j: Job) in (j.it.小节 ?? "").isEmpty ? L("全文") : j.it.小节! }
    guard a.contains("--apply") else {
        for j in jobs { out(L("找到  \(j.it.笔记) / \(head(j))  ->  \(j.card).\(j.it.变量)")) }
        out(L("共 \(jobs.count) 处。没有改动任何东西，加 --apply 才执行。")); return 0
    }
    // 1. 写着「比对」的，先和已存的比；不同就按「否则」存到另一张卡
    var old: [String: [String: String]] = [:]; let ring = Keyring(L("核对旧笔记里的密钥"))
    for id in Set(jobs.filter { $0.it.比对 == true }.map(\.card)).sorted() {
        let c = try readCard(id), have = stored(id)
        if have.values.contains(where: { $0.level == "ask" }) {
            guard try dialog(Request(title: L("核对旧笔记里的密钥？"), text: L("看它和已存的是不是同一把，结果只显示一样或不一样。"), cards: [item(c)], note: L("放行后，系统会再要登录密码"), yes: L("放行这一次"))).reply == .yes else { throw fail(L("没有放行，已停止。笔记没有改动。")) }
        }
        old[id] = [:]; for (n, r) in have { old[id]![n] = try ring.open(r)[n] }
        log("核对", id, L("和旧笔记比对"))
    }
    let groups = Dictionary(grouping: jobs.indices.filter { jobs[$0].it.比对 == true }) { "\(jobs[$0].it.笔记)\u{0}\(jobs[$0].it.小节 ?? "")\u{0}\(jobs[$0].card)" }
    for (_, g) in groups.sorted(by: { $0.key < $1.key }) {   // ID 和密钥是一对，要一起比
        let same = g.allSatisfy { old[jobs[$0].card]![jobs[$0].it.变量] == jobs[$0].value }, j = jobs[g[0]]
        out(L("\(j.it.笔记) / \(head(j))：和 \(j.card) 已存的\(same ? L("一样") : L("不一样"))"))
        for i in g { if same { jobs[i].done = true } else if let o = jobs[i].it.否则 { jobs[i].card = o } else { throw fail(L("和已存的不一样，又没写「否则」存到哪里，已停止。笔记没有改动。")) } }
    }
    // 2. 加密，并当场解开比对
    var todo: [String: [String: String]] = [:]
    for j in jobs where !j.done {
        if let v = todo[j.card]?[j.it.变量], v != j.value { throw fail(L("\(j.card).\(j.it.变量) 在不同笔记里的值不一样，已停止。笔记没有改动。")) }
        todo[j.card, default: [:]][j.it.变量] = j.value
    }
    for (id, new) in todo { let both = Set(new.keys).intersection(stored(id).keys).sorted(); if !both.isEmpty { throw fail(L("\(id) 已经有 \(both.joined(separator: comma))，不覆盖，已停止。笔记没有改动。")) } }
    for (id, new) in todo.sorted(by: { $0.key < $1.key }) {
        try saveSecrets(readCard(id), new); let names = new.keys.sorted().joined(separator: comma)
        log("导入", id, L("已存 ") + names); out(L("已加密并比对一致：\(id)（\(names)）"))
    }
    #if DEBUG
    if let p = Place.env["KNOKEY_TOUCH"] { try! ((fm.contents(atPath: p) ?? Data()) + Data("新的一行\n".utf8)).write(to: URL(fileURLWithPath: p)) }
    #endif
    // 3. 改笔记：换回去必须和原文逐字节一致，才写入
    for n in notes {
        let new = NSMutableString(), back = NSMutableString(), t = n.text.ns; var pos = 0
        let mine = jobs.filter { $0.it.笔记 == n.p }.sorted { $0.cut.location < $1.cut.location }
        for j in mine {
            let before = t.substring(with: NSRange(location: pos, length: j.cut.location - pos))
            new.append(before + ((j.it.改成 ?? "").isEmpty ? (j.it.纯文本 == true ? L("见 key show \(j.card)") : L("见 `key show \(j.card)`")) : j.it.改成!))
            back.append(before + t.substring(with: NSRange(location: j.cut.location, length: j.at.location - j.cut.location)) + j.value + t.substring(with: NSRange(location: NSMaxRange(j.at), length: NSMaxRange(j.cut) - NSMaxRange(j.at))))
            pos = NSMaxRange(j.cut)
        }
        new.append(t.substring(from: pos)); back.append(t.substring(from: pos))
        let f = full(n.p)
        guard Data((back as String).utf8) == n.raw, fm.contents(atPath: f) == n.raw else { throw fail(L("\(n.p)：核对没通过，或刚被别处改过，没有写入。密钥已经存好，请人工处理这篇。")) }
        let mode = ((try fm.attributesOfItem(atPath: f))[.posixPermissions] as? Int) ?? 0o600
        try writePrivate(f, Data((new as String).utf8), mode: mode); try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: f)
        out(L("已改笔记：\(n.p)（\(mine.count) 处）"))
    }
    // 4. 看别处还有没有同样的明文。AI KeyBox 直接放在用户目录下时，只搜笔记所在的文件夹
    let long = jobs.filter { $0.value.utf8.count >= 8 }, short = jobs.count - long.count; var left: [String] = []
    let dirs = Set(notes.map { n -> String in let f = full(n.p), d = (f as NSString).deletingLastPathComponent; return d == Place.home ? f : d }).sorted()
    var seen = Set<String>()
    for f in try scanFiles(root == Place.home ? [Place.box] + dirs : [root]) where seen.insert(f).inserted {
        guard let d = fm.contents(atPath: f), d.count <= 20_000_000, long.contains(where: { d.range(of: Data($0.value.utf8)) != nil }) else { continue }
        for (i, line) in d.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            for n in Set(long.filter { line.range(of: Data($0.value.utf8)) != nil }.map { "\($0.card).\($0.it.变量)" }).sorted() { left.append(L("  \(f.hasPrefix(root + "/") ? String(f.dropFirst(root.count + 1)) : f) 第 \(i + 1) 行  \(n)")) }
        }
    }
    out(L("别处还有同样的明文 \(left.count) 处\(left.isEmpty ? L("。") : L("："))"))
    if !left.isEmpty { out(left.joined(separator: "\n")) }
    if short > 0 { out(L("有 \(short) 个密钥太短，搜了会误报，没有搜。")) }
    return 0
}

// MARK: 启用
/// 让用户粘贴恢复钥匙。没填就是空的。
func typed(_ title: String, _ text: String) throws -> String {
    try dialog(Request(title: title, text: text, inputs: [Request.Input(name: "RECOVERY", title: L("恢复钥匙"))], yes: L("继续"), no: L("取消"), limit: 600)).values["RECOVERY"]?.filter { !$0.isWhitespace }.uppercased() ?? ""
}
func start(_ a: [String]) throws -> Int32 {
    if !recipients("ask").isEmpty { out(L("已经初始化过，目录是 \(Place.box)。换电脑请用 key restore。")); return 0 }
    try chooseBox(a.first)
    if !recipients("ask").isEmpty { throw fail(L("这个目录里已经有密文，请用 key restore。")) }
    let id = Age.newRecovery()
    #if DEBUG
    if let d = Fake.dir {
        try id.write(toFile: d + "/recovery", atomically: true, encoding: .utf8); let u = URL(fileURLWithPath: d + "/answers")
        if (try? JSONDecoder().decode([String?].self, from: Data(contentsOf: u)))?.isEmpty != false { try JSONEncoder().encode([id]).write(to: u) }
    }
    #endif
    let save = Request(title: L("存好恢复钥匙"), text: L("这台 Mac 坏了，只能靠它找回密钥。\n请存进「密码」App，不要发给任何人。"), shown: [["", id]], note: L("只显示这一次，这台电脑上不留"), yes: L("我已存好"), no: L("取消"), limit: 1800)
    guard try dialog(save).reply == .yes else { throw fail(L("已取消，什么都没有保存。")) }
    guard try typed(L("核对恢复钥匙"), L("从你存的地方拷贝，粘贴到这里，确认真的存好了。")) == id else { throw fail(L("粘贴的内容和恢复钥匙不一致，没有启用。请重新运行 key init，会换一把新的。")) }
    try enable(id); out(L("初始化完成，恢复钥匙已演练通过。下一步：key ask <卡片>")); return 0
}
func restoreHere(_ a: [String]) throws -> Int32 {
    try chooseBox(a.first)
    if recipients("ask").isEmpty { throw fail(L("\(Place.box) 里没有密文。先把原来的整个目录拷过来，或者用 key init 从头开始。")) }
    let n = try restore(try typed(L("用恢复钥匙启用这台 Mac"), L("AGE-SECRET-KEY- 开头的那一串。")))
    out(L("已在这台电脑启用，\(n) 张卡片的密钥可以使用。")); return 0
}
func apiCommand(_ a: [String]) -> Int32 {
    do {
        guard a.count == 1 else { throw fail(L("没有这个接口。")) }
        let d = FileHandle.standardInput.readDataToEndOfFile()
        out(json(try api(a[0], (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])))
    } catch { out(json(["error": error.localizedDescription])) }
    return 0
}

// ssh 要密码时调用本程序，密码来自当次的环境变量
if ProcessInfo.processInfo.environment["KNOKEY_ASKPASS"] == "1", let p = ProcessInfo.processInfo.environment["SSH_PASSWORD"] {
    guard let q = CommandLine.arguments.dropFirst().first?.lowercased(), q.contains("password") || q.contains("密码") else { exit(1) }   // 问别的一律不答
    print(p); exit(0)
}
setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let commands: [String: ([String]) throws -> Int32] = ["find": find, "show": show, "connect": connect, "run": run, "ask": ask, "reveal": reveal, "scan": scan, "import": importNotes, "init": start, "restore": restoreHere, "api": apiCommand,
    "new": { a in
        guard a.count == 3, case let kind = toInner("类型", a[1]).v, fieldsOf.contains(where: { $0.k == kind }) else { throw fail(L("用法：key new <卡片id> <类型> <名称>。类型：") + typeNames()) }
        try newCard(a[0], kind, a[2]); out(L("已建：\(part(Place.box, "卡片") + "/\(a[0]).md")\n密钥字段写成「大写名: secret」，再运行 key ask \(a[0])。")); return 0
    }]
guard let name = args.first, !["-h", "--help", "help"].contains(name) else { out(usage); exit(0) }
guard let c = commands[name] else { warn(L("没有这个命令：\(name)。运行 key 看用法。")); exit(2) }
do { let code = try c(Array(args.dropFirst())); fflush(stdout); exit(code) } catch { fflush(stdout); warn(error.localizedDescription); exit(2) }
