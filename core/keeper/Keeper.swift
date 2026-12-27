// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 授权保管员：单独的小程序，保管长期授权的钥匙，核对是哪个 Agent 在调用，只替授权过的 Agent 解密。
// 钥匙串只认写入它的那一份程序，内容变一个字节就不认。所以它编译一次就固定下来（keeper/Knokey），
// 以后各版原样带上，更新 AI KeyBox 不会让授权失效。非改不可时才重新编译，用户要重新授权一次。
// 用法：由 key 启动，标准输入输出一行一个 JSON。
import Foundation
import LocalAuthentication
import Security

@_silgen_name("csops") private func csops(_ pid: pid_t, _ op: UInt32, _ buf: UnsafeMutableRawPointer, _ size: Int) -> Int32

struct Who: Codable, Equatable { let id, name, identifier, team: String }
struct Item: Codable { let value: String; let extra: [String: String] }
/// extra：以后新认识的 Agent 由 key 传进来，不用改这个小程序。只用来认人，授权仍要本人输密码。
struct Ask: Codable { let op: String; var extra: [Who]?; var values: [String]?; var ids: [String]?; var path: String?; var items: [Item]?; var auto, ask: [String]? }
struct Reply: Codable {
    var error: String?
    var caller: Who?, granted: Bool?, lost: Bool?   // 是谁在调用（只有认得出签名的才有）、授权过没有、授权过但读不到了
    var agents: [String]?, others: [Who]?, before: [String]?, pub: String?, pins: [String]?
    var plain: [[String: String]]?, values: [String]?, recipients: [String]?, names: [String]?
}

