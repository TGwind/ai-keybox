// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// AI KeyBox 的桌面管理软件。不联网、不开端口，读写都走自带的 key 命令。
import SwiftUI
import AppKit
import LocalAuthentication

// MARK: - 数据

struct Brief: Codable, Identifiable, Hashable {
    let id, 名称, 类型, 环境, 权限, 地址, 归属, 文本: String
    let 缺密钥: [String]
    let 可连接: Bool
}
struct ListReply: Codable { let cards: [Brief]; let ready, other: Bool; let types: [String]; let open: Bool }
struct Count: Codable { let count: Int }
struct Secret: Codable, Hashable { let name: String; let stored: Bool; let level, date, cipher: String }
struct Card: Codable { let id, rev, 权限, body: String; let fields: [[String]]; let secrets: [Secret] }
extension Card {
    func value(_ k: String) -> String { fields.first { $0[0] == k }?[1] ?? "" }
    var canConnect: Bool { !value("host").isEmpty && (value("类型") == "服务器" ? !value("user").isEmpty : value("类型") == "数据库" && !value("引擎").isEmpty) }
    /// 大卡片上的地址：服务器用平常的 22 端口时不写。
    var line: String {
        let h = value("host"), u = value("user"), p = value("port"); guard !h.isEmpty else { return value("网址").isEmpty ? value("控制台") : value("网址") }
        return (u.isEmpty ? "" : u + "@") + h + (p.isEmpty || (p == "22" && value("类型") == "服务器") ? "" : ":" + p)
    }
}
struct CommandPath: Codable { let path: String }
enum Prefs {
    #if DEBUG
    static let name = ProcessInfo.processInfo.environment["KNOKEY_PREFS"] ?? "knokey.selftest", all = UserDefaults(suiteName: name)!   // 自检不动用户的设置
    #else
    static let all = UserDefaults.standard
    #endif
    static var unlockAtOpen: Bool { get { all.object(forKey: "unlockAtOpen") as? Bool ?? true } set { all.set(newValue, forKey: "unlockAtOpen") } }
}
struct LogLine: Codable, Hashable { let 时间, 谁, 动作, 卡片, 详情: String }
struct LogReply: Codable { let log: [LogLine] }
struct Flag: Codable { let error, warn: String? }

struct Field: Identifiable, Hashable { let id = UUID(); var key: String; var value: String }
struct Draft { var rev: String; var fields: [Field]; var body: String; var dirty = false }

// MARK: - 调用本机命令

enum Local {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let key = Bundle.main.bundlePath + "/Contents/Helpers/key"   // 随软件一起装，不依赖别的东西
    #if DEBUG
    static let env = ProcessInfo.processInfo.environment
    static let keys = env["KNOKEY_KEYS"] ?? "/nonexistent"
    static let first = env["KNOKEY_BOX"] ?? "/nonexistent"
    static var authenticate = Vault.authenticate   // 自检时换掉，不弹窗
    #else
    static let keys = home + "/.config/knokey"
    static let first = FileManager.default.fileExists(atPath: home + "/Knokey/密文") ? home + "/Knokey" : home + "/AI-KeyBox"   // 改名前的数据留在原处
    static func authenticate() async throws -> LAContext { try await Vault.authenticate() }
    #endif
    static let program = Bundle.main.executablePath ?? ""
    static let started = stamp(program)
    /// 文件换过没有。软件更新是整个换掉，编号会变。
    static func stamp(_ p: String) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: p)
        return "\(a?[.systemFileNumber] ?? 0)/\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }
    static var box: String {
        (try? String(contentsOfFile: keys + "/box", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? first
    }

    static func run(_ args: [String], input: Data) async throws -> Data {
        try await Task.detached {
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: key); p.arguments = args
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { throw Oops(text: L("软件不完整，请重新安装 AI KeyBox。")) }
            try? i.fileHandleForWriting.write(contentsOf: input)
            try? i.fileHandleForWriting.close()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return d
        }.value
    }

    static func api(_ op: String, _ body: [String: Any] = [:]) async throws -> Data {
        let d = try await run(["api", op], input: JSONSerialization.data(withJSONObject: body))
        guard let f = try? JSONDecoder().decode(Flag.self, from: d) else { throw Oops(text: L("没有正常返回，请退出 AI KeyBox 再打开。")) }
        if let e = f.error { throw Oops(text: e) }
        return d
    }

    static func get<T: Decodable>(_ op: String, _ body: [String: Any] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await api(op, body))
    }
}

