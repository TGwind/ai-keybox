// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 中英文。源码里的文字用中文写，英文在 English.swift 里对照。命令、桌面软件和授权小程序共用。
import Foundation

enum Lang {
    #if DEBUG
    static let file = (ProcessInfo.processInfo.environment["KNOKEY_KEYS"] ?? "/nonexistent") + "/lang"
    #else
    static let file = FileManager.default.homeDirectoryForCurrentUser.path + "/.config/knokey/lang"
    #endif
    /// 用户在设置里选的："zh"、"en"，空的就是跟随系统。
    static var chosen: String {
        #if DEBUG
        if let l = ProcessInfo.processInfo.environment["KNOKEY_LANG"] { return l }
        #endif
        return ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let english = ["en", "zh"].contains(chosen) ? chosen == "en" : Locale.preferredLanguages.first?.hasPrefix("zh") != true
    static let locale = Locale(identifier: english ? "en_US" : "zh_CN")
}
let english = Lang.english

/// 带插值的一句话。「共 \(n) 张」记成「共 {0} 张」，到对照表里找英文。
struct Phrase: ExpressibleByStringInterpolation {
    var key: String, args: [String] = []
    init(stringLiteral s: String) { key = s }
    init(stringInterpolation i: StringInterpolation) { key = i.key; args = i.args }
    struct StringInterpolation: StringInterpolationProtocol {
        var key = "", args: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ s: String) { key += s }
        mutating func appendInterpolation<T>(_ v: T) { key += "{\(args.count)}"; args.append("\(v)") }
    }
}
private let slot = try! NSRegularExpression(pattern: #"\{(\d+)(?:\?([^:}]*):([^}]*))?\}"#)
/// {0} 换成第一个值；{0?card:cards} 按第一个值是不是 1 选单复数。只换一遍，值里有花括号也不会再换。
private func fill(_ t: String, _ args: [String]) -> String {
    guard !args.isEmpty else { return t }
    let s = t as NSString; var out = "", at = 0
    for m in slot.matches(in: t, range: NSRange(location: 0, length: s.length)) {
        out += s.substring(with: NSRange(location: at, length: m.range.location - at)); at = NSMaxRange(m.range)
        guard let i = Int(s.substring(with: m.range(at: 1))), i < args.count else { out += s.substring(with: m.range); continue }
        out += m.range(at: 2).location == NSNotFound ? args[i] : s.substring(with: m.range(at: args[i] == "1" ? 2 : 3))
    }
    return out + s.substring(from: at)
}
func L(_ p: Phrase) -> String { fill(english ? words[p.key] ?? p.key : p.key, p.args) }
/// 内部固定用中文的词（类型、权限、使用记录里的动作），显示时换成当前语言；不认识的原样返回。
func D(_ s: String) -> String { english ? words[s] ?? s : s }
/// 使用记录里的说法。中文和按钮一样，英文要用过去式，对照表里前面带「记录 」。
func done(_ s: String) -> String { english ? words["记录 " + s] ?? D(s) : s }
/// 几样东西并列时的分隔。
let comma = english ? ", " : "、"

/// 使用记录在英文的数据文件夹里用英文写，读出来换回内部的词。
let logWords = ["时间": "time", "谁": "who", "动作": "action", "卡片": "card", "详情": "detail", "终端": "terminal", "管理软件": "app",
                "被拒绝": "denied", "没人点": "unanswered", "没有填": "not-filled", "弹窗显示": "reveal", "改地址": "address-changed", "核对": "compare", "导入": "import", "长期授权": "grant",
                "取消授权": "revoke", "恢复询问": "ask-again", "改卡片": "edit-card", "新建": "new", "填密钥": "set-secret", "删密钥": "delete-secret", "改权限": "set-permission",
                "本人解锁": "user-unlock", "本人查看": "user-view", "本人复制": "user-copy"]

// MARK: 文件里的写法。程序内部一律用中文名，读写文件时换
let fileKeys = ["名称": "name", "类型": "type", "环境": "env", "归属": "owner", "权限": "permission", "核验": "verified", "引用": "uses", "私钥文件": "key_file",
                "型号": "model", "系统": "os", "引擎": "engine", "数据库": "database", "控制台": "console", "网址": "url", "账号": "account"]
let fileValues = ["类型": ["服务器": "server", "机器配置": "machine", "环境配置": "environment", "数据库": "database", "云账号": "cloud", "Webhook": "webhook", "网页账号": "login"],
                  "权限": ["自动": "auto", "问我": "ask", "必问": "always-ask", "禁止": "never"], "归属": ["个人": "personal", "公司": "company"]]
func flip(_ d: [String: String]) -> [String: String] { Dictionary(uniqueKeysWithValues: d.map { ($1, $0) }) }
private let backKeys = flip(fileKeys), backValues = fileValues.mapValues(flip)
func toEnglish(_ k: String, _ v: String) -> (k: String, v: String) { (fileKeys[k] ?? k, fileValues[k]?[v] ?? v) }
func toInner(_ k: String, _ v: String) -> (k: String, v: String) { let n = backKeys[k] ?? k; return (n, backValues[n]?[v.lowercased()] ?? v) }

/// 数据文件夹里的名字：卡片、密文、使用记录.log。原来是哪种就一直用哪种，新建的跟当前语言走。
func part(_ box: String, _ name: String) -> String {
    let fm = FileManager.default, en = !fm.fileExists(atPath: box + "/卡片") && (english || fm.fileExists(atPath: box + "/cards"))
    return box + "/" + (en ? ["卡片": "cards", "密文": "secrets", "使用记录.log": "usage.log"][name] ?? name : name)
}
/// 卡片用哪种语言写的：看有没有中文的名称、类型、权限。
func englishCard(_ head: String) -> Bool {
    head.range(of: "(?m)^(名称|类型|权限) *:", options: .regularExpression) == nil && head.range(of: "(?m)^(name|type|permission) *:", options: .regularExpression) != nil
}
