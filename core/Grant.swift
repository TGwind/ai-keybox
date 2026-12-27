// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 长期授权：钥匙和名单由单独的小程序 keeper/Knokey 保管，这里只负责跟它说话、改写密文。
import Foundation
import Security

struct Who: Codable, Equatable { let id, name, identifier, team: String }
struct Reseal: Codable { let value: String; let extra: [String: String] }
struct GrantAsk: Codable { let op: String; var values: [String]?; var ids: [String]?; var path: String?; var items: [Reseal]?; var auto, ask: [String]? }
struct GrantReply: Codable {
    var error: String?
    var caller: Who?, granted: Bool?, lost: Bool?
    var agents: [String]?, others: [Who]?, before: [String]?, pub: String?, pins: [String]?
    var plain: [[String: String]]?, values: [String]?, recipients: [String]?, names: [String]?
}

/// 同一时间只有一个请求在问用户。
final class Turn {
    private static var held = false
    private var fd: Int32 = -1
    init() {
        guard !Turn.held else { return }
        fd = Darwin.open(Place.keys + "/turn.lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        if fd >= 0 { while flock(fd, LOCK_EX) != 0 && errno == EINTR {}; Turn.held = true }
    }
    func done() { if fd >= 0 { flock(fd, LOCK_UN); close(fd); fd = -1; Turn.held = false } }
    deinit { done() }
}

enum Grant {
    // MARK: 和保管员说话。一次命令只启动它一次
    private static var pipes: (to: FileHandle, from: UnsafeMutablePointer<FILE>)?
    static func call(_ q: GrantAsk) throws -> GrantReply {
        let broken = fail(L("软件不完整，请重新安装 AI KeyBox。"))
        if pipes == nil {
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("AI KeyBox")
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { throw broken }
            for h in [i.fileHandleForWriting, o.fileHandleForReading] { _ = fcntl(h.fileDescriptor, F_SETFD, FD_CLOEXEC) }   // 不传给要执行的命令
            _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            guard let f = fdopen(dup(o.fileHandleForReading.fileDescriptor), "r") else { throw broken }
            _ = fcntl(fileno(f), F_SETFD, FD_CLOEXEC); pipes = (i.fileHandleForWriting, f)
        }
        var line: UnsafeMutablePointer<CChar>?, cap = 0; defer { free(line) }
        do { try pipes!.to.write(contentsOf: JSONEncoder().encode(q) + Data("\n".utf8)) } catch { throw broken }
        let n = getline(&line, &cap, pipes!.from)
        guard n > 0, let line, let r = try? JSONDecoder().decode(GrantReply.self, from: Data(bytes: line, count: n)) else { throw broken }
        if let e = r.error { throw fail(e) }
        return r
    }
    private static var cached: GrantReply?
    static var state: GrantReply { if cached == nil { cached = (try? call(GrantAsk(op: "state"))) ?? GrantReply() }; return cached! }
    static func refresh() { cached = nil; if let p = pipes { try? p.to.close(); fclose(p.from); pipes = nil } }   // 重新启动，重新读钥匙串

    // MARK: 使用
    static var pub: String? { state.pub }
    /// 正在调用的 Agent 有授权，就给出能解密的凭据。
    static func current() -> Pass? {
        guard state.granted == true, let p = state.pub, let d = Age.unbech32(p)?.data else { return nil }
        return Pass(tag: Age.tag(d))
    }
    struct Pass {
        let tag: String
        func covers(_ r: Row) -> Bool { Age.unb64(r.value).flatMap { try? Age.stanzas($0) }?.list.contains { $0.args.count == 3 && $0.args[0] == "piv-p256" && $0.args[1] == tag } ?? false }
        func open(_ r: Row) throws -> [String: String] {
            guard let v = try Grant.call(GrantAsk(op: "open", values: [r.value])).plain?.first else { throw fail(L("没有解开。")) }
            return v
        }
    }

