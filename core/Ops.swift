// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 弹窗、使用记录、执行命令，以及桌面软件用的接口。
import AppKit
import CryptoKit
import Darwin
import Foundation
import LocalAuthentication

// MARK: 弹窗
enum Ask {
    case yes, forever, no, nobody
}
func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\"" }
func osa(_ script: String) -> String? {
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-"]
    p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    i.fileHandleForWriting.write(Data(script.utf8)); try? i.fileHandleForWriting.close()
    let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    let s = String(decoding: d, as: UTF8.self)
    return s.hasSuffix("\n") ? String(s.dropLast()) : s
}
#if DEBUG
/// 自检：不弹窗，答案从文件里取，问过的话记到文件里。
enum Fake {
    static let dir = Place.env["KNOKEY_FAKE"]
    static func note(_ f: String, _ s: String) {
        let p = dir! + "/" + f, old = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: p)))) ?? []
        try! JSONEncoder().encode(old + [s]).write(to: URL(fileURLWithPath: p))
    }
    static func answer() -> String? {
        let u = URL(fileURLWithPath: dir! + "/answers")
        guard var a = try? JSONDecoder().decode([String?].self, from: Data(contentsOf: u)), !a.isEmpty else { return nil }
        let x = a.removeFirst(); try! JSONEncoder().encode(a).write(to: u); return x
    }
}
#endif
/// forever：给认得出签名的 Agent 多一个「以后不再问」。
func dlgConfirm(_ text: String, forever: Bool = false) -> Ask {
    #if DEBUG
    if Fake.dir != nil { Fake.note("confirms", text); let a = try? readText(Fake.dir! + "/allow"); if forever, Place.env["KNOKEY_FOREVER"] != nil { return .forever }; return a == "yes" ? .yes : a == "no" ? .no : .nobody }
    #endif
    let no = L("拒绝"), once = L("放行这一次"), always = L("以后不再问")
    guard let r = osa("activate\ndisplay dialog \(quote(text)) with title \"AI KeyBox\" buttons {\(([no, once] + (forever ? [always] : [])).map(quote).joined(separator: ", "))} cancel button \(quote(no)) with icon caution giving up after 300") else { return .no }
    return r.contains("gave up:true") ? .nobody : r.contains(always) ? .forever : r.contains(once) ? .yes : .no
}
func dlgSecret(_ text: String) -> String? {
    #if DEBUG
    if Fake.dir != nil { Fake.note("shown", text); return Fake.answer() }
    #endif
    let no = quote(L("取消")), ok = quote(L("保存"))
    return osa("activate\nset r to display dialog \(quote(text)) with title \"AI KeyBox\" default answer \"\" with hidden answer buttons {\(no), \(ok)} default button \(ok) cancel button \(no) giving up after 600\nif gave up of r then error number -128\nreturn text returned of r")
}
func dlgFile(_ text: String) -> String? {
    #if DEBUG
    if Fake.dir != nil { return dlgSecret(text) }
    #endif
    return osa("activate\nreturn POSIX path of (choose file with prompt \(quote(text)))").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
}
func dlgShow(_ text: String, _ value: String) -> Bool {
    #if DEBUG
    if let d = Fake.dir {
        try! value.write(toFile: d + "/recovery", atomically: true, encoding: .utf8)
        let u = URL(fileURLWithPath: d + "/answers")
        if (try? JSONDecoder().decode([String?].self, from: Data(contentsOf: u)))?.isEmpty != false { try! JSONEncoder().encode([value]).write(to: u) }
        return true
    }
    #endif
    let no = quote(L("取消"))
    return osa("activate\ndisplay dialog \(quote(text)) with title \"AI KeyBox\" default answer \(quote(value)) buttons {\(no), \(quote(L("我已存好")))} cancel button \(no)") != nil
}

