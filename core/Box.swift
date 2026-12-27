// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 卡片、密文和明文特征。文件格式与 Python 版相同。
import CryptoKit
import Foundation

func fail(_ s: String) -> Oops { Oops(text: s) }
let fm = FileManager.default

struct Place {
    #if DEBUG
    static let env = ProcessInfo.processInfo.environment
    static let home = env["KNOKEY_HOME"] ?? fm.homeDirectoryForCurrentUser.path
    static let keys = env["KNOKEY_KEYS"] ?? home + "/.config/knokey"
    static let first = env["KNOKEY_BOX"] ?? home + "/AI-KeyBox"
    #else
    static let home = fm.homeDirectoryForCurrentUser.path
    static let keys = home + "/.config/knokey"
    static let first = FileManager.default.fileExists(atPath: home + "/Knokey/密文") ? home + "/Knokey" : home + "/AI-KeyBox"   // 改名前的数据留在原处
    #endif
    static var box: String = (try? readText(keys + "/box"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? first
}

func readText(_ p: String) throws -> String {
    guard let d = fm.contents(atPath: p) else { throw fail(L("读不了文件：\(p)")) }
    return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
}
/// 先写临时文件再替换，中途断电也不会剩半个文件。
func writePrivate(_ p: String, _ data: Data, mode: Int = 0o600) throws {
    let tmp = (p as NSString).deletingLastPathComponent + "/tmp" + UUID().uuidString.prefix(8)
    guard fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: mode]) else { throw fail(L("写不了文件：\(p)")) }
    if rename(tmp, p) != 0 { try? fm.removeItem(atPath: tmp); throw fail(L("写不了文件：\(p)")) }
}
func writePrivate(_ p: String, _ s: String) throws { try writePrivate(p, Data(s.utf8)) }

extension String {
    var ns: NSString { self as NSString }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func full(_ rx: String) -> Bool { range(of: "^(?:\(rx))$", options: .regularExpression) != nil && !hasSuffix("\n") }
}
func regex(_ s: String) -> NSRegularExpression { try! NSRegularExpression(pattern: s) }
func today() -> String { stamp("yyyy-MM-dd") }
func stamp(_ f: String) -> String { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d.string(from: Date()) }