@MainActor final class Store: ObservableObject {
    static let shared = Store()
    static var board = NSPasteboard.general   // 自检时换成独立剪贴板，不动用户的
    static var clearAfter = 30.0
    @Published var cards: [Brief] = []
    @Published var ready = true
    @Published var other = false     // 有从别的 Mac 拷来的数据，还没有在这台启用
    @Published var setup = false     // 正在做首次设置
    @Published var agents: [AgentRow] = []
    @Published var allOpen = false   // 旧版的「全部放行」还开着
    @Published var expired = false   // 授权过，但软件更新后失效了
    @Published var before: [String] = []   // 失效前授权过谁，可以一次重新打开
    @Published var updated = false   // 磁盘上的软件已经换成新版，现在跑的还是旧版
    @Published var page = Page.agent
    @Published var goTo: String?     // 别处要求打开的卡片
    /// knokey://card/编号：Agent 请用户看密码时，直接翻到那张卡。只翻页，不带任何内容。
    func handle(_ u: URL) {
        guard u.scheme == "knokey", u.host() == "card", let id = u.pathComponents.last, cards.isEmpty || cards.contains(where: { $0.id == id }) else { return }
        goTo = id
    }
    @Published var types: [String] = []
    @Published var card: Card?
    @Published var drafts: [String: Draft] = [:]
    @Published var log: [LogLine] = []
    @Published var message: String?
    @Published var toast: String?
    @Published var busy = false
    @Published var editing: Set<String> = []
    @Published var vault: Vault?                 // 解锁后才有；满 1 小时、手动锁定或退出软件时清掉
    @Published var plain: [String: String] = [:]  // 当前卡片的明文，只在内存里
    private var stamp = ""
    /// 明文显示多久。用户在设置里选，默认 1 小时。
    static var unlockFor: Double {
        get { let v = Prefs.all.double(forKey: "unlockFor"); return v > 0 ? v : 3600 }
        set { Prefs.all.set(newValue, forKey: "unlockFor") }
    }
    func setUnlockFor(_ s: Double) { Store.unlockFor = s; objectWillChange.send(); if vault != nil { countdown() } }
    private func countdown() {
        until = .now + .seconds(Store.unlockFor); expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Store.unlockFor), clock: .continuous)
            if !Task.isCancelled { self?.lock() }
        }
    }
    private var until = ContinuousClock.now       // 睡眠的时间也算在内
    private var expiry: Task<Void, Never>?

    func attempt(_ work: () async throws -> Void) async {
        busy = true; defer { busy = false }
        do { try await work() } catch { message = error.localizedDescription }
    }

    func reload() async {
        let now = currentStamp()   // 先记版本再读，读的途中又有改动时，下次还会更新
        do {
            let r: ListReply = try await Local.get("list")
            cards = r.cards; ready = r.ready; other = r.other; if !r.ready { setup = true }; types = r.types; allOpen = r.open
            let l: LogReply = try await Local.get("log")
            log = l.log
            await loadAgents()
            stamp = now
        } catch { message = error.localizedDescription }
    }

    /// AI 或命令行改了卡片时，软件自动跟上。
    private func currentStamp() -> String {
        let fm = FileManager.default
        return Local.stamp(Local.keys + "/grant.json") + ["卡片", "密文"].flatMap { d in
            ((try? fm.contentsOfDirectory(atPath: part(Local.box, d))) ?? []).filter { !$0.hasPrefix("tmp") && !$0.hasPrefix(".") }.sorted().map { f in
                let a = try? fm.attributesOfItem(atPath: part(Local.box, d) + "/" + f)
                return "\(f)\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }
        }.joined()
    }
    func refreshIfChanged() async {
        if !updated, Local.stamp(Local.program) != Local.started { updated = true }
        guard !busy, currentStamp() != stamp else { return }
        await reload()
        if let id = card?.id { await open(id) }
    }

    func open(_ id: String) async {
        do { show(try await Local.get("card", ["id": id])) } catch { card = nil; message = error.localizedDescription }
    }
    private func show(_ c: Card) {
        card = c
        decrypt()
        if drafts[c.id]?.dirty != true { drafts[c.id] = Store.draft(c) }
    }
    static func draft(_ c: Card) -> Draft {
        Draft(rev: c.rev, fields: c.fields.map { Field(key: $0[0], value: $0[1]) }, body: c.body)
    }
    func revert(_ id: String) async { drafts[id] = nil; editing.remove(id); await open(id) }

    /// 返回需要用户再确认的提醒；没有提醒就是已保存。
    func save(_ id: String, force: Bool = false) async -> String? {
        guard let d = drafts[id] else { return nil }
        var warn: String?
        await attempt {
            let data = try await Local.api("save", ["id": id, "rev": d.rev, "fields": d.fields.map { [$0.key, $0.value] }, "body": d.body, "force": force])
            if let w = try JSONDecoder().decode(Flag.self, from: data).warn { warn = w; return }
            drafts[id] = nil
            editing.remove(id)
            show(try JSONDecoder().decode(Card.self, from: data))
            await reload()
        }
        return warn
    }

    /// 改密钥或权限会让卡片版本变化；没保存的编辑要保留，只更新版本号。
    func change(_ op: String, _ body: [String: Any], done: String? = nil) async {
        await attempt {
            let c: Card = try await Local.get(op, body)
            if drafts[c.id]?.dirty == true, drafts[c.id]?.rev == card?.rev { drafts[c.id]?.rev = c.rev }
            show(c)
            toast = done
            await reload()
        }
    }

    /// 给小窗口用：没成功就返回原因，窗口留着，填的内容不丢。
    func tried(_ op: String, _ body: [String: Any], done: String? = nil) async -> String? {
        await change(op, body, done: done)
        defer { message = nil }
        return message
    }

    private func decrypt() {
        if vault != nil, ContinuousClock.now >= until { lock() }
        guard let vault, let card else { plain = [:]; return }
        var out: [String: String] = [:], opened: [String: [String: String]] = [:]
        for s in card.secrets where s.stored {
            do {
                if opened[s.cipher] == nil { opened[s.cipher] = try vault.open(s.cipher) }
                out[s.name] = opened[s.cipher]?[s.name]
            } catch { lock(); message = L("没有解开，请重新解锁。"); return }
        }
        plain = out
    }
    /// 输一次登录密码，设定的时间内所有卡片都直接显示明文。
    func unlock() async {
        if vault != nil, ContinuousClock.now >= until { lock() }
        guard vault == nil else { return }
        do {
            let c = try await Local.authenticate()
            vault = try Vault(folder: Local.keys, context: c)
            countdown()
            decrypt()
            c.interactionNotAllowed = true   // 之后凭据失效就报错，不连环弹窗
        } catch { if error.localizedDescription != L("已取消") { message = error.localizedDescription }; return }
        guard vault != nil else { return }
        _ = try? await Local.api("note", ["action": "本人解锁", "detail": L("\(Int(Store.unlockFor / 60)) 分钟内显示明文")])
        if let l: LogReply = try? await Local.get("log") { log = l.log }
    }
    func lock() { expiry?.cancel(); expiry = nil; vault = nil; plain = [:] }
    func closeAll() async { await attempt { let n: Count = try await Local.get("close_all"); toast = L("已恢复询问 \(n.count) 张") }; await reload(); if let id = card?.id { await open(id) } }
    func copySecret(_ name: String) async {
        await unlock()
        guard let v = plain[name] else { return }
        Store.copy(v); toast = L("已拷贝")
    }

    /// 最近真正用过的，新的在前。
    var recent: [String] {
        var out: [String] = []
        for l in log where ["run", "connect", "弹窗显示", "本人复制"].contains(l.动作) { for i in l.卡片.split(separator: ",").map(String.init) where !out.contains(i) { out.append(i) } }
        return Array(out.prefix(20))
    }
    /// 给开发者直接用的命令。拷贝时顺便装好命令入口。
    nonisolated static let cmd = "~/.local/bin/key"
    nonisolated static func command(_ id: String, connect: Bool, _ path: String = Store.cmd) -> String { connect ? "\(path) connect \(id)" : "\(path) run \(id) -- " }
    func command(_ c: Card) -> String { Store.command(c.id, connect: c.canConnect) }
    func copyCommand(_ id: String, connect: Bool) async {
        await attempt { let p: CommandPath = try await Local.get("command"); Store.copyPlain(Store.command(id, connect: connect, p.path)); toast = L("已拷贝") }
    }
    /// 写一个用完即删的脚本，交给用户默认的终端打开。
    static func script(_ id: String, folder: String = NSTemporaryDirectory()) throws -> URL {
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let u = URL(fileURLWithPath: folder).appendingPathComponent("AI-KeyBox-\(UUID().uuidString.prefix(8)).command")
        let ok = FileManager.default.createFile(atPath: u.path, contents: Data("#!/bin/zsh\nrm -f -- \"$0\"\nclear\nexec \(q(Local.key)) connect \(q(id))\n".utf8), attributes: [.posixPermissions: 0o700])
        guard ok else { throw Oops(text: L("打不开终端。")) }
        return u
    }
    func openTerminal(_ id: String) { do { guard NSWorkspace.shared.open(try Store.script(id)) else { throw Oops(text: L("打不开终端。")) } } catch { message = error.localizedDescription } }

    /// 更新后重新打开自己。
    func relaunch() {
        guard !drafts.values.contains(where: \.dirty) else { message = L("有没保存的修改，请先保存。"); return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        do { try p.run(); NSApp.terminate(nil) } catch { message = L("请按 ⌘Q 退出，再打开 AI KeyBox。") }
    }

    static func copyPlain(_ v: String) { board.clearContents(); board.setString(v, forType: .string) }
    static func copy(_ v: String) {
        let b = board
        b.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
        b.setString(v, forType: .string)
        b.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let n = b.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) { if b.changeCount == n { b.clearContents() } }
    }
}