/// 把一个密钥显示给坐在电脑前的人。返回是否点了拷贝；内容绝不写到输出里。
func dlgReveal(_ title: String, _ value: String) -> Bool {
    #if DEBUG
    if Fake.dir != nil { Fake.note("revealed", title + "|" + value); return false }
    #endif
    let copy = L("拷贝"), close = quote(L("关闭"))
    return osa("activate\nset r to display dialog \(quote(title)) with title \"AI KeyBox\" default answer \(quote(value)) buttons {\(quote(copy)), \(close)} default button \(close) giving up after 60\nreturn button returned of r") == copy
}
/// 要本人输登录密码或按指纹，每次都要，和卡片权限、全部放行无关。
func askOwner(_ why: String) throws -> LAContext {
    let c = LAContext()
    #if DEBUG
    if Fake.dir != nil { guard case .yes = dlgConfirm(why) else { throw fail(L("用户没有确认，没有显示。不要重复请求。")) }; return c }
    #endif
    let done = DispatchSemaphore(value: 0); var ok = false
    c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why) { r, _ in ok = r; done.signal() }
    if done.wait(timeout: .now() + 300) == .timedOut { c.invalidate() }
    guard ok else { throw fail(L("用户没有确认，没有显示。不要重复请求。")) }
    return c
}