// MARK: 明文特征
let hidden = L("[已遮盖]")
let patterns: [(name: String, rx: NSRegularExpression, valued: Bool)] = [
    (L("DigitalOcean 令牌"), #"\bdo[opr]_v1_([0-9a-f]{64})\b"#),
    (L("私钥"), #"-----BEGIN [A-Z ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----)?"#),
    (L("GitHub 令牌"), #"\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{20,}"#),
    (L("sk- 类 API 密钥"), #"\bsk-[A-Za-z0-9_\-]{20,}"#),
    (L("阿里云 AccessKey ID"), #"\bLTAI[A-Za-z0-9]{12,}"#),
    ("AWS AccessKey ID", #"\bAKIA[A-Z0-9]{16}\b"#),
    (L("飞书 Webhook"), #"open\.feishu\.cn/open-apis/bot/v2/hook/[0-9a-f\-]{20,}"#),
    (L("age 私钥"), #"AGE-SECRET-KEY-(?:PQ-)?1[A-Z0-9]{20,}"#),
    (L("带密码的连接串"), #"\b[a-z][a-z0-9+]{2,20}://[^\s:/@]*:(?<v>[^\s@/]{3,})@"#),
    (L("疑似密码"), #"(?i)(?:密码|口令|password|passwd|pwd)[`*\s"']{0,4}(?:[:：=|]|为|是)[`*\s|"']{0,4}(?<v>[A-Za-z0-9!@#$%^&*()_+\-=.]{6,})"#),
    (L("疑似密钥"), #"(?i)(?:secret|api[_-]?key|token|access[_-]?key|appsecret|密钥|令牌)[`*\s"']{0,4}[:：=|][`*\s"'|]{0,4}(?<v>[A-Za-z0-9_\-./+=]{16,})"#),
].map { ($0.0, regex($0.1), $0.1.contains("(?<v>")) }
let placeholder = regex(#"(?i)example|your|xxx|process\.env|os\.environ|\*\*|<|\$\{?[A-Z_]|REDACTED|changeme|placeholder"#)

func matches(_ text: String) -> [(name: String, range: NSRange)] {
    let all = NSRange(location: 0, length: text.ns.length)
    return patterns.flatMap { p in
        p.rx.matches(in: text, range: all).compactMap { m in
            guard p.valued else { return (p.name, m.range) }
            let r = m.range(withName: "v"), v = text.ns.substring(with: r)
            if v.rangeOfCharacter(from: .decimalDigits) == nil || placeholder.firstMatch(in: v, range: NSRange(location: 0, length: v.ns.length)) != nil { return nil }
            return (p.name, r)
        }
    }
}
/// 把看起来像密钥的内容遮掉。防误泄露用，挡不住故意转码。
func mask(_ text: String) -> String {
    var spans: [NSRange] = []
    for r in matches(text).map(\.range).sorted(by: { ($0.location, $0.length) < ($1.location, $1.length) }) {
        if let l = spans.last, r.location <= NSMaxRange(l) { spans[spans.count - 1] = NSUnionRange(l, r) } else { spans.append(r) }
    }
    let out = NSMutableString(string: text)
    for r in spans.reversed() { out.replaceCharacters(in: r, with: hidden) }
    return out as String
}

// MARK: 卡片
struct Card {
    let id: String
    var f: [(k: String, v: String)]
    var body: String
    var path: String { part(Place.box, "卡片") + "/\(id).md" }
    subscript(_ k: String) -> String? { f.first { $0.k == k }?.v }
    var name: String { self["名称"] ?? id }
    var secrets: [String] { f.filter { isVar($0.k) && $0.v == "secret" }.map(\.k) }
    var plain: [(k: String, v: String)] { f.filter { isVar($0.k) && $0.v != "secret" } }
}
func isVar(_ s: String) -> Bool { s.full("[A-Z][A-Z0-9_]+") }
func isID(_ s: String) -> Bool { s.full("[a-z0-9][a-z0-9-]{0,60}") }

func parseCard(_ id: String) throws -> Card {
    let path = part(Place.box, "卡片") + "/\(id).md", t = try readText(path).ns
    let end = t.hasPrefix("---\n") && t.length > 4 ? t.range(of: "\n---", range: NSRange(location: 4, length: t.length - 4)) : NSRange(location: NSNotFound, length: 0)
    guard end.location != NSNotFound else { throw fail(L("卡片格式不对，开头要有 --- 属性区：\(path)")) }
    let head = t.substring(with: NSRange(location: 4, length: end.location - 4)), en = englishCard(head)
    var c = Card(id: id, f: [], body: t.substring(from: NSMaxRange(end)).trimmed)
    for line in head.components(separatedBy: "\n") where !line.trimmed.isEmpty && !line.trimmed.hasPrefix("#") {
        guard let i = line.firstIndex(of: ":") else { throw fail(L("卡片 \(id).md 有一行看不懂：\(mask(line))")) }
        var k = String(line[..<i]).trimmed, v = String(line[line.index(after: i)...]).trimmed
        if en { (k, v) = toInner(k, v) }
        if let at = c.f.firstIndex(where: { $0.k == k }) { c.f[at].v = v } else { c.f.append((k, v)) }
    }
    c.f.removeAll { $0.k == "id" }
    return c
}
func allCards() throws -> [Card] {
    let names = ((try? fm.contentsOfDirectory(atPath: part(Place.box, "卡片"))) ?? []).filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }.sorted()
    return try names.map { try parseCard(String($0.dropLast(3))) }
}
func readCard(_ id: String) throws -> Card {
    guard isID(id) else { throw fail(L("卡片 id 只能用小写字母、数字和连字符：\(id)")) }
    guard fm.fileExists(atPath: part(Place.box, "卡片") + "/\(id).md") else {
        let near = try allCards().map(\.id).filter { $0.contains(id.components(separatedBy: "-")[0]) }
        throw fail(L("没有这张卡片：\(id)") + (near.isEmpty ? L("。用 key find 查一下") : L("。相近的有：") + near.joined(separator: comma)))
    }
    return try parseCard(id)
}
func writeCard(_ id: String, _ fields: [(k: String, v: String)], _ body: String) throws {
    let p = part(Place.box, "卡片") + "/\(id).md", en = (try? readText(p)).map { englishCard($0.components(separatedBy: "\n---")[0]) } ?? english   // 原来是哪种语言就还写哪种
    try writePrivate(p, "---\n" + fields.filter { $0.k != "id" }.map { en ? toEnglish($0.k, $0.v) : $0 }.map { "\($0.k): \($0.v)" }.joined(separator: "\n") + "\n---\n\n\(body.trimmed)\n")
}
func level(_ c: Card) throws -> String {
    let v = c["权限"] ?? "问我"
    guard levels[v] != nil else { throw fail(L("卡片 \(c.id) 的权限只能写 自动、问我、必问、禁止，现在是：\(v)")) }
    return v
}
let levels = ["自动": "auto", "问我": "ask", "必问": "ask", "禁止": "ask"]
func withLevel(_ c: Card, _ want: String) -> [(k: String, v: String)] {
    c.f.map { ($0.k, $0.k == "权限" ? want : $0.v) } + (c["权限"] == nil ? [("权限", want)] : [])
}

// MARK: 密文
struct Row { var level, value, date: String }
let rowRx = regex(#"(?m)^([A-Z][A-Z0-9_]+) = \{ provider = "(auto|ask)", value = "([^"]+)", json_path = "\1", description = "([^"]*)"(, as_file = true)? \}$"#)

func stored(_ id: String) -> [String: Row] {
    guard let t = try? readText(part(Place.box, "密文") + "/\(id).toml") else { return [:] }
    var out: [String: Row] = [:]
    for m in rowRx.matches(in: t, range: NSRange(location: 0, length: t.ns.length)) {
        let g = { t.ns.substring(with: m.range(at: $0)) }
        out[g(1)] = Row(level: g(2), value: g(3), date: g(4))
    }
    return out
}
func writeStore(_ id: String, _ rows: [String: Row]) throws {
    let lines = rows.sorted { $0.key < $1.key }.map { k, r in
        "\(k) = { provider = \"\(r.level)\", value = \"\(r.value)\", json_path = \"\(k)\", description = \"\(r.date)\"\(k == "SSH_PRIVATE_KEY" ? ", as_file = true" : "") }"
    }
    try writePrivate(part(Place.box, "密文") + "/\(id).toml", (["import = [\"./providers.toml\"]", "", "[secrets]"] + lines).joined(separator: "\n") + "\n")
}
func recipients(_ level: String) -> [String] {
    guard let t = try? readText(part(Place.box, "密文") + "/providers.toml"),
          let m = regex(#"\[providers\.\#(level)\][^\[]*recipients = (\[[^\]]*\])"#).firstMatch(in: t, range: NSRange(location: 0, length: t.ns.length)) else { return [] }
    return (try? JSONDecoder().decode([String].self, from: Data(t.ns.substring(with: m.range(at: 1)).utf8))) ?? []
}
func writeProviders(_ rec: [String: [String]]) throws {
    var t = "env = \"exec\"\nredact_exec = true\nif_missing = \"error\"\n"
    for l in ["auto", "ask"] {
        let list = rec[l]!.map { "\"\($0)\"" }.joined(separator: ", ")
        t += "\n[providers.\(l)]\ntype = \"age\"\nrecipients = [\(list)]\nkey_file = \"\((Place.keys + "/\(l).txt").replacingOccurrences(of: Place.home + "/", with: "~/"))\"\n"
    }
    try writePrivate(part(Place.box, "密文") + "/providers.toml", t)
}
/// 加密后马上解开比对。用一把只在内存里、用完就丢的钥匙，免得每张卡都要用户输登录密码。
func sealChecked(_ level: String, _ values: [String: String], strict: Bool = false) throws -> String {
    try Pins.check()
    let grant = strict ? Grant.pub : nil   // 必问、禁止的，不加密给长期授权的钥匙：改卡片文件也绕不过去
    let once = Age.newRecovery(), rec = recipients(level).filter { $0 != grant }
    let cipher = try Age.seal(values, to: rec + [Age.publicOf(once)!])
    var back = try Age.open(cipher, with: [.recovery(Age.recovery(once)!)])
    #if DEBUG
    if Place.env["KNOKEY_FAULT"] != nil { back = [:] }   // 自检：假装解开的内容不对
    #endif
    guard back == values else { throw fail(L("加密后解开的内容和原文不一致，已停止。")) }
    let names = try Age.stanzas(Age.unb64(cipher)!).list.map { $0.args[0] }
    guard names.contains("piv-p256"), names.filter({ $0 == "X25519" }).count == 2 else { throw fail(L("密文里缺少本机钥匙或恢复钥匙，已停止。")) }
    return cipher
}
func strict(_ c: Card) throws -> Bool { try ["必问", "禁止"].contains(level(c)) }
/// 密码存的时候要发往哪里。和密码封在一起，别的程序改不了；连接前核对。
let boundKey = "_to"
func address(_ c: Card) -> String { ["类型", "引擎", "host", "port", "user"].map { c[$0] ?? "" }.joined(separator: " ").trimmed }
func bound(_ c: Card) -> [String: String] { (c["host"] ?? "").isEmpty ? [:] : [boundKey: address(c)] }
/// 普通字段会变成环境变量。这些名字能让命令加载别的程序，不接受。
func dangerous(_ k: String) -> Bool {
    ["PATH", "HOME", "SHELL", "IFS", "ENV", "BASH_ENV", "ZDOTDIR", "PROMPT_COMMAND", "NODE_OPTIONS", "PERL5OPT", "PERL5LIB", "RUBYOPT", "RUBYLIB", "SSH_ASKPASS", "JAVA_TOOL_OPTIONS", "EDITOR", "PAGER"].contains(k)
        || ["DYLD_", "LD_", "PYTHON", "GIT_", "KNOKEY_", "BUN_"].contains { k.hasPrefix($0) }
}
func saveSecrets(_ c: Card, _ new: [String: String]) throws {
    let l = levels[try level(c)]!, cipher = try sealChecked(l, new.merging(bound(c)) { $1 }, strict: strict(c))
    var have = stored(c.id)
    for n in new.keys { have[n] = Row(level: l, value: cipher, date: today()) }
    try writeStore(c.id, have)
    let missing = new.keys.sorted().filter { !c.secrets.contains($0) }
    if !missing.isEmpty { try writeCard(c.id, c.f + missing.map { ($0, "secret") }, c.body) }
}
func makeDirs() throws {
    for d in ["卡片", "密文"] { try fm.createDirectory(atPath: part(Place.box, d), withIntermediateDirectories: true) }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Place.box)
    if !fm.fileExists(atPath: Place.box + "/.gitignore") { let own = { (n: String) in (part(Place.box, n) as NSString).lastPathComponent }; try Data("\(own("使用记录.log"))\n\(own("密文"))/tmp*\n.DS_Store\n".utf8).write(to: URL(fileURLWithPath: Place.box + "/.gitignore")) }
}