// MARK: - 界面

let levels: [(id: String, name: String, icon: String, color: Color)] = [
    ("自动", D("自动"), "bolt.fill", .green), ("问我", L("询问"), "hand.raised.fill", .secondary), ("必问", L("每次必问"), "hand.raised.fill", .orange), ("禁止", D("禁止"), "nosign", .red)]
let headKeys = ["名称", "类型", "环境", "归属"]

enum Filter: Hashable {
    case all, recent, missing, type(String), owner(String)
    var title: String {
        switch self { case .all: L("全部"); case .recent: L("最近使用"); case .missing: L("待填写"); case .type(let t): D(t); case .owner(let o): D(o) }
    }
}

struct MainView: View {
    @EnvironmentObject var store: Store
    @State var filter: Filter? = .all
    @State var selected: String?
    @State var search = ""
    @State var adding = false
    @State var showLog = false
    @FocusState var finding: Bool
    let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    func hit(_ c: Brief, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .recent: recent.contains(c.id)
        case .missing: !c.缺密钥.isEmpty
        case .type(let t): c.类型 == t
        case .owner(let o): c.归属 == o
        }
    }
    var recent: [String] { store.recent }
    var shown: [Brief] {
        let words = search.lowercased().split(separator: " ")
        let all = store.cards.filter { c in (words.isEmpty ? hit(c, filter ?? .all) : true) && words.allSatisfy { (c.文本 + c.id).contains($0) } }
            .sorted { $0.名称.localizedStandardCompare($1.名称) == .orderedAscending }
        if !words.isEmpty {   // 名称或编号对上的排前面
            let top = { (c: Brief) in words.allSatisfy { (c.名称.lowercased() + " " + c.id).contains($0) } }
            return all.filter(top) + all.filter { !top($0) }
        }
        let r = recent
        return filter == .recent ? all.sorted { r.firstIndex(of: $0.id)! < r.firstIndex(of: $1.id)! } : all
    }
    func jump() {
        guard let id = store.goTo, store.cards.contains(where: { $0.id == id }) else { return }
        store.goTo = nil; search = ""; filter = .all; selected = id
        Task { await store.open(id); await store.unlock() }
    }
    /// 不用先点开，右键就能连接和拷贝。
    @ViewBuilder func menu(_ c: Brief) -> some View {
        if c.权限 != "禁止" {
            if c.可连接 { Button(L("在终端连接"), systemImage: "terminal") { store.openTerminal(c.id) } }
            Button(L("拷贝命令"), systemImage: "chevron.left.forwardslash.chevron.right") { Task { await store.copyCommand(c.id, connect: c.可连接) } }
        }
        if !c.地址.isEmpty { Button(L("拷贝地址"), systemImage: "doc.on.doc") { Store.copyPlain(c.地址); store.toast = L("已拷贝") } }
        Button(L("拷贝编号"), systemImage: "number") { Store.copyPlain(c.id); store.toast = L("已拷贝") }
    }
    @ViewBuilder var empty: some View {
        if !search.isEmpty { ContentUnavailableView.search(text: search) }
        else if store.cards.isEmpty {
            ContentUnavailableView { Label(L("还没有卡片"), systemImage: "key.card") } description: { Text(L("一台服务器、一个账号，各建一张。")) } actions: { Button(L("新建卡片")) { adding = true }.buttonStyle(.borderedProminent) }
        } else { ContentUnavailableView(L("没有卡片"), systemImage: "tray") }
    }
    func count(_ f: Filter) -> Int { store.cards.filter { hit($0, f) }.count }

    var body: some View {
        NavigationSplitView {
            List(selection: $filter) {
                Label(L("全部"), systemImage: "tray.full").badge(store.cards.count).tag(Filter.all)
                if !recent.isEmpty { Label(L("最近使用"), systemImage: "clock.arrow.circlepath").tag(Filter.recent) }
                if count(.missing) > 0 { Label(L("待填写"), systemImage: "exclamationmark.circle").badge(count(.missing)).tag(Filter.missing) }
                if !store.cards.isEmpty {
                    Section(L("类型")) {
                        ForEach(store.types.filter { count(.type($0)) > 0 }, id: \.self) { t in
                            Label(D(t), systemImage: kinds[t]?.icon ?? "doc").badge(count(.type(t))).tag(Filter.type(t))
                        }
                    }
                    Section(L("归属")) {
                        ForEach(Set(store.cards.map(\.归属)).filter { !$0.isEmpty }.sorted(), id: \.self) { o in
                            Label(D(o), systemImage: o == "公司" ? "building.2" : "person").badge(count(.owner(o))).tag(Filter.owner(o))
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: L("搜索"))
            .searchFocused($finding)
            .safeAreaInset(edge: .bottom) { StatusBar() }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } content: {
            List(shown, selection: $selected) { c in
                HStack(spacing: 12) {
                    Tile(type: c.类型, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.名称).font(.body.weight(.medium)).lineLimit(1)
                        Text(c.地址.isEmpty ? D(c.类型) : c.地址).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    if store.drafts[c.id]?.dirty == true { Circle().fill(.blue).frame(width: 7, height: 7).help(L("未保存")) }
                    if !c.缺密钥.isEmpty { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help(L("待填写")) }
                    if let l = levels.first(where: { $0.id == c.权限 }), l.id != "问我" {   // 平常的不标，只标例外
                        Image(systemName: l.icon).font(.caption).foregroundStyle(l.color).frame(width: 16).help(L("AI 使用：\(l.name)")).accessibilityLabel(l.name)
                    }
                }
                .padding(.vertical, 7).listRowSeparator(.hidden).tag(c.id).contextMenu { menu(c) }
            }
            .overlay { if shown.isEmpty { empty } }
            .navigationTitle(search.isEmpty ? (filter ?? .all).title : L("搜索"))
            .navigationSplitViewColumnWidth(min: 270, ideal: 310)
            .toolbar {
                Button { showLog = true } label: { Label(L("使用记录"), systemImage: "clock") }.help(L("使用记录"))
                Button { adding = true } label: { Label(L("新建"), systemImage: "plus") }.keyboardShortcut("n").help(L("新建"))
            }
        } detail: {
            if let id = selected, let c = store.card, c.id == id {
                DetailView(card: c).id(id)
            } else if !store.cards.isEmpty, selected == nil {
                ContentUnavailableView(L("选一张卡片"), systemImage: "key.card")
            } else { Color.clear }
        }
        .task { await store.reload(); if selected == nil { selected = shown.first?.id }; if !store.setup, !store.cards.isEmpty, Prefs.unlockAtOpen { await store.unlock() } }
        .onChange(of: store.goTo, initial: true) { _, _ in jump() }
        .onChange(of: store.cards.isEmpty) { _, _ in jump() }
        .onChange(of: selected) { _, id in if let id { Task { await store.open(id) } } }
        .onChange(of: search) { _, s in if !s.isEmpty, let f = shown.first?.id { selected = f } }
        .background { Button(L("查找")) { finding = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
        .onReceive(timer) { _ in Task { await store.refreshIfChanged() } }
        .sheet(isPresented: $adding) { NewCardView { id in selected = id; filter = .all; search = ""; store.editing.insert(id) } }
        .sheet(isPresented: $showLog) { LogView(only: nil) }
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button(L("好")) {} }
        .overlay(alignment: .bottom) {
            if let t = store.toast {
                Label(t, systemImage: "checkmark").font(.callout.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 20).transition(.opacity)
                    .task(id: t) { try? await Task.sleep(for: .seconds(1.6)); if store.toast == t { withAnimation { store.toast = nil } } }
            }
        }
    }
}

/// 侧栏底部只有一行：有事说事，没事就是设置入口。
struct StatusBar: View {
    @EnvironmentObject var store: Store
    @Environment(\.openSettings) var openSettings
    var state: (text: String, icon: String, warn: Bool) {
        if store.updated { return (L("已更新，点此重新打开"), "arrow.clockwise.circle.fill", true) }
        if store.expired { return (L("免询问已失效"), "exclamationmark.triangle.fill", true) }
        if store.allOpen { return (L("所有程序免询问"), "exclamationmark.triangle.fill", true) }
        let on = store.agents.filter(\.granted).map(\.name)
        return on.isEmpty ? (L("设置"), "gearshape", false) : (on.count == 1 ? L("\(on[0]) 免询问") : L("\(on.count) 个 Agent 免询问"), "gearshape", false)
    }
    var body: some View {
        let s = state
        Button {
            if store.updated { store.relaunch() } else { store.page = .agent; openSettings() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: s.icon).foregroundStyle(s.warn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                Text(s.text).lineLimit(1).foregroundStyle(s.warn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Spacer(minLength: 0)
            }.padding(.horizontal, 18).padding(.vertical, 14).contentShape(Rectangle())
        }.buttonStyle(.plain).help(store.updated ? L("重新打开 AI KeyBox") : L("打开设置"))
    }
}

struct DetailView: View {
    @EnvironmentObject var store: Store
    let card: Card
    @State var filling: Filling?
    @State var deleting: Secret?
    @State var warn = false
    @State var showLog = false
    struct Filling: Identifiable { let id = UUID(); let name: String? }

    var editing: Bool { store.editing.contains(card.id) }
    var draft: Binding<Draft> {
        Binding(get: { store.drafts[card.id] ?? Store.draft(card) }, set: { var d = $0; d.dirty = true; store.drafts[card.id] = d })
    }
    func value(_ k: String) -> String { card.value(k) }
    func finish(force: Bool = false) {
        guard store.drafts[card.id]?.dirty == true else { store.editing.remove(card.id); return }
        Task { warn = await store.save(card.id, force: force) != nil }
    }

    @ViewBuilder var content: some View {
        if editing { Form { editor }.formStyle(.grouped).frame(maxWidth: 760) } else { reader }
    }
    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .navigationTitle("")
            .disabled(store.busy)
            .toolbar {
                ToolbarItem(placement: .principal) { Spacer() }
                ToolbarItemGroup(placement: .primaryAction) { if editing {
                    Button(L("取消")) { Task { await store.revert(card.id) } }.keyboardShortcut(.cancelAction)
                    Button(L("完成")) { finish() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
                } else {
                    Button(L("编辑")) { store.editing.insert(card.id) }.keyboardShortcut("e")
                    Menu {
                        Button(L("添加密钥…"), systemImage: "key") { filling = Filling(name: nil) }
                        Button(L("使用记录"), systemImage: "clock") { showLog = true }
                        Button(L("拷贝编号"), systemImage: "number") { Store.copyPlain(card.id); store.toast = L("已拷贝") }
                    } label: { Label(L("更多"), systemImage: "ellipsis") }.menuIndicator(.hidden)
                } }
            }
            .sheet(item: $filling) { FillView(card: card, fixedName: $0.name) }
            .sheet(isPresented: $showLog) { LogView(only: card.id) }
            .confirmationDialog(L("删除「\(label(deleting?.name ?? ""))」？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
                Button(L("删除"), role: .destructive) { Task { await store.change("forget", ["id": card.id, "name": s.name]) } }
            } message: { _ in Text(L("无法恢复")) }
            .alert(L("内容像是密码"), isPresented: $warn) {
                Button(L("修改"), role: .cancel) {}
                Button(L("仍然保存")) { finish(force: true) }
            } message: { Text(L("AI 能看到这里。密码请存为密钥。")) }
    }

    // 平时只看：最上面一张大卡片说清是什么、在哪、怎么连，下面才是细节
    var reader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                VStack(alignment: .leading, spacing: 18) { hero; if card.权限 != "禁止", card.canConnect || !card.secrets.isEmpty { actions } }
                if !card.secrets.isEmpty { secrets }
                block(L("AI 使用")) { access }
                if !info.isEmpty { block(L("信息")) { ForEach(info, id: \.self) { f in row(label(f[0])) { infoValue(f[1]) }.contextMenu { Button(L("拷贝")) { copy(f[1]) } } } } }
                if !card.body.isEmpty { block(L("说明")) { note } }
            }
            .frame(maxWidth: 700).padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 44).frame(maxWidth: .infinity)
        }
    }
    func copy(_ v: String) { Store.copyPlain(v); store.toast = L("已拷贝") }
    var hero: some View {
        let k = kinds[value("类型")] ?? Kind(icon: "doc.fill", color: .gray)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: k.icon).font(.title3.weight(.semibold))
                Text([value("类型"), value("环境"), value("归属")].filter { !$0.isEmpty }.map(D).joined(separator: " · ")).font(.callout.weight(.medium))
                Spacer()
                if let l = levels.first(where: { $0.id == card.权限 }), l.id != "问我" {   // 和列表一样，只标例外
                    Label(l.name, systemImage: l.icon).font(.callout.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 4).background(.white.opacity(0.18), in: Capsule())
                }
            }.opacity(0.9)
            Spacer(minLength: 32)
            Text(value("名称")).font(.system(size: 32, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6).textSelection(.enabled)
            if !card.line.isEmpty {
                HStack(spacing: 12) {
                    Text(card.line).font(.system(size: 17, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button { copy(card.line) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help(L("拷贝")).accessibilityLabel(L("拷贝地址"))
                }.padding(.top, 8).opacity(0.92)
                .contextMenu { if !value("host").isEmpty { Button(L("只拷贝地址")) { copy(value("host")) } } }
            }
        }
        .foregroundStyle(.white).padding(24).frame(maxWidth: .infinity, minHeight: 176, alignment: .leading)
        .background(alignment: .bottomTrailing) { Image(systemName: k.icon).font(.system(size: 150, weight: .bold)).foregroundStyle(.white.opacity(0.07)).offset(x: 24, y: 34).accessibilityHidden(true) }
        .background(LinearGradient(colors: [k.color.mix(with: .black, by: 0.22), k.color.mix(with: .black, by: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    /// 宽的时候一行，窄了命令自己占一行，不截断。
    var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { connect; command.fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity, alignment: .leading) }
            VStack(alignment: .leading, spacing: 10) { connect; command }
        }
    }
    @ViewBuilder var connect: some View {
        if card.canConnect { Button { store.openTerminal(card.id) } label: { Label(L("在终端连接"), systemImage: "terminal").padding(.horizontal, 8) }.fixedSize().buttonStyle(.borderedProminent).controlSize(.extraLarge) }
    }
    var command: some View {
        Button { Task { await store.copyCommand(card.id, connect: card.canConnect) } } label: {
            HStack(spacing: 12) {
                Text(store.command(card)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
            }.padding(.horizontal, 16).frame(height: 36).background(.quaternary.opacity(0.45), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).help(L("拷贝命令")).accessibilityLabel(L("拷贝命令"))
    }
    var who: [[String]] { card.secrets.isEmpty ? [] : card.fields.filter { ["账号", "user"].contains($0[0]) && !$0[1].isEmpty } }
    var info: [[String]] {
        let shown = Set(headKeys + (value("host").isEmpty ? [] : ["host"] + (card.line.hasSuffix(":" + value("port")) || value("port") == "22" ? ["port"] : [])))
        return card.fields.filter { f in !shown.contains(f[0]) && !f[1].isEmpty && !who.contains(f) }
    }
    var secrets: some View {
        block(who.isEmpty ? L("密钥") : L("登录"), trailing: {
            if store.vault == nil && card.secrets.contains(where: \.stored) { Button(L("显示明文")) { Task { await store.unlock() } }.buttonStyle(.borderless).foregroundStyle(.tint) }
        }) {
            ForEach(who, id: \.self) { f in row(label(f[0])) { Text(f[1]).textSelection(.enabled); copyButton(L("拷贝\(label(f[0]))")) { copy(f[1]) } } }
            ForEach(card.secrets, id: \.self) { s in
                row(label(s.name), label(s.name) == s.name ? nil : s.name) {   // 开发时要知道环境变量名
                    if s.stored {
                        if let v = store.plain[s.name] {
                            Text(v).font(.body.monospaced()).textSelection(.enabled).multilineTextAlignment(v.contains("\n") ? .leading : .trailing).accessibilityHidden(true)
                        } else { Text("••••••••").foregroundStyle(.secondary).accessibilityLabel(L("已隐藏")) }
                        copyButton(L("拷贝\(label(s.name))")) { Task { await store.copySecret(s.name) } }
                    } else { Button(L("填写")) { filling = Filling(name: s.name) }.buttonStyle(.borderless).foregroundStyle(.tint) }
                }
                .contextMenu {
                    Button(L("拷贝变量名")) { copy(s.name) }
                    if s.stored { Button(L("更换…")) { filling = Filling(name: s.name) } }
                    Button(L("删除…"), role: .destructive) { deleting = s }
                }
            }
        }
    }
    var note: some View {
        Text((try? AttributedString(markdown: card.body.replacing(/(?m)^-\s/, with: "•  "), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(card.body))
            .textSelection(.enabled).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
    }
    /// 不只写选了哪档，还说清现在实际会怎样。
    var effect: String {
        let on = store.agents.filter(\.granted).map(\.name)
        switch card.权限 {
        case "自动": return L("直接使用，不问你")
        case "必问": return L("每次都问你，免询问的 Agent 也一样")
        case "禁止": return L("AI 不能使用")
        default: return on.isEmpty ? L("使用前先问你") : L("\(on.joined(separator: comma)) 直接使用，其他先问你")
        }
    }
    var access: some View {
        let l = levels.first { $0.id == card.权限 } ?? levels[1]
        return HStack(spacing: 12) {
            Image(systemName: l.icon).foregroundStyle(l.color).frame(width: 20).accessibilityHidden(true)
            Text(effect).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 20)
            Picker(L("AI 使用"), selection: Binding(get: { card.权限 }, set: { v in
                if v != card.权限 { Task { await store.change("level", ["id": card.id, "level": v]) } }
            })) { ForEach(levels, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden().fixedSize()
        }.padding(.vertical, 11)
    }
    @ViewBuilder func infoValue(_ v: String) -> some View {
        if let u = URL(string: v), ["http", "https"].contains(u.scheme) { Link(v, destination: u).multilineTextAlignment(.trailing) }
        else { Text(v).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }
    func copyButton(_ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help(L("拷贝")).accessibilityLabel(name)
    }
    func row<V: View>(_ title: String, _ sub: String? = nil, @ViewBuilder _ v: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let sub { Text(sub).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Spacer(minLength: 20)
            v()
        }.padding(.vertical, 11)
    }
    func block<V: View>(_ title: String, @ViewBuilder _ v: () -> V) -> some View { block(title, trailing: { EmptyView() }, v) }
    func block<T: View, V: View>(_ title: String, @ViewBuilder trailing: () -> T, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(title).font(.title3.bold()); Spacer(); trailing() }.padding(.horizontal, 4)
            VStack(spacing: 0) {
                Group(subviews: v()) { all in ForEach(Array(all.enumerated()), id: \.element.id) { i, x in if i > 0 { Divider() }; x } }
            }.font(.system(size: 14)).padding(.horizontal, 20).padding(.vertical, 4).frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    // 点「编辑」后才出现输入框
    func head(_ k: String) -> Binding<String> {
        Binding(get: { draft.wrappedValue.fields.first { $0.key == k }?.value ?? "" }, set: { v in
            if let i = draft.wrappedValue.fields.firstIndex(where: { $0.key == k }) { draft.wrappedValue.fields[i].value = v }
            else { draft.wrappedValue.fields.append(Field(key: k, value: v)) }
        })
    }
    func options(_ all: [String], _ now: String) -> [String] { all.contains(now) ? all : all + [now] }
    @ViewBuilder var editor: some View {
        Section {
            TextField(L("名称"), text: head("名称"))
            Picker(L("类型"), selection: head("类型")) { ForEach(options(store.types, value("类型")), id: \.self) { Text(D($0)) } }
            TextField(L("环境"), text: head("环境"), prompt: Text(L("生产")))
            Picker(L("归属"), selection: head("归属")) { ForEach(options(["个人", "公司"], value("归属")), id: \.self) { Text(D($0)) } }
        }
        Section(L("密钥")) {
            ForEach(card.secrets, id: \.self) { s in
                HStack(spacing: 10) {
                    minus(L("删除\(label(s.name))")) { deleting = s }
                    Text(label(s.name)).help(s.name)
                    Spacer()
                    Button(s.stored ? L("更换") : L("填写")) { filling = Filling(name: s.name) }.buttonStyle(.borderless).foregroundStyle(.tint)
                }
            }
            plus(L("添加密钥")) { filling = Filling(name: nil) }
        }
        Section(L("信息")) {
            ForEach(draft.fields) { $f in
                if !headKeys.contains(f.key) {
                    HStack(spacing: 10) {
                        minus(L("删除\(label(f.key))")) { draft.wrappedValue.fields.removeAll { $0.id == f.id } }
                        if card.fields.contains(where: { $0[0] == f.key }) { Text(label(f.key)).frame(width: 110, alignment: .leading).lineLimit(1).help(f.key) }
                        else { TextField("", text: $f.key, prompt: Text(L("名称"))).labelsHidden().multilineTextAlignment(.leading).frame(width: 110) }
                        TextField("", text: $f.value, prompt: Text(L("内容"))).labelsHidden()
                    }
                }
            }
            plus(L("添加信息")) { draft.wrappedValue.fields.append(Field(key: "", value: "")) }
        }
        Section(L("说明")) { TextEditor(text: draft.body).font(.body).frame(minHeight: 120).scrollContentBackground(.hidden) }
    }
    func minus(_ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: "minus.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .red).font(.title3) }
            .buttonStyle(.borderless).accessibilityLabel(name)
    }
    func plus(_ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .green).font(.title3)
                Text(name).foregroundStyle(.tint)
            }
        }.buttonStyle(.borderless)
    }
}

/// 所有小窗口共用：左取消、中标题、右完成。没成功就留在原处，把原因写在下面。
struct Panel<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    let title: String; let width, height: CGFloat
    var done = L("完成"); var ready = true; var action: (() async -> String?)?
    @State var problem: String?
    @State var working = false
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.headline)
                HStack {
                    if action != nil { Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.borderless).foregroundStyle(.tint) }
                    Spacer()
                    Button(done) {
                        guard let action else { return dismiss() }
                        working = true; Task { problem = await action(); working = false; if problem == nil { dismiss() } }
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderless)
                        .fontWeight(.semibold).foregroundStyle(ready ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)).disabled(!ready || working)
                }
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            content.frame(height: height - 40)
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 16)
            }
        }.frame(width: width)
    }
}