// MARK: 使用记录
func json(_ x: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: x, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self) }
func caller() -> String {
    #if DEBUG
    if let c = Place.env["KNOKEY_CALLER"] { return c }
    #endif
    var pid = getppid()
    for _ in 0..<12 {
        var info = proc_bsdinfo(), buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { break }
        proc_pidpath(pid, &buf, 4096)
        let p = String(cString: buf).lowercased()
        for (w, n) in [("ai-keybox.app", "管理软件"), ("knokey.app", "管理软件"), ("claude", "Claude"), ("codex", "Codex"), ("cursor", "Cursor")] where p.contains(w) { return n }
        pid = pid_t(info.pbi_ppid)
        if pid <= 1 { break }
    }
    return "终端"
}
var logFile: String { part(Place.box, "使用记录.log") }
func log(_ action: String, _ id: String, _ detail: String) {
    let p = logFile, d = String(mask(detail).prefix(500)), w = { (s: String) in p.hasSuffix("/usage.log") ? logWords[s] ?? s : s }
    let line = "{" + [("时间", stamp("yyyy-MM-dd'T'HH:mm:ss")), ("谁", w(caller())), ("动作", w(action)), ("卡片", id), ("详情", d)].map { "\(json(w($0.0))): \(json($0.1))" }.joined(separator: ", ") + "}\n"
    let fd = Darwin.open(p, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    guard fd >= 0 else { return }
    _ = line.withCString { write(fd, $0, strlen($0)) }
    close(fd)
}

// MARK: 解开密钥
/// 同一次运行里共用一个凭据，要登录密码也只要一次。
final class Keyring {
    private let context: LAContext
    private var opened: [String: [String: String]] = [:], ids: [String: Age.Identity] = [:]
    init(_ why: String) { context = LAContext(); context.localizedReason = why }
    init(_ c: LAContext) { context = c }
    var pass: Grant.Pass?   // 有长期授权时，用它解开，不要登录密码
    func open(_ r: Row) throws -> [String: String] {
        if let o = opened[r.value] { return o }
        if r.level == "ask", let p = pass, p.covers(r) { opened[r.value] = try p.open(r); return opened[r.value]! }
        if ids[r.level] == nil { ids[r.level] = .enclave(try Age.local(readText(Place.keys + "/\(r.level).txt"), context)) }
        do { opened[r.value] = try Age.open(r.value, with: [ids[r.level]!]) }
        catch let e as Oops { throw e }
        catch { throw fail(L("没有解开，可能是取消了登录密码窗口。没有改动任何东西。")) }
        return opened[r.value]!
    }
    func values(_ c: Card) throws -> [String: String] {
        let have = stored(c.id); var out: [String: String] = [:]
        for n in c.secrets { if let r = have[n], let v = try open(r)[n] { out[n] = v } else { throw fail(L("「\(c.name)」的 \(n) 解不开，请重新填一次。")) } }
        return out
    }
}
func expand(_ ids: [String]) throws -> [Card] {
    var seen: [Card] = []
    func go(_ id: String) throws {
        guard !seen.contains(where: { $0.id == id }) else { return }
        let c = try readCard(id); seen.append(c)
        for x in (c["引用"] ?? "").components(separatedBy: CharacterSet(charactersIn: ",，、")).map(\.trimmed) where !x.isEmpty { try go(x) }
    }
    for id in ids { try go(id) }
    return seen
}
/// 禁止的直接拒绝；写着问我、必问，或密文按问我加密的，都要用户放行。
/// 有长期授权的 Agent 用「问我」的卡片时不再询问，这时返回授权凭据。
/// self：用户自己在终端里打开会话。系统会要登录密码，那一步就是确认，不再多弹一个窗口。
func approve(_ cards: [Card], _ target: String, _ command: String, self own: Bool = false) throws -> Grant.Pass? {
    var asks: [(must: Bool, plainAsk: Bool, rows: [Row])] = []
    func look() throws { asks = []; for c in cards {
        let lv = try level(c), have = stored(c.id), miss = c.secrets.filter { have[$0] == nil }
        if lv == "禁止" { throw fail(L("「\(c.name)」设为禁止，AI 和命令都不能用，请用户自己处理。")) }
        if !miss.isEmpty { throw fail(L("「\(c.name)」还缺：\(miss.joined(separator: comma))。运行 key ask \(c.id)，让用户在弹窗里填。")) }
        asks.append((lv == "必问", lv == "问我", c.secrets.map { have[$0]! }.filter { $0.level == "ask" }))
    } }
    try look()
    guard asks.contains(where: { $0.must || $0.plainAsk || !$0.rows.isEmpty }) else { return nil }   // 都是「自动」，不用查授权
    func check(_ p: Grant.Pass?) -> (need: Bool, system: Bool) {
        let system = asks.contains { a in a.rows.contains { a.must || p?.covers($0) != true } }
        return (system || asks.contains { $0.must || ($0.plainAsk && p == nil) }, system)
    }
    var pass = Grant.current()
    if !check(pass).need { return pass }
    let turn = Turn(); defer { turn.done() }   // 同时来的请求排队；前一个选了「以后不再问」，后面的就不用再问
    Grant.refresh(); pass = Grant.current(); try look()   // 排队时密文可能已经改过，重新看
    let (need, system) = check(pass), who = Grant.state.caller
    guard need, !(own && system && who == nil && caller() == "终端") else { return pass }
    let forever = who != nil && Grant.state.granted != true && !asks.contains(where: \.must)
    let short = command.count <= 400 ? command : command.prefix(400) + L("…\n（命令太长，共 \(command.count) 字，只显示前 400 字）")
    let names = cards.map(\.name).joined(separator: comma), ids = cards.map(\.id).joined(separator: ",")
    let more = system ? L("\n\n放行后，系统还会要你输登录密码。") + (forever ? L("\n选「以后不再问」只输这一次，\(who!.name) 以后直接使用，随时能在 AI KeyBox 设置里关掉。") : "") : ""
    switch dlgConfirm(L("\(D(caller())) 想使用：\(names)\n目标：\(target)\n\n要执行：\n\(short)") + more, forever: forever) {
    case .yes: return nil
    case .forever:
        do { try Grant.on(ids: [who!.id]) } catch { log("被拒绝", ids, command); throw error }
        return Grant.current()
    case .nobody: log("没人点", ids, command); throw fail(L("窗口等了 5 分钟没人点，已取消。用户可能不在电脑前，先问用户再试。"))
    case .no: log("被拒绝", ids, command); throw fail(L("用户点了拒绝。不要重复请求，先问用户。"))
    }
}

// MARK: 执行命令
func shellQuote(_ a: [String]) -> String {
    a.map { $0.full(#"[A-Za-z0-9_@%+=:,./-]+"#) ? $0 : "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }.joined(separator: " ")
}
func childEnv() -> [String: String] {
    var e = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("KNOKEY_") }
    e["PATH"] = (e["PATH"] ?? "/usr/bin:/bin") + ":\(Place.home)/.local/bin:/opt/homebrew/bin:/usr/local/bin"
    return e
}
func which(_ name: String, _ env: [String: String]) -> String? {
    if name.contains("/") { return access(name, X_OK) == 0 ? name : nil }
    return env["PATH"]!.components(separatedBy: ":").map { $0 + "/" + name }.first { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) && !d.boolValue && access($0, X_OK) == 0 }
}
/// 先把确切的密钥遮掉，再按格式遮一遍；私钥从 BEGIN 到 END 整段不输出。
final class Masker {
    let secrets: [Data]; var inKey = false
    init(_ values: [String]) {
        var all = Set(values.flatMap { [$0.trimmed] + $0.components(separatedBy: "\n").map(\.trimmed) }.filter { $0.utf8.count >= 4 })
        for v in all where v.utf8.count >= 8 {   // 换成 base64 或网址编码输出，也要遮住
            for x in [v, v + "\n"] { all.insert(Age.b64(Data(x.utf8))) }
            for safe in ["-._~", "-._~/"] { if let u = v.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" + safe)) { all.insert(u) } }
        }
        secrets = all.map { Data($0.utf8) }.sorted { $0.count > $1.count }
    }
    private static let hint = regex("(?i)do[opr]_v1_|-----|gh[pousr]_|github_pat_|sk-|LTAI|AKIA|feishu|AGE-SECRET|://|密码|口令|passw|pwd|secret|api[_-]?key|token|access|密钥|令牌")
    /// 一次处理好多行；没有可疑字样的整块直接放行，不逐行查。
    func lines(_ d: Data) -> Data {
        let d = exact(d)
        guard inKey || String(data: d, encoding: .utf8).map({ Self.hint.firstMatch(in: $0, range: NSRange(location: 0, length: $0.ns.length)) != nil }) ?? true else { return d }
        var out = Data(), at = d.startIndex
        while at < d.endIndex { let e = d[at...].firstIndex(of: 10).map { $0 + 1 } ?? d.endIndex; out += line(Data(d[at..<e])); at = e }
        return out
    }
    private func exact(_ d: Data) -> Data {
        var d = d
        for s in secrets where d.range(of: s) != nil {
            var o = Data(), at = d.startIndex
            while let r = d.range(of: s, in: at..<d.endIndex) { o += d[at..<r.lowerBound] + Data(hidden.utf8); at = r.upperBound }
            d = o + d[at...]
        }
        return d
    }
    func line(_ d: Data) -> Data {
        let d = exact(d)
        guard let t = String(data: d, encoding: .utf8) else { return d }
        if inKey { inKey = !t.contains("-----END"); return Data() }
        inKey = t.range(of: "-----BEGIN [A-Z ]*PRIVATE KEY-----", options: .regularExpression) != nil && !t.contains("-----END")
        return Data(mask(t).utf8)
    }
}
/// 被终止时先清掉临时私钥文件，再带走子程序。
enum Cleanup {
    static var child: pid_t = 0, dir: String?
    private static var sources: [DispatchSourceSignal] = []
    static func arm() {
        guard sources.isEmpty else { return }
        sources = [SIGTERM, SIGHUP].map { s in
            signal(s, SIG_IGN); let x = DispatchSource.makeSignalSource(signal: s, queue: .global())
            x.setEventHandler { if child > 0 { kill(child, s) }; if let dir { try? fm.removeItem(atPath: dir) }; _exit(128 + s) }
            x.resume(); return x
        }
    }
}
func launch(_ argv: [String], _ env: [String: String], secrets: [String], interactive: Bool = false) throws -> Int32 {
    guard let path = which(argv[0], env) else { throw fail(L("找不到命令：\(argv[0])")) }
    Grant.refresh()   // 密钥已经拿到，保管员不用陪着命令跑完
    var acts: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?, pid: pid_t = 0
    posix_spawn_file_actions_init(&acts); posix_spawnattr_init(&attr)
    var outs: [(read: Int32, to: Int32)] = [], ends: [Int32] = []
    if !interactive {
        for to in [Int32(1), 2] {
            var p: [Int32] = [0, 0]; pipe(&p)
            for x in p { _ = fcntl(x, F_SETFD, FD_CLOEXEC) }
            posix_spawn_file_actions_adddup2(&acts, p[1], to); outs.append((p[0], to)); ends.append(p[1])
        }
    }
    signal(SIGINT, SIG_IGN); signal(SIGQUIT, SIG_IGN)   // Ctrl-C 交给子程序处理
    var def = sigset_t(); sigemptyset(&def); for s in [SIGINT, SIGQUIT, SIGTERM, SIGHUP] { sigaddset(&def, s) }
    Cleanup.arm()
    posix_spawnattr_setsigdefault(&attr, &def); posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))
    let a = argv.map { strdup($0) } + [nil], e = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (a + e).forEach { free($0) } }
    let rc = posix_spawn(&pid, path, &acts, &attr, a, e)
    ends.forEach { close($0) }; Cleanup.child = rc == 0 ? pid : 0
    guard rc == 0 else { throw fail(L("启动不了：\(argv[0])（\(String(cString: strerror(rc)))）")) }
    let g = DispatchGroup()
    for (fd, to) in outs {
        let m = Masker(secrets), h = FileHandle(fileDescriptor: fd, closeOnDealloc: true), o = FileHandle(fileDescriptor: to)
        DispatchQueue.global().async(group: g) {
            var buf = Data()
            func put(_ d: Data) { let x = m.lines(d); if !x.isEmpty { try? o.write(contentsOf: x) } }
            while case let d = h.availableData, !d.isEmpty {
                buf.append(d)
                if let i = d.lastIndex(of: 10) { let n = buf.count - d.distance(from: i, to: d.endIndex) + 1; put(Data(buf.prefix(n))); buf = Data(buf.dropFirst(n)) }
            }
            if !buf.isEmpty { put(buf) }
        }
    }
    g.wait()
    var st: Int32 = 0
    while waitpid(pid, &st, 0) < 0 && errno == EINTR {}
    return st & 0x7f == 0 ? st >> 8 & 0xff : 128 + st & 0x7f
}

