// Knokey 的桌面管理软件。不联网、不开端口，读写都走本机的 key 命令。
import SwiftUI
import AppKit
import LocalAuthentication

// MARK: - 数据

struct Brief: Codable, Identifiable, Hashable {
    let id, 名称, 类型, 环境, 权限, 地址, 归属, 文本: String
    let 缺密钥: [String]
}
struct ListReply: Codable { let cards: [Brief]; let ready: Bool; let types: [String] }
struct Secret: Codable, Hashable { let name: String; let stored: Bool; let level, date, cipher: String }
struct Card: Codable { let id, rev, 权限, body: String; let fields: [[String]]; let secrets: [Secret] }
struct LogLine: Codable, Hashable { let 时间, 谁, 动作, 卡片, 详情: String }
struct LogReply: Codable { let log: [LogLine] }
struct Flag: Codable { let error, warn: String? }

struct Field: Identifiable, Hashable { let id = UUID(); var key: String; var value: String }
struct Draft { var rev: String; var fields: [Field]; var body: String; var dirty = false }

// MARK: - 调用本机命令

enum Local {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    #if DEBUG
    static let key = ProcessInfo.processInfo.environment["KNOKEY_BACKEND"] ?? home + "/.local/bin/key"
    static let box = ProcessInfo.processInfo.environment["KNOKEY_BOX"] ?? home + "/Knokey"
    static let keys = URL(fileURLWithPath: box).deletingLastPathComponent().path + "/keys"
    static var authenticate = Vault.authenticate   // 自检时换掉，不弹窗
    #else
    static let keys = home + "/.config/knokey"
    static func authenticate() async throws -> LAContext { try await Vault.authenticate() }
    static let key = home + "/.local/bin/key"
    static let box = (try? String(contentsOfFile: home + "/.config/knokey/box", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? home + "/Knokey"
    #endif

    static func run(_ tool: String, _ args: [String], input: Data = Data()) async throws -> (Int32, Data) {
        try await Task.detached {
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("FNOX_") }
            env["PATH"] = home + "/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            env["LANG"] = "zh_CN.UTF-8"; env["PYTHONUTF8"] = "1"
            env["FNOX_CONFIG_DIR"] = home + "/.config/knokey/no-global"
            env["FNOX_DAEMON"] = "off"; env["FNOX_AUDIT"] = "off"
            p.environment = env
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { throw Oops(text: "找不到 \(tool)，请确认 key 命令还在。") }
            i.fileHandleForWriting.write(input)
            try? i.fileHandleForWriting.close()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, d)
        }.value
    }