struct FillView: View {
    @EnvironmentObject var store: Store
    let card: Card; let fixedName: String?
    @State var name = ""
    @State var value = ""
    var problem: String?   // 自检截图用
    var target: String { fixedName ?? name }
    var nameOK: Bool { target.range(of: "^[A-Z][A-Z0-9_]+$", options: .regularExpression) != nil }

    var body: some View {
        Panel(title: fixedName.map(label) ?? L("添加密钥"), width: 420, height: fixedName == nil ? 256 : 216, done: L("存储"),
              ready: nameOK && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: {
            let no = await store.tried("set", ["id": card.id, "values": [target: value]], done: L("已存储"))
            if no == nil { value = "" }
            return no
        }, problem: problem) {
            Form {
                if fixedName == nil {
                    TextField(L("名称"), text: Binding(get: { name }, set: { name = $0.uppercased().replacing(/[ \-]/, with: "_") }), prompt: Text("API_KEY"))
                }
                TextEditor(text: $value).font(.body.monospaced()).frame(height: 62).scrollContentBackground(.hidden).accessibilityLabel(L("内容"))
                    .overlay(alignment: .topLeading) { if value.isEmpty { Text(L("粘贴或输入")).foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false) } }
                Button(L("从文件选取…")) {
                    let p = NSOpenPanel()
                    p.showsHiddenFiles = true
                    if p.runModal() == .OK, let u = p.url, let s = try? String(contentsOf: u, encoding: .utf8) { value = s }
                }.buttonStyle(.borderless).foregroundStyle(.tint)
            }.formStyle(.grouped).scrollDisabled(true)
        }
    }
}