// MARK: 桌面软件的接口
let fieldsOf: [(k: String, v: String)] = [
    ("服务器", "host: \nport: 22\nuser: \n私钥文件: "), ("机器配置", "型号: \n系统: "), ("环境配置", "引用: "),
    ("数据库", "引擎: postgres\nhost: \nport: \nuser: \n数据库: \nDB_PASSWORD: secret"), ("云账号", "控制台: "),
    ("Webhook", "WEBHOOK_URL: secret"), ("网页账号", "网址: \n账号: ")]
/// 给命令行看的类型名，和卡片文件里的写法一样。
func typeNames() -> String { fieldsOf.map { english ? toEnglish("类型", $0.k).v : $0.k }.joined(separator: " ") }
func brief(_ c: Card) throws -> [String: Any] {
    let host = c["host"] ?? "", user = c["user"] ?? "", have = stored(c.id)
    return ["id": c.id, "名称": c["名称"] ?? "", "类型": c["类型"] ?? "", "环境": c["环境"] ?? "", "权限": try level(c),
            "地址": host.isEmpty ? "" : (user.isEmpty ? "" : user + "@") + host, "缺密钥": c.secrets.filter { have[$0] == nil }]
}
func rev(_ c: Card) -> String { SHA256.hash(data: fm.contents(atPath: c.path) ?? Data()).map { String(format: "%02x", $0) }.joined() }