@main enum Keeper {
    /// 钥匙串里的内容，别的程序读不到也改不了。
    struct Secret: Codable { var key: String; var agents: [String]; var others: [Who]; var pins: [String] }
    /// 文件里的都不是秘密。agents 只用来提示原来授权过谁，不当依据。
    struct Note: Codable { let account, pub: String; var agents: [String]? }
    static let service = "io.github.tgwind.knokey.grant"
    static let known = [Who(id: "claude", name: "Claude Code", identifier: "com.anthropic.claude-code", team: "Q6L2SF6YDW"),
                        Who(id: "codex", name: "Codex", identifier: "codex", team: "2DC432GLL2")]
    /// 这些程序什么脚本都能跑，授权给它们等于授权给所有人。
    static let tooWide = ["node", "bun", "deno", "python", "ruby", "perl", "java", "php", "terminal", "iterm", "ghostty", "kitty", "alacritty", "wezterm"]
    static let fm = FileManager.default
    #if DEBUG
    static let env = ProcessInfo.processInfo.environment
    static let fake = env["KNOKEY_FAKE"]
    static let keys = env["KNOKEY_KEYS"] ?? "/nonexistent"
    #else
    static let keys = fm.homeDirectoryForCurrentUser.path + "/.config/knokey"
    #endif
    static let file = keys + "/grant.json"
    static var note: Note? { fm.contents(atPath: file).flatMap { try? JSONDecoder().decode(Note.self, from: $0) } }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        while let l = readLine() {
            var r = Reply()
            do { r = try answer(JSONDecoder().decode(Ask.self, from: Data(l.utf8))) } catch { r.error = (error as? Oops)?.text ?? L("授权程序出错。") }
            FileHandle.standardOutput.write(try! JSONEncoder().encode(r) + Data("\n".utf8))
        }
    }
    static var extra: [Who] = []
    static func full(_ s: String, _ rx: String) -> Bool { s.range(of: "^(?:\(rx))$", options: .regularExpression) != nil && !s.hasSuffix("\n") }
    static func wide(_ id: String) -> Bool { id.lowercased().components(separatedBy: CharacterSet(charactersIn: ".-_")).contains { w in tooWide.contains { w == $0 || w.hasPrefix($0) } } }
    static func answer(_ q: Ask) throws -> Reply {
        if let x = q.extra {
            extra = x.filter { w in full(w.id, "[A-Za-z0-9._-]{1,170}") && full(w.identifier, "[A-Za-z0-9._-]{1,150}") && full(w.team, "[A-Z0-9]{10}") && !wide(w.identifier) && !known.contains { $0.id == w.id || $0.identifier == w.identifier } }
                .map { Who(id: $0.id, name: String($0.name.filter { !$0.isNewline }.prefix(40)), identifier: $0.identifier, team: $0.team) }
        }
        switch q.op {
        case "state": return state()
        case "open":
            guard let s = secret, let who = caller, s.agents.contains(who.id) else { throw Oops(text: L("没有授权。")) }
            let id = Age.Identity.enclave(try Age.local(s.key, LAContext()))
            return Reply(plain: try (q.values ?? []).map { try Age.open($0, with: [id]) })
        case "on": return try on(q)
        case "off": return try off(q.ids ?? [])
        default: throw Oops(text: L("没有这个操作。"))
        }
    }
    static func state() -> Reply {
        let s = secret, n = note
        return Reply(caller: caller, granted: caller.map { s?.agents.contains($0.id) == true } ?? false, lost: n != nil && s == nil, agents: s?.agents ?? [], others: s?.others ?? [],
                     before: known.filter { n?.agents?.contains($0.id) == true }.map(\.id), pub: n?.pub, pins: s?.pins)
    }

    // MARK: 打开和关闭
    /// 输一次登录密码，全部办完：建钥匙、给每份密文加上它、记下名单。
    static func on(_ q: Ask) throws -> Reply {
        var list = (known + extra).filter { q.ids?.contains($0.id) == true }
        if let p = q.path { list.append(try inspect(p)) }
        guard !list.isEmpty, let auto = q.auto, let ask = q.ask, !ask.isEmpty else { throw Oops(text: L("没有这个 Agent。")) }
        let had = secret, old = note?.pub, local = ["auto", "ask"].compactMap { l in (try? String(contentsOfFile: "\(keys)/\(l).txt", encoding: .utf8)).flatMap(pubIn) }
        // 名单里不属于这台 Mac、也不是唯一那把恢复钥匙的，要说出来
        let odd = Set([auto, ask].flatMap { l -> [String] in
            let r = l.filter { !local.contains($0) && $0 != old }
            return r.filter { $0.hasPrefix("age1se") } + r.filter { !$0.hasPrefix("age1se") }.sorted().dropFirst()
        }).count
        let names = list.map { known.contains($0) ? $0.name : L("\($0.name)（\($0.identifier)，开发者 \($0.team)）") }.joined(separator: comma)
        let context = try owner(L("让 \(names) 以后直接使用你的密钥，不再询问") + (odd > 0 ? L("。注意：加密名单里有 \(odd) 把别处的钥匙，只有你在别的 Mac 上也用 AI KeyBox 才正常") : ""))
        let me = Age.Identity.enclave(try Age.local(try String(contentsOfFile: keys + "/ask.txt", encoding: .utf8), context))
        let key = try had?.key ?? Age.newLocal(confirm: false)
        guard let pub = pubIn(key) else { throw Oops(text: L("授权钥匙没有建好，没有生效。")) }
        let mine = Age.Identity.enclave(try Age.local(key, LAContext())), all = ask.filter { $0 != old && $0 != pub } + [pub]
        let out = try (q.items ?? []).map { i -> String in
            let v = i.extra.merging(try Age.open(i.value, with: [me])) { $1 }, s = try Age.seal(v, to: all)
            guard try Age.open(s, with: [mine]) == v else { throw Oops(text: L("加密后核对没有通过，没有生效。")) }
            return s
        }
        let ids = Set((had?.agents ?? []) + list.map(\.id)).sorted()
        let others = (had?.others ?? []).filter { !list.map(\.id).contains($0.id) } + list.filter { !known.contains($0) }
        try store(Secret(key: key, agents: ids, others: others, pins: (auto.map { "auto " + $0 } + all.map { "ask " + $0 }).sorted()), pub)
        return Reply(pub: pub, values: out, recipients: all, names: list.map(\.name))
    }
    /// 关掉不用确认，马上生效。
    static func off(_ ids: [String]) throws -> Reply {
        guard let n = note else { return state() }
        if var s = secret, case let left = s.agents.filter({ !ids.contains($0) }), !left.isEmpty {
            s.agents = left; s.others.removeAll { ids.contains($0.id) }; try store(s, n.pub)
        } else { forget(n); try fm.removeItem(atPath: file); secret = nil }
        return Reply(pub: n.pub)
    }
    static func pubIn(_ t: String) -> String? { t.range(of: "age1se1[a-z0-9]+", options: .regularExpression).map { String(t[$0]) } }
    static func owner(_ why: String) throws -> LAContext {
        let c = LAContext(), no = Oops(text: L("用户没有确认，没有生效。不要重复请求。"))
        #if DEBUG
        if let d = fake {
            let u = URL(fileURLWithPath: d + "/confirms"), old = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: u))) ?? []
            try JSONEncoder().encode(old + [why]).write(to: u)
            guard (try? String(contentsOfFile: d + "/allow", encoding: .utf8)) == "yes" else { throw no }
            return c
        }
        #endif
        let done = DispatchSemaphore(value: 0); var ok = false
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why) { r, _ in ok = r; done.signal() }
        if done.wait(timeout: .now() + 300) == .timedOut { c.invalidate() }
        guard ok else { throw no }
        return c
    }

    // MARK: 谁在调用
    /// 沿着父进程往上找，按苹果数字签名认，不看名字和路径。离得最近的说了算。
    static let caller: Who? = {
        let list = known + (secret?.others ?? []) + extra
        #if DEBUG
        if fake != nil { return list.first { $0.id == env["KNOKEY_AGENT"] } }
        #endif
        let reqs = list.compactMap { w -> (Who, SecRequirement)? in
            var r: SecRequirement?
            SecRequirementCreateWithString("anchor apple generic and identifier \"\(w.identifier)\" and certificate leaf[subject.OU] = \"\(w.team)\"" as CFString, [], &r)
            return r.map { (w, $0) }
        }
        var pid = getppid()
        for _ in 0..<20 where pid > 1 {
            var info = proc_bsdinfo(), code: SecCode?
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
            if maybe(pid, list), SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code {
                for (w, r) in reqs where SecCodeCheckValidity(code, [], r) == errSecSuccess { return w }
            }
            pid = pid_t(info.pbi_ppid)
        }
        return nil
    }()
    /// 先问内核这个进程签名里写的是谁，对不上就跳过；对得上的再完整验签。只用来省时间，不当证据。
    private static func maybe(_ pid: pid_t, _ list: [Who]) -> Bool {
        func ask(_ op: UInt32) -> String? {
            var b = [UInt8](repeating: 0, count: 1024)
            guard csops(pid, op, &b, b.count) == 0 else { return nil }
            return String(decoding: b[8...].prefix { $0 != 0 }, as: UTF8.self)
        }
        guard let id = ask(11), let team = ask(14) else { return errno != ENOENT }   // 没有签名团队的是系统自带或临时签名
        return list.contains { $0.identifier == id && $0.team == team }
    }
    /// 看用户选的程序是谁签的名。没有正式签名的认不准，不给长期授权。
    static func inspect(_ path: String) throws -> Who {
        var code: SecStaticCode?, info: CFDictionary?, req: SecRequirement?
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        SecRequirementCreateWithString("anchor apple generic" as CFString, [], &req)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], req) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let d = info as? [String: Any],
              let id = d[kSecCodeInfoIdentifier as String] as? String, let team = d[kSecCodeInfoTeamIdentifier as String] as? String,
              full(id, "[A-Za-z0-9._-]{1,150}"), full(team, "[A-Z0-9]{10}") else { throw Oops(text: L("这个程序没有开发者的正式签名，认不准，容易被冒充，不能长期授权。它仍然可以逐次请求使用。")) }
        if let k = known.first(where: { $0.identifier == id && $0.team == team }) { return k }
        let title = url.deletingPathExtension().lastPathComponent
        if wide(id) { throw Oops(text: L("\(title) 什么脚本都能运行，授权给它等于授权给所有程序，不能长期授权。")) }
        guard (d[kSecCodeInfoFlags as String] as? UInt32 ?? 0) & 0x10000 != 0 else { throw Oops(text: L("这个程序没有开启系统的防篡改保护，别的程序能混进去，不能长期授权。")) }
        return Who(id: id + "." + team, name: String(title.filter { !$0.isNewline }.prefix(40)), identifier: id, team: team)
    }

    // MARK: 钥匙串
    static var secret: Secret? = load()
    static func query(_ a: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: a] }
    /// 读不到就当没有授权，不弹钥匙串的窗口。
    static func load() -> Secret? {
        guard let n = note else { return nil }
        #if DEBUG
        if let d = fake { return fm.contents(atPath: d + "/../chain-" + n.account).flatMap { try? JSONDecoder().decode(Secret.self, from: $0) } }
        #endif
        SecKeychainSetUserInteractionAllowed(false)
        var q = query(n.account), r: CFTypeRef?; q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return try? JSONDecoder().decode(Secret.self, from: d)
    }
    /// 每次都存成新的一条，存好并写下编号后再删旧的，中途断了也不会两头落空。
    static func store(_ s: Secret, _ pub: String) throws {
        let old = note, n = Note(account: UUID().uuidString, pub: pub, agents: s.agents), d = try JSONEncoder().encode(s)
        var st = errSecSuccess
        #if DEBUG
        if let f = fake { try d.write(to: URL(fileURLWithPath: f + "/../chain-" + n.account)) } else { st = add(n, d) }
        #else
        st = add(n, d)
        #endif
        guard st == errSecSuccess else { throw Oops(text: L("登录钥匙串用不了（\(st)），没有生效。请打开「钥匙串访问」，确认「登录」钥匙串在并且已解锁，再试一次。")) }
        do {
            let u = URL(fileURLWithPath: file); try JSONEncoder().encode(n).write(to: u, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        } catch { forget(n); throw error }
        secret = s
        if let old { forget(old) }
    }
    static func add(_ n: Note, _ d: Data) -> OSStatus {
        SecKeychainSetUserInteractionAllowed(false)
        var q = query(n.account); q[kSecValueData as String] = d; q[kSecAttrLabel as String] = L("AI KeyBox 授权")
        return SecItemAdd(q as CFDictionary, nil)
    }
    static func forget(_ n: Note) {
        #if DEBUG
        if let d = fake { try? fm.removeItem(atPath: d + "/../chain-" + n.account); return }
        #endif
        SecKeychainSetUserInteractionAllowed(false); SecItemDelete(query(n.account) as CFDictionary)
    }
}