    static func api(_ op: String, _ body: [String: Any] = [:]) async throws -> Data {
        let (_, d) = try await run(key, ["api", op], input: JSONSerialization.data(withJSONObject: body))
        guard let f = try? JSONDecoder().decode(Flag.self, from: d) else { throw Oops(text: "key 命令没有正常返回，请在终端运行 key find 看看。") }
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
    static var unlockFor = 3600.0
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
            cards = r.cards; ready = r.ready; types = r.types
            let l: LogReply = try await Local.get("log")
            log = l.log
            stamp = now
        } catch { message = error.localizedDescription }
    }

    /// AI 或命令行改了卡片时，软件自动跟上。
    private func currentStamp() -> String {
        let fm = FileManager.default
        return ["卡片", "密文"].flatMap { d in
            ((try? fm.contentsOfDirectory(atPath: "\(Local.box)/\(d)")) ?? []).filter { !$0.hasPrefix("tmp") && !$0.hasPrefix(".") }.sorted().map { f in
                let a = try? fm.attributesOfItem(atPath: "\(Local.box)/\(d)/\(f)")
                return "\(f)\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }
        }.joined()
    }
    func refreshIfChanged() async {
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

    private func decrypt() {
        if vault != nil, ContinuousClock.now >= until { lock() }
        guard let vault, let card else { plain = [:]; return }
        var out: [String: String] = [:], opened: [String: [String: String]] = [:]
        for s in card.secrets where s.stored {
            do {
                if opened[s.cipher] == nil { opened[s.cipher] = try vault.open(s.cipher) }
                out[s.name] = opened[s.cipher]?[s.name]
            } catch { lock(); message = "没有解开，请重新解锁。"; return }
        }
        plain = out
    }
    /// 输一次登录密码，1 小时内所有卡片都直接显示明文。
    func unlock() async {
        if vault != nil, ContinuousClock.now >= until { lock() }
        guard vault == nil else { return }
        do {
            let c = try await Local.authenticate()
            vault = try Vault(folder: Local.keys, context: c)
            until = .now + .seconds(Store.unlockFor)
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Store.unlockFor), clock: .continuous)
                if !Task.isCancelled { self?.lock() }
            }
            decrypt()
            c.interactionNotAllowed = true   // 之后凭据失效就报错，不连环弹窗
        } catch { if error.localizedDescription != "已取消" { message = error.localizedDescription }; return }
        guard vault != nil else { return }
        _ = try? await Local.api("note", ["action": "本人解锁", "detail": "1 小时内显示明文"])
        if let l: LogReply = try? await Local.get("log") { log = l.log }
    }
    func lock() { expiry?.cancel(); expiry = nil; vault = nil; plain = [:] }
    func copySecret(_ name: String) async {
        await unlock()
        guard let v = plain[name] else { return }
        Store.copy(v); toast = "已拷贝"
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

struct Kind { let icon: String; let color: Color }
let kinds: [String: Kind] = [
    "服务器": Kind(icon: "server.rack", color: .blue), "机器配置": Kind(icon: "desktopcomputer", color: .gray),
    "环境配置": Kind(icon: "slider.horizontal.3", color: .orange), "数据库": Kind(icon: "cylinder.split.1x2.fill", color: .purple),
    "云账号": Kind(icon: "cloud.fill", color: .cyan), "Webhook": Kind(icon: "bell.fill", color: .pink), "网页账号": Kind(icon: "globe", color: .green)]
let levels: [(id: String, name: String, icon: String, color: Color)] = [
    ("自动", "自动", "bolt.fill", .green), ("问我", "每次问我", "hand.raised.fill", .secondary), ("禁止", "禁止", "nosign", .red)]
let headKeys = ["名称", "类型", "环境", "归属"]

/// 常见字段给人看的名字；AI 和命令行仍用原名。
func label(_ k: String) -> String {
    let known = ["host": "地址", "port": "端口", "user": "用户名", "PASSWORD": "密码", "SSH_PASSWORD": "登录密码", "DB_PASSWORD": "数据库密码",
                 "SSH_PRIVATE_KEY": "私钥", "WEBHOOK_URL": "Webhook 地址"]
    if let v = known[k] { return v }
    if k.hasSuffix("ACCESS_KEY_ID") { return "AccessKey ID" }
    if k.hasSuffix("ACCESS_KEY_SECRET") { return "AccessKey Secret" }
    return k
}

struct Tile: View {
    let type: String; var size: CGFloat = 26
    var body: some View {
        let k = kinds[type] ?? Kind(icon: "doc.fill", color: .gray)
        Image(systemName: k.icon).font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(k.color.gradient, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

enum Filter: Hashable {
    case all, missing, type(String), owner(String)
    var title: String {
        switch self { case .all: "全部"; case .missing: "待填写"; case .type(let t): t; case .owner(let o): o }
    }
}

struct MainView: View {
    @EnvironmentObject var store: Store
    @State var filter: Filter? = .all
    @State var selected: String?
    @State var search = ""
    @State var adding = false
    @State var showLog = false
    let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    func hit(_ c: Brief, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .missing: !c.缺密钥.isEmpty
        case .type(let t): c.类型 == t
        case .owner(let o): c.归属 == o
        }
    }
    var shown: [Brief] {
        let words = search.lowercased().split(separator: " ")
        return store.cards.filter { c in (words.isEmpty ? hit(c, filter ?? .all) : true) && words.allSatisfy { (c.文本 + c.id).contains($0) } }
            .sorted { $0.名称.localizedStandardCompare($1.名称) == .orderedAscending }
    }
    func count(_ f: Filter) -> Int { store.cards.filter { hit($0, f) }.count }

    var body: some View {
        NavigationSplitView {
            List(selection: $filter) {
                Label("全部", systemImage: "tray.full").badge(store.cards.count).tag(Filter.all)
                if count(.missing) > 0 { Label("待填写", systemImage: "exclamationmark.circle").badge(count(.missing)).tag(Filter.missing) }
                Section("类型") {
                    ForEach(store.types.filter { count(.type($0)) > 0 }, id: \.self) { t in
                        Label(t, systemImage: kinds[t]?.icon ?? "doc").badge(count(.type(t))).tag(Filter.type(t))
                    }
                }
                Section("归属") {
                    ForEach(Set(store.cards.map(\.归属)).filter { !$0.isEmpty }.sorted(), id: \.self) { o in
                        Label(o, systemImage: o == "公司" ? "building.2" : "person").badge(count(.owner(o))).tag(Filter.owner(o))
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "搜索")
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } content: {
            List(shown, selection: $selected) { c in
                HStack(spacing: 10) {
                    Tile(type: c.类型)
                    Text(c.名称).lineLimit(1)
                    Spacer(minLength: 4)
                    if store.drafts[c.id]?.dirty == true { Circle().fill(.blue).frame(width: 7, height: 7).help("未保存") }
                    if !c.缺密钥.isEmpty { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("待填写") }
                    if let l = levels.first(where: { $0.id == c.权限 }) {
                        Image(systemName: l.icon).font(.caption).foregroundStyle(l.color).frame(width: 16).help("AI 使用：\(l.name)").accessibilityLabel(l.name)
                    }
                }
                .padding(.vertical, 5).tag(c.id)
            }
            .overlay { if shown.isEmpty { ContentUnavailableView(search.isEmpty ? "没有卡片" : "无结果", systemImage: "magnifyingglass") } }
            .navigationTitle(search.isEmpty ? (filter ?? .all).title : "搜索")
            .navigationSplitViewColumnWidth(min: 250, ideal: 290)
            .toolbar {
                Button { showLog = true } label: { Label("使用记录", systemImage: "clock") }.help("使用记录")
                Button { adding = true } label: { Label("新建", systemImage: "plus") }.keyboardShortcut("n").help("新建")
            }
        } detail: {
            if let id = selected, let c = store.card, c.id == id {
                DetailView(card: c).id(id)
            } else if !store.ready {
                ContentUnavailableView("尚未启用", systemImage: "key", description: Text("在终端运行 key init"))
            } else {
                Color.clear
            }
        }
        .task { await store.reload(); if selected == nil { selected = shown.first?.id }; if store.ready { await store.unlock() } }
        .onChange(of: selected) { _, id in if let id { Task { await store.open(id) } } }
        .onReceive(timer) { _ in Task { await store.refreshIfChanged() } }
        .sheet(isPresented: $adding) { NewCardView { id in selected = id; filter = .all; search = ""; store.editing.insert(id) } }
        .sheet(isPresented: $showLog) { LogView(only: nil) }
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("好") {} }
        .overlay(alignment: .bottom) {
            if let t = store.toast {
                Label(t, systemImage: "checkmark").font(.callout.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule()).padding(.bottom, 20).transition(.opacity)
                    .task(id: t) { try? await Task.sleep(for: .seconds(1.6)); if store.toast == t { withAnimation { store.toast = nil } } }
            }
        }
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
    func value(_ k: String) -> String { card.fields.first { $0[0] == k }?[1] ?? "" }
    func finish(force: Bool = false) {
        guard store.drafts[card.id]?.dirty == true else { store.editing.remove(card.id); return }
        Task { warn = await store.save(card.id, force: force) != nil }
    }

    var body: some View {
        Form { if editing { editor } else { reader } }
            .formStyle(.grouped)
            .navigationTitle("")
            .disabled(store.busy)
            .toolbar {
                ToolbarItem(placement: .principal) { Spacer() }
                ToolbarItemGroup(placement: .primaryAction) { if editing {
                    Button("取消") { Task { await store.revert(card.id) } }.keyboardShortcut(.cancelAction)
                    Button("完成") { finish() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
                } else {
                    Button("编辑") { store.editing.insert(card.id) }.keyboardShortcut("e")
                    Menu {
                        Button("添加密钥…", systemImage: "key") { filling = Filling(name: nil) }
                        Button("使用记录", systemImage: "clock") { showLog = true }
                        Button("拷贝编号", systemImage: "number") { Store.copyPlain(card.id); store.toast = "已拷贝" }
                    } label: { Label("更多", systemImage: "ellipsis") }.menuIndicator(.hidden)
                } }
            }
            .sheet(item: $filling) { FillView(card: card, fixedName: $0.name) }
            .sheet(isPresented: $showLog) { LogView(only: card.id) }
            .confirmationDialog("删除「\(label(deleting?.name ?? ""))」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
                Button("删除", role: .destructive) { Task { await store.change("forget", ["id": card.id, "name": s.name]) } }
            } message: { _ in Text("无法恢复") }
            .alert("内容像是密码", isPresented: $warn) {
                Button("修改", role: .cancel) {}
                Button("仍然保存") { finish(force: true) }
            } message: { Text("AI 能看到这里。密码请存为密钥。") }
    }

    // 平时只看
    @ViewBuilder var reader: some View {
        Section {
            HStack(spacing: 14) {
                Tile(type: value("类型"), size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value("名称")).font(.title2.weight(.semibold)).textSelection(.enabled)
                    Text([value("类型"), value("环境"), value("归属")].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
        }
        let who = card.fields.filter { ["账号", "user"].contains($0[0]) && !$0[1].isEmpty }
        if !card.secrets.isEmpty {
            Section {
                ForEach(who, id: \.self) { f in
                    LabeledContent(label(f[0])) {
                        HStack(spacing: 10) {
                            Text(f[1]).textSelection(.enabled).foregroundStyle(.primary)
                            Button { Store.copyPlain(f[1]); store.toast = "已拷贝" } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("拷贝")
                        }
                    }
                }
                ForEach(card.secrets, id: \.self) { s in
                    LabeledContent(label(s.name)) {
                        if s.stored {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if let v = store.plain[s.name] {
                                    Text(v).font(.body.monospaced()).textSelection(.enabled).foregroundStyle(.primary)
                                        .multilineTextAlignment(v.contains("\n") ? .leading : .trailing).accessibilityHidden(true)
                                } else {
                                    Text("••••••••").foregroundStyle(.secondary).accessibilityLabel("已隐藏")
                                }
                                Button { Task { await store.copySecret(s.name) } } label: { Image(systemName: "doc.on.doc") }
                                    .buttonStyle(.borderless).help("拷贝").accessibilityLabel("拷贝\(label(s.name))")
                            }
                        } else {
                            Button("填写") { filling = Filling(name: s.name) }.buttonStyle(.borderless).foregroundStyle(.tint)
                        }
                    }
                    .help(s.name)
                    .contextMenu {
                        if s.stored { Button("更换…") { filling = Filling(name: s.name) } }
                        Button("删除…", role: .destructive) { deleting = s }
                    }
                }
            } header: {
                HStack {
                    Text(who.isEmpty ? "密钥" : "登录")
                    Spacer()
                    if store.vault == nil && card.secrets.contains(where: \.stored) {
                        Button("显示明文") { Task { await store.unlock() } }.buttonStyle(.borderless).foregroundStyle(.tint).font(.callout)
                    }
                }
            }
        }
        Section {
            Picker("AI 使用", selection: Binding(get: { card.权限 }, set: { v in
                if v != card.权限 { Task { await store.change("level", ["id": card.id, "level": v]) } }
            })) { ForEach(levels, id: \.id) { Text($0.name).tag($0.id) } }
        }
        let info = card.fields.filter { f in !headKeys.contains(f[0]) && !f[1].isEmpty && (card.secrets.isEmpty || !who.contains(f)) }
        if !info.isEmpty {
            Section("信息") {
                ForEach(info, id: \.self) { f in
                    LabeledContent(label(f[0])) {
                        if let u = URL(string: f[1]), ["http", "https"].contains(u.scheme) { Link(f[1], destination: u).multilineTextAlignment(.trailing) }
                        else { Text(f[1]).textSelection(.enabled).multilineTextAlignment(.trailing) }
                    }
                    .contextMenu { Button("拷贝") { Store.copyPlain(f[1]); store.toast = "已拷贝" } }
                }
            }
        }
        if !card.body.isEmpty {
            Section("说明") {
                Text((try? AttributedString(markdown: card.body.replacing(/(?m)^-\s/, with: "•  "), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(card.body))
                    .textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
            }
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
            TextField("名称", text: head("名称"))
            Picker("类型", selection: head("类型")) { ForEach(options(store.types, value("类型")), id: \.self) { Text($0) } }
            TextField("环境", text: head("环境"), prompt: Text("生产"))
            Picker("归属", selection: head("归属")) { ForEach(options(["个人", "公司"], value("归属")), id: \.self) { Text($0) } }
        }
        Section("密钥") {
            ForEach(card.secrets, id: \.self) { s in
                HStack(spacing: 10) {
                    minus("删除\(label(s.name))") { deleting = s }
                    Text(label(s.name)).help(s.name)
                    Spacer()
                    Button(s.stored ? "更换" : "填写") { filling = Filling(name: s.name) }.buttonStyle(.borderless).foregroundStyle(.tint)
                }
            }
            plus("添加密钥") { filling = Filling(name: nil) }
        }
        Section("信息") {
            ForEach(draft.fields) { $f in
                if !headKeys.contains(f.key) {
                    HStack(spacing: 10) {
                        minus("删除\(f.key)") { draft.wrappedValue.fields.removeAll { $0.id == f.id } }
                        if card.fields.contains(where: { $0[0] == f.key }) { Text(label(f.key)).frame(width: 110, alignment: .leading).lineLimit(1).help(f.key) }
                        else { TextField("", text: $f.key, prompt: Text("名称")).labelsHidden().multilineTextAlignment(.leading).frame(width: 110) }
                        TextField("", text: $f.value, prompt: Text("内容")).labelsHidden()
                    }
                }
            }
            plus("添加信息") { draft.wrappedValue.fields.append(Field(key: "", value: "")) }
        }
        Section("说明") { TextEditor(text: draft.body).font(.body).frame(minHeight: 120).scrollContentBackground(.hidden) }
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

/// 所有小窗口共用：左取消、中标题、右完成。
struct Panel<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    let title: String; let width, height: CGFloat
    var done = "完成"; var ready = true; var action: (() -> Void)?
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.headline)
                HStack {
                    if action != nil { Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.borderless).foregroundStyle(.tint) }
                    Spacer()
                    Button(done) { dismiss(); action?() }.keyboardShortcut(.defaultAction).buttonStyle(.borderless)
                        .fontWeight(.semibold).foregroundStyle(ready ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)).disabled(!ready)
                }
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            content
        }.frame(width: width, height: height)
    }
}

struct FillView: View {
    @EnvironmentObject var store: Store
    let card: Card; let fixedName: String?
    @State var name = ""
    @State var value = ""
    var target: String { fixedName ?? name }
    var nameOK: Bool { target.range(of: "^[A-Z][A-Z0-9_]+$", options: .regularExpression) != nil }

    var body: some View {
        Panel(title: fixedName.map(label) ?? "添加密钥", width: 420, height: fixedName == nil ? 256 : 216, done: "存储",
              ready: nameOK && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: {
            let v = value, n = target
            value = ""
            Task { await store.change("set", ["id": card.id, "values": [n: v]], done: "已存储") }
        }) {
            Form {
                if fixedName == nil {
                    TextField("名称", text: Binding(get: { name }, set: { name = $0.uppercased().replacing(/[ \-]/, with: "_") }), prompt: Text("API_KEY"))
                }
                TextEditor(text: $value).font(.body.monospaced()).frame(height: 62).scrollContentBackground(.hidden).accessibilityLabel("内容")
                Button("从文件选取…") {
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
        Panel(title: "新建卡片", width: 400, height: 210, done: "新建", ready: !name.trimmingCharacters(in: .whitespaces).isEmpty && !id.isEmpty, action: {
            let v = id
            Task {
                await store.change("new", ["id": v, "type": type, "name": name.trimmingCharacters(in: .whitespaces)])
                if store.message == nil { done(v) }
            }
        }) {
            Form {
                Picker("类型", selection: $type) { ForEach(store.types, id: \.self) { Text($0) } }
                TextField("名称", text: $name, prompt: Text("测试服务器"))
                TextField("编号", text: Binding(get: { id }, set: { id = $0; edited = true }), prompt: Text("test-server"))
            }
            .formStyle(.grouped).scrollDisabled(true)
            .onChange(of: name) { _, n in if !edited { id = Self.slug(n) } }
        }
    }
}

struct LogView: View {
    @EnvironmentObject var store: Store
    let only: String?
    static let words = ["run": "使用", "connect": "连接", "ask": "请求填写", "init": "启用", "restore": "恢复", "本人解锁": "解锁", "本人查看": "查看明文", "本人复制": "拷贝"]
    var days: [(String, [LogLine])] {
        let lines = store.log.filter { l in only.map { l.卡片.split(separator: ",").contains(Substring($0)) } ?? true }
        return Dictionary(grouping: lines) { String($0.时间.prefix(10)) }.sorted { $0.key > $1.key }
    }
    func day(_ s: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "zh_CN")
        guard let d = f.date(from: s) else { return s }
        if Calendar.current.isDateInToday(d) { return "今天" }
        if Calendar.current.isDateInYesterday(d) { return "昨天" }
        f.dateFormat = "M月d日 EEE"; return f.string(from: d)
    }
    func name(_ ids: String) -> String {
        ids.isEmpty ? "钥匙管家" : ids.split(separator: ",").map { i in store.cards.first { $0.id == i }?.名称 ?? String(i) }.joined(separator: "、")
    }
    var body: some View {
        Panel(title: "使用记录", width: 480, height: 460) {
            Form {
                ForEach(days, id: \.0) { d, lines in
                    Section(day(d)) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                            LabeledContent {
                                Text(l.时间.dropFirst(11).prefix(5)).monospacedDigit()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(only == nil ? name(l.卡片) : (Self.words[l.动作] ?? l.动作)).lineLimit(1)
                                    Text(only == nil ? "\(l.谁) · \(Self.words[l.动作] ?? l.动作)" : l.谁).font(.callout)
                                        .foregroundStyle(["被拒绝", "没人点", "没有填"].contains(l.动作) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                                }
                            }.help(l.详情)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .overlay { if days.isEmpty { ContentUnavailableView("没有记录", systemImage: "clock") } }
        }
    }
}

/// 关掉窗口不退出，1 小时内再打开不用重新输密码。
final class StayOpen: NSObject, NSApplicationDelegate {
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
        Window("Knokey", id: "main") {
            MainView().environmentObject(store).frame(minWidth: 860, minHeight: 500)
        }
        .defaultSize(width: 1040, height: 680)
        .commands {
            CommandGroup(replacing: .help) {}
            CommandGroup(after: .appInfo) { Button(store.vault == nil ? "解锁" : "锁定") { if store.vault == nil { Task { await store.unlock() } } else { store.lock() } }.keyboardShortcut("l") }
        }
    }
}