    // MARK: 开和关
    /// 本人输一次登录密码就全部办完。「每次必问」和「禁止」的不给。
    static func on(ids: [String] = [], path: String? = nil) throws {
        if recipients("ask").isEmpty || fromOther() { throw fail(L("还没有启用。请先完成首次设置。")) }
        let turn = Turn(); defer { turn.done() }
        refresh()
        if path == nil, !ids.isEmpty, state.lost != true, Set(ids).isSubset(of: state.agents ?? []) { return }   // 排队时别的请求已经办好了
        let had = state.lost == true ? nil : state.pub.flatMap { Age.unbech32($0)?.data }.map { Pass(tag: Age.tag($0)) }
        var items: [Reseal] = [], places: [String: Int] = [:], todo: [(String, [String: Row])] = []
        for c in try allCards() where try !strict(c) {
            let rows = stored(c.id); var touched = false
            for r in rows.values where r.level == "ask" && had?.covers(r) != true {
                if places[r.value] == nil { places[r.value] = items.count; items.append(Reseal(value: r.value, extra: bound(c))) }
                touched = true
            }
            if touched { todo.append((c.id, rows)) }
        }
        let r = try call(GrantAsk(op: "on", ids: ids, path: path, items: items, auto: recipients("auto"), ask: recipients("ask")))
        guard let new = r.values, new.count == items.count, let all = r.recipients else { throw fail(L("授权没有办完，请再试一次。")) }
        cached = nil
        try writeProviders(["auto": recipients("auto"), "ask": all]); try? Pins.save()
        for (id, old) in todo {
            var rows = stored(id)   // 按现在的内容改，等密码的时候新存的密钥不丢
            for (n, x) in rows { if old[n]?.value == x.value, let i = places[x.value] { rows[n]!.value = new[i] } }
            try writeStore(id, rows)
        }
        log("长期授权", "", (r.names ?? []).joined(separator: comma))
        _ = try closeAll()   // 以前打开过「全部放行」的，改回只给授权的 Agent
    }
    /// 关掉不用确认，马上生效。
    static func off(_ agent: String) throws {
        refresh(); let name = (agents.map { ($0.id, $0.name) } + (state.others ?? []).map { ($0.id, $0.name) }).first { $0.0 == agent }?.1 ?? agent
        guard let p = state.pub else { return }
        _ = try call(GrantAsk(op: "off", ids: [agent])); cached = nil
        if state.pub == nil { try writeProviders(["auto": recipients("auto"), "ask": recipients("ask").filter { $0 != p }]); try? Pins.save() }
        log("取消授权", "", name)
    }
}

/// 加密名单（新密钥会加密给哪些钥匙）记一份在钥匙串里。文件里的名单被改过，就要本人确认才能继续存。
enum Pins {
    private static var file: String { Place.keys + "/pins" }
    private static var now: [String] { (recipients("auto").map { "auto " + $0 } + recipients("ask").map { "ask " + $0 }).sorted() }
    private static func query(_ a: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.tgwind.knokey.pins", kSecAttrAccount as String: a] }
    private static func load() -> [String]? {
        guard let a = (try? readText(file))?.trimmed else { return nil }
        #if DEBUG
        if Fake.dir != nil { return fm.contents(atPath: Fake.dir! + "/../pins-" + a).flatMap { try? JSONDecoder().decode([String].self, from: $0) } }
        #endif
        SecKeychainSetUserInteractionAllowed(false); defer { SecKeychainSetUserInteractionAllowed(true) }
        var q = query(a), r: CFTypeRef?; q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return try? JSONDecoder().decode([String].self, from: d)
    }
    /// 存不进就报错，不让系统弹「找不到钥匙串」：那个窗口里的「还原为默认」会换掉用户的钥匙串。
    static func add(_ q: [String: Any]) -> OSStatus {
        SecKeychainSetUserInteractionAllowed(false); defer { SecKeychainSetUserInteractionAllowed(true) }
        return SecItemAdd(q as CFDictionary, nil)
    }
    /// 换名单：钥匙串没记上，就把名单文件放回原样。
    static func change(_ rec: [String: [String]]) throws {
        let p = part(Place.box, "密文") + "/providers.toml", old = fm.contents(atPath: p)
        try writeProviders(rec)
        do { try save() } catch { if let old { try writePrivate(p, old) } else { try fm.removeItem(atPath: p) }; throw error }
    }
    static func save() throws {
        let old = (try? readText(file))?.trimmed, a = UUID().uuidString, d = try JSONEncoder().encode(now)
        #if DEBUG
        if Fake.dir != nil { try writePrivate(Fake.dir! + "/../pins-" + a, d); return try writePrivate(file, a) }
        #endif
        var q = query(a); q[kSecValueData as String] = d; q[kSecAttrLabel as String] = L("AI KeyBox 加密名单")
        let st = Pins.add(q)
        guard st == errSecSuccess else { throw fail(L("登录钥匙串用不了（\(st)），没有生效。请打开「钥匙串访问」，确认「登录」钥匙串在并且已解锁，再试一次。")) }
        try writePrivate(file, a)
        if let old { SecKeychainSetUserInteractionAllowed(false); SecItemDelete(query(old) as CFDictionary); SecKeychainSetUserInteractionAllowed(true) }
    }
    /// 数出名单里不属于这台 Mac、也不是唯一那把恢复钥匙的。
    private static var strangers: Int {
        let mine = Set(["auto", "ask"].compactMap { try? localKey($0) } + [Grant.pub].compactMap { $0 })
        return Set(["auto", "ask"].flatMap { l -> [String] in let r = recipients(l).filter { !mine.contains($0) }; return r.filter { $0.hasPrefix("age1se") } + r.filter { !$0.hasPrefix("age1se") }.sorted().dropFirst() }).count
    }
    static func check(confirmed: Bool = false) throws {
        guard !now.isEmpty, load() != now else { return }
        if Grant.state.pins == now { try? save(); return }   // 软件更新后这里读不到，但授权时本人确认过同一份名单
        let n = strangers
        if confirmed && n == 0 { return try save() }
        _ = try askOwner(n == 0 ? L("确认 AI KeyBox 的加密名单（软件更新后要确认一次）") : L("加密名单里有 \(n) 把别处的钥匙，它们能解开新存的密钥。只有你在别的 Mac 上也用 AI KeyBox 才正常。仍要继续"))
        try save()
    }
}