struct NewCardView: View {
    @EnvironmentObject var store: Store
    let done: (String) -> Void
    @State var type = "服务器"
    @State var name = ""
    @State var id = ""
    @State var edited = false
    static func slug(_ s: String) -> String {
        let latin = s.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? ""
        return String(latin.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.split(separator: "-").joined(separator: "-").prefix(50))
    }
    var body: some View {
        Panel(title: L("新建卡片"), width: 400, height: 210, done: L("新建"), ready: !name.trimmingCharacters(in: .whitespaces).isEmpty && !id.isEmpty, action: {
            let no = await store.tried("new", ["id": id, "type": type, "name": name.trimmingCharacters(in: .whitespaces)])
            if no == nil { done(id) }
            return no
        }) {
            Form {
                Picker(L("类型"), selection: $type) { ForEach(store.types, id: \.self) { Text(D($0)) } }
                TextField(L("名称"), text: $name, prompt: Text(L("测试服务器")))
                TextField(L("编号"), text: Binding(get: { id }, set: { id = $0; edited = true }), prompt: Text("test-server"))
            }
            .formStyle(.grouped).scrollDisabled(true)
            .onChange(of: name) { _, n in if !edited { id = Self.slug(n) } }
        }
    }
}

struct LogView: View {
    @EnvironmentObject var store: Store
    let only: String?
    static let words = ["run": L("使用"), "connect": L("连接"), "ask": L("请求填写"), "init": L("启用"), "restore": done("恢复"), "新建": done("新建"), "本人解锁": done("解锁"), "本人查看": L("查看明文"), "本人复制": done("拷贝"), "弹窗显示": L("弹窗显示明文"), "长期授权": L("打开免询问"), "取消授权": L("关闭免询问")]
    /// 一眼分出是用了、拒了，还是改了设置。
    static func look(_ a: String) -> (icon: String, color: Color) {
        switch a {
        case "run", "connect": ("terminal.fill", .blue)
        case "被拒绝", "没人点", "没有填": ("hand.raised.fill", .red)
        case "弹窗显示", "本人查看", "本人复制", "本人解锁": ("eye.fill", .indigo)
        case "ask", "填密钥", "导入", "核对": ("key.fill", .orange)
        case "长期授权", "取消授权", "恢复询问", "改权限", "改地址": ("checkmark.shield.fill", .green)
        case "删密钥": ("trash.fill", .red)
        default: ("square.and.pencil", .gray)
        }
    }
    enum Show: CaseIterable { case all, used, denied
        var title: String { switch self { case .all: L("全部"); case .used: L("用过密钥"); case .denied: L("没放行") } }
        func has(_ a: String) -> Bool { switch self { case .all: true; case .used: ["run", "connect", "弹窗显示", "本人复制"].contains(a); case .denied: ["被拒绝", "没人点", "没有填"].contains(a) } }
    }
    @State var show = Show.all
    var days: [(String, [LogLine])] {
        let lines = store.log.filter { l in show.has(l.动作) && (only.map { l.卡片.split(separator: ",").contains(Substring($0)) } ?? true) }
        return Dictionary(grouping: lines) { String($0.时间.prefix(10)) }.sorted { $0.key > $1.key }
    }
    func day(_ s: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "zh_CN")
        guard let d = f.date(from: s) else { return s }
        if Calendar.current.isDateInToday(d) { return L("今天") }
        if Calendar.current.isDateInYesterday(d) { return L("昨天") }
        f.locale = Lang.locale; f.dateFormat = L("M月d日 EEE"); return f.string(from: d)
    }
    func name(_ ids: String) -> String {
        ids.isEmpty ? "AI KeyBox" : ids.split(separator: ",").map { i in store.cards.first { $0.id == i }?.名称 ?? String(i) }.joined(separator: comma)
    }
    var body: some View {
        Panel(title: L("使用记录"), width: 640, height: 600) {
            VStack(spacing: 0) {
                Picker(L("使用记录"), selection: $show) { ForEach(Show.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(width: 300).padding(.top, 10)
                Form { ForEach(days, id: \.0) { d, lines in Section(day(d)) { ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) } } } }
                    .formStyle(.grouped)
                    .overlay { if days.isEmpty { ContentUnavailableView(L("没有记录"), systemImage: "clock") } }
            }
        }
    }
    func line(_ l: LogLine) -> some View {
        let k = Self.look(l.动作), what = Self.words[l.动作] ?? D(l.动作), red = Show.denied.has(l.动作)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: k.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(k.color).frame(width: 28, height: 28).background(k.color.opacity(0.13), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(only == nil ? name(l.卡片) : what).lineLimit(1)
                Text(only == nil ? "\(D(l.谁)) · \(what)" : D(l.谁)).font(.callout).foregroundStyle(red ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                if ["run", "connect", "被拒绝", "没人点"].contains(l.动作), !l.详情.isEmpty {
                    Text(l.详情.replacingOccurrences(of: "\n", with: " ")).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            Text(l.时间.dropFirst(11).prefix(5)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }.padding(.vertical, 3).help(l.详情)
    }
}

/// 关掉窗口不退出，1 小时内再打开不用重新输密码。
final class StayOpen: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ n: Notification) { Typing.exact() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct KnokeyApp: App {
    @StateObject var store = Store.shared
    #if DEBUG
    @NSApplicationDelegateAdaptor(SelfTest.self) var test
    #else
    @NSApplicationDelegateAdaptor(StayOpen.self) var stay
    #endif
    var body: some Scene {
        Window("AI KeyBox", id: "main") {
            #if DEBUG
            Color.clear   // 自检自己开窗口；主窗口若也在读写同一份数据，结果会乱
            #else
            RootView().environmentObject(store).onOpenURL { store.handle($0) }.frame(minWidth: 920, minHeight: 580)
            #endif
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .help) {}
            CommandGroup(after: .appInfo) { Button(store.vault == nil ? L("解锁") : L("锁定")) { if store.vault == nil { Task { await store.unlock() } } else { store.lock() } }.keyboardShortcut("l").disabled(store.setup) }
        }
        Settings { SettingsView().environmentObject(store) }
    }
}