func newCard(_ id: String, _ kind: String, _ name: String) throws {
    guard let f = fieldsOf.first(where: { $0.k == kind }), !name.trimmed.isEmpty else { throw fail(L("请选一个类型，并填写名称。")) }
    guard isID(id), id != "providers" else { throw fail(L("卡片 id 只能用小写字母、数字和连字符：\(id)")) }
    try makeDirs()
    if fm.fileExists(atPath: part(Place.box, "卡片") + "/\(id).md") { throw fail(L("已经有这张卡片：\(id)")) }
    let own = f.v.components(separatedBy: "\n").map { l -> (k: String, v: String) in let x = l.components(separatedBy: ": "); return (x[0], x[1]) }
    try writeCard(id, [("名称", name.replacingOccurrences(of: "\n", with: " ")), ("类型", kind), ("环境", ""), ("归属", "个人"), ("权限", "问我")] + own + [("核验", today())], L("用途和注意事项写在这里。"))
}

func chooseBox(_ dir: String?) throws {
    if let d = dir {
        Place.box = URL(fileURLWithPath: (d as NSString).expandingTildeInPath).standardizedFileURL.path
        try fm.createDirectory(atPath: Place.keys, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try writePrivate(Place.keys + "/box", Place.box + "\n")
    }
    try makeDirs()
}
/// 有密文、但这台 Mac 上没有钥匙：是从别的电脑拷过来的，要用恢复钥匙启用。
func fromOther() -> Bool { !recipients("ask").isEmpty && !fm.fileExists(atPath: Place.keys + "/ask.txt") }

/// 新建或接入这台电脑的钥匙，返回公钥。
func localKey(_ l: String) throws -> String {
    let p = Place.keys + "/\(l).txt"
    if !fm.fileExists(atPath: p) {
        try fm.createDirectory(atPath: Place.keys, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if DEBUG
        let confirm = l == "ask" && Fake.dir == nil   // 自检的钥匙不要登录密码，免得弹窗
        #else
        let confirm = l == "ask"
        #endif
        try writePrivate(p, Age.newLocal(confirm: confirm))
    }
    guard let r = try readText(p).range(of: #"age1se1[a-z0-9]+"#, options: .regularExpression) else { throw fail(L("本机钥匙文件不对：\(p)")) }
    return String(try readText(p)[r])
}
func enable(_ identity: String) throws {
    guard recipients("ask").isEmpty else { throw fail(L("已经启用过，没有改动。")) }
    guard let id = Age.recovery(identity), let pub = Age.publicOf(identity) else { throw fail(L("恢复钥匙不对。")) }
    try makeDirs()
    try writeProviders(["auto": [try localKey("auto"), pub], "ask": [try localKey("ask"), pub]])
    for l in ["auto", "ask"] where try Age.open(Age.seal(["T": "ok"], to: recipients(l)), with: [.recovery(id)]) != ["T": "ok"] {
        try? fm.removeItem(atPath: part(Place.box, "密文") + "/providers.toml"); throw fail(L("恢复演练没有通过，没有启用。"))
    }
    do { try Pins.save() } catch { try? fm.removeItem(atPath: part(Place.box, "密文") + "/providers.toml"); throw error }
    log("init", "", L("恢复演练通过"))
}
func restore(_ identity: String) throws -> Int {
    guard let id = Age.recovery(identity), recipients("ask").contains(Age.publicOf(identity)!) else { throw fail(L("恢复钥匙不对，或者不是这一套密文的。没有改动任何东西。")) }
    let ids = ((try? fm.contentsOfDirectory(atPath: part(Place.box, "密文"))) ?? []).filter { $0.hasSuffix(".toml") && $0 != "providers.toml" }.map { String($0.dropLast(5)) }.sorted()
    var plain: [String: [String: String]] = [:]
    for i in ids { for r in stored(i).values where plain[r.value] == nil {
        guard let v = try? Age.open(r.value, with: [.recovery(id)]) else { throw fail(L("\(i) 解不开，没有改动任何东西。")) }
        plain[r.value] = v
    } }
    var rec: [String: [String]] = [:]
    for l in ["auto", "ask"] { let me = try localKey(l), old = recipients(l); rec[l] = old + (old.contains(me) ? [] : [me]) }
    try Pins.change(rec)
    for i in ids {
        var rows = stored(i), new: [String: String] = [:]
        for (n, r) in rows { if new[r.value] == nil { new[r.value] = try Age.seal(plain[r.value]!, to: recipients(r.level)) }; rows[n]!.value = new[r.value]! }
        try writeStore(i, rows)
    }
    log("restore", "", L("\(ids.count) 张卡片"))
    return ids.count
}

/// 换一档重新加密。先全部解开，再写。
func relevel(_ c: Card, _ want: String, _ ring: Keyring) throws {
    let to = levels[want]!, tight = ["必问", "禁止"].contains(want), was = try strict(c)
    var have = stored(c.id); var new: [String: String] = [:]
    for r in have.values where (r.level != to || tight != was) && new[r.value] == nil { new[r.value] = try sealChecked(to, ring.open(r), strict: tight) }
    guard !new.isEmpty else { return }
    for (n, r) in have { if let v = new[r.value] { have[n] = Row(level: to, value: v, date: r.date) } }
    try writeStore(c.id, have)
}
/// 1.2 版的「全部放行」改过的卡片。新版只能关，不能再开。
func openedAll() -> [String]? { fm.contents(atPath: Place.keys + "/open-all.json").flatMap { try? JSONDecoder().decode([String].self, from: $0) } }
func closeAll() throws -> Int {
    guard let ids = openedAll() else { return 0 }
    let todo = try allCards().filter { try ids.contains($0.id) && level($0) == "自动" }, ring = Keyring(L("恢复询问"))
    for c in todo { try relevel(c, "问我", ring); try writeCard(c.id, withLevel(c, "问我"), c.body) }
    try fm.removeItem(atPath: Place.keys + "/open-all.json"); log("恢复询问", "", L("\(todo.count) 张卡片"))
    return todo.count
}

func api(_ op: String, _ q: [String: Any]) throws -> [String: Any] {
    func s(_ k: String) throws -> String { guard let v = q[k] as? String else { throw fail(L("缺少 \(k)")) }; return v }
    func card(_ id: String) throws -> [String: Any] {
        let c = try readCard(id), have = stored(id), names = c.secrets
        return ["id": c.id, "rev": rev(c), "权限": try level(c), "body": c.body,
                "fields": c.f.filter { $0.k != "权限" && !names.contains($0.k) }.map { [$0.k, $0.v] },
                "secrets": names.map { n in ["name": n, "stored": have[n] != nil, "level": have[n]?.level ?? "", "date": have[n]?.date ?? "", "cipher": have[n]?.value ?? ""] as [String: Any] }]
    }
    switch op {
    case "list":
        let cards = try allCards().map { c in try brief(c).merging(["归属": c["归属"] ?? "", "文本": mask((c.f.map(\.v) + [c.id, D(c["类型"] ?? "")] + c.f.map(\.k) + [c.body]).joined(separator: " ")).lowercased()]) { a, _ in a } }
        return ["cards": cards, "ready": !recipients("ask").isEmpty && !fromOther(), "other": fromOther(), "types": fieldsOf.map(\.k), "open": openedAll() != nil]
    case "card": return try card(s("id"))
    case "enable": try enable(s("identity")); return [:]
    case "restore":
        if let d = q["box"] as? String {   // 先看清楚是不是，再把目录记下来
            guard fm.fileExists(atPath: part(d, "密文") + "/providers.toml") else { throw fail(L("这个文件夹里没有 AI KeyBox 的数据。请选原来那台 Mac 上的整个 AI-KeyBox 文件夹。")) }
            let old = Place.box; Place.box = d
            do { let n = try restore(s("identity")); try chooseBox(d); return ["count": n] } catch { Place.box = old; throw error }
        }
        return ["count": try restore(s("identity"))]
    case "agents": return agentReply()
    case "agent": try setAgent(s("id"), q["on"] as? Bool ?? false); return agentReply()
    case "command": return ["path": try installCommand()]
    case "save":
        let c = try readCard(s("id")), body = try s("body")
        guard rev(c) == q["rev"] as? String else { throw fail(L("这张卡片刚被别处改过，可能是 AI 改的，所以没有保存。请先复制你改的内容，再点「还原」载入最新的。")) }
        let en = englishCard(try readText(c.path).components(separatedBy: "\n---")[0])
        var fields: [(k: String, v: String)] = [], seen = Set(c.secrets + ["id", "权限"])
        for kv in q["fields"] as? [[String]] ?? [] where kv.count == 2 {
            var k = kv[0].trimmed; let v = kv[1].trimmed
            if en { k = toInner(k, "").k }   // 英文卡片里再加一个 name，算重复
            if k.isEmpty && v.isEmpty { continue }
            if k.isEmpty || k.contains(":") || k.contains("\n") || k.hasPrefix("#") || k.hasPrefix("-") || v.contains("\n") { throw fail(L("字段名不能为空，也不能有冒号；内容不能换行：\(k.isEmpty ? L("（空）") : k)")) }
            if seen.contains(k) { throw fail(L("字段重复了：\(k)")) }
            if isVar(k) && v == "secret" { throw fail(L("\(k) 是密钥，请在「密钥」一栏添加。")) }
            seen.insert(k); fields.append((k, v))
        }
        guard fields.contains(where: { $0.k == "名称" && !$0.v.isEmpty }) else { throw fail(L("「名称」不能删，也不能留空。")) }
        let found = Set(matches(fields.map { "\($0.k): \($0.v)" }.joined(separator: "\n") + "\n" + body).map(\.name)).sorted()
        if !found.isEmpty && q["force"] as? Bool != true { return ["warn": L("内容里有疑似明文密钥（\(found.joined(separator: comma))）。卡片是 AI 能直接读的，密钥请放到「密钥」一栏。")] }
        if ("\n" + body).contains("\n---\n") { throw fail(L("说明里不能有单独一行的 ---。")) }
        try writeCard(c.id, [fields[0], ("权限", level(c))] + fields.dropFirst() + c.secrets.map { ($0, "secret") }, body)
        log("改卡片", c.id, L("字段和说明"))
        return try card(c.id)
    case "new":
        try newCard(s("id"), s("type"), s("name")); log("新建", try s("id"), try s("type"))
        return try card(s("id"))
    case "set":
        let c = try readCard(s("id")); var new: [String: String] = [:]
        if recipients("ask").isEmpty { throw fail(L("还没有启用。请先完成首次设置，保存恢复钥匙。")) }
        for (n, v) in q["values"] as? [String: String] ?? [:] {
            guard isVar(n) else { throw fail(L("密钥名要用大写字母、数字和下划线，例如 API_KEY。")) }
            if c.plain.contains(where: { $0.k == n }) { throw fail(L("\(n) 已经是普通字段，请先删掉那个字段。")) }
            if v.trimmed.isEmpty { throw fail(L("\(n) 还没有填内容。")) }
            new[n] = v.trimmed.contains("\n") ? v : v.trimmed
        }
        guard !new.isEmpty else { throw fail(L("没有要存的内容。")) }
        try saveSecrets(c, new); log("填密钥", c.id, L("已存 ") + new.keys.sorted().joined(separator: comma))
        return try card(c.id)
    case "forget":
        let c = try readCard(s("id")), n = try s("name"); var have = stored(c.id)
        if have.removeValue(forKey: n) != nil { try writeStore(c.id, have) }
        try writeCard(c.id, c.f.filter { $0.k != n || $0.v != "secret" }, c.body); log("删密钥", c.id, n)
        return try card(c.id)
    case "level":
        let c = try readCard(s("id")), want = try s("level"), order = ["禁止", "必问", "问我", "自动"]
        guard levels[want] != nil else { throw fail(L("权限只能是 自动、问我、必问、禁止。")) }
        // 放宽才确认，只问一次：要解开密文的，系统的登录密码就是确认；不用解开的才弹窗口
        let looser = order.firstIndex(of: want)! > order.firstIndex(of: try level(c))!, tight = ["必问", "禁止"].contains(want), was = try strict(c)
        let opens = stored(c.id).values.contains { $0.level != levels[want]! || tight != was }
        let what = want == "自动" ? L("以后 AI 直接使用，不再问你") : want == "问我" ? L("以后 AI 使用时会问你，有长期授权的 Agent 直接使用") : L("以后 AI 可以请求使用，每次都问你")
        if looser && !opens { guard case .yes = dlgConfirm(L("「\(c.name)」改成\(D(want))？\n\n\(what)。")) else { throw fail(L("没有确认，权限没变。")) } }
        let why = L("把「\(c.name)」改成\(D(want))") + (looser ? L("：\(what)") : ""), ring: Keyring
        if looser && opens { do { ring = Keyring(try askOwner(why)) } catch { throw fail(L("没有确认，权限没变。")) } }
        else { ring = Keyring(why); if !looser { ring.pass = Grant.current() } }   // 收紧不用登录密码
        try relevel(c, want, ring)
        try writeCard(c.id, withLevel(c, want), c.body); log("改权限", c.id, want)
        return try card(c.id)
    case "grant":
        if q["on"] as? Bool == true { let o = q["path"] as? String, i = q["id"] as? String
            try Grant.on(ids: i.map { [$0] } ?? [], path: o) } else { try Grant.off(s("id")) }
        return agentReply()
    case "regrant":   // 更新后失效的，一次重新打开
        guard Grant.state.lost == true, let b = Grant.state.before, !b.isEmpty else { throw fail(L("没有要重新打开的授权。")) }
        try Grant.on(ids: b); return agentReply()
    case "whoami": return ["agent": Grant.state.caller?.id ?? "", "granted": Grant.current() != nil]
    case "close_all": return ["count": try closeAll()]
    case "log":
        let lines = ((try? readText(logFile)) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }.suffix(500)
        let back = flip(logWords)
        return ["log": lines.reversed().compactMap { l -> [String: Any]? in
            guard let o = (try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: String] else { return nil }
            return o["time"] == nil ? o : Dictionary(uniqueKeysWithValues: o.map { k, v in (back[k] ?? k, ["who", "action"].contains(k) ? back[v] ?? v : v) })
        }]
    case "note":
        let id = q["id"] as? String ?? ""
        log(try s("action"), id.isEmpty ? "" : try readCard(id).id, q["detail"] as? String ?? ""); return [:]
    default: throw fail(L("没有这个接口。"))
    }
}
