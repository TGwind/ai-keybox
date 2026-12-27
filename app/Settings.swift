// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 设置页：Agent、安全、数据、关于。
import SwiftUI
import AppKit

enum Page: String, CaseIterable, Identifiable {
    case agent = "Agent", safety = "安全", data = "数据", about = "通用"
    var id: String { rawValue }
    var title: String { D(rawValue) }
    var kind: Kind {
        switch self {
        case .agent: Kind(icon: "sparkles", color: .purple)
        case .safety: Kind(icon: "lock.fill", color: .blue)
        case .data: Kind(icon: "externaldrive.fill", color: .green)
        case .about: Kind(icon: "gearshape.fill", color: .gray)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(Page.allCases) { p in
                    Button { store.page = p } label: {
                        HStack(spacing: 10) {
                            Image(systemName: p.kind.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(width: 26, height: 26)
                                .background(p.kind.color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            Text(p.title).font(.system(size: 14, weight: store.page == p ? .semibold : .regular))
                            Spacer()
                            if p == .agent, store.expired { Circle().fill(.orange).frame(width: 8, height: 8).accessibilityLabel(L("需要处理")) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                        .background(store.page == p ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }.buttonStyle(.plain).accessibilityAddTraits(store.page == p ? .isSelected : [])
                }
                Spacer()
            }.padding(14).frame(width: 190).background(.quaternary.opacity(0.25))
            VStack(alignment: .leading, spacing: 0) {
                Text(store.page.title).font(.system(size: 28, weight: .bold)).padding(.horizontal, 30).padding(.top, 26)
                Group {
                    switch store.page {
                    case .agent: AgentPage()
                    case .safety: SafetyPage()
                    case .data: DataPage()
                    case .about: AboutPage()
                    }
                }.formStyle(.grouped).scrollContentBackground(.hidden).font(.system(size: 14)).environment(\.defaultMinListRowHeight, 48).headerProminence(.increased).padding(.horizontal, 10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 780, height: 560)
        .disabled(store.busy)
        .task { await store.loadAgents(); }
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button(L("好")) {} }
    }
}

/// 每个 Agent 一组，两个开关：会不会先来查，用密钥要不要问。
struct AgentPage: View {
    @EnvironmentObject var store: Store
    @State var copied = false
    var body: some View {
        Form {
            if store.expired {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("免询问已失效")).font(.headline)
                            Text(store.before.isEmpty ? L("系统读不到原来的授权，请在下面重新打开。") : L("系统读不到原来的授权，\(store.before.joined(separator: comma)) 要重新打开一次。")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !store.before.isEmpty { Button(L("重新打开")) { Task { await store.regrant() } }.buttonStyle(.borderedProminent) }
                    }.padding(.vertical, 6)
                }
            }
            if store.allOpen {
                Section {
                    LabeledContent { Button(L("关闭")) { Task { await store.closeAll() } } } label: { Text(L("所有程序免询问")); Text(L("旧版的「全部放行」还开着")) }
                }
            }
            ForEach(store.agents) { a in
                if a.found || a.granted {
                    Section(a.name) {
                        if !a.added { Toggle(L("先来 AI KeyBox 查连接信息"), isOn: Binding(get: { a.on }, set: { on in Task { await store.setAgent(a.id, on) } })) }
                        Toggle(L("使用密钥不再询问"), isOn: Binding(get: { a.granted }, set: { on in Task { await store.grant(a.id, on) } }))
                    }
                }
            }
            Section {
                ForEach(store.agents.filter { !$0.found && !$0.granted }) { a in LabeledContent(a.name, value: L("没有安装")) }
                LabeledContent(L("其他 Agent")) {
                    HStack(spacing: 16) {
                        Button(copied ? L("已拷贝") : L("拷贝使用说明")) { Task { copied = await store.copyRule() } }
                        Button(L("允许不再询问…")) {
                            let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.message = L("选取要授权的 Agent"); p.prompt = L("选取"); p.showsHiddenFiles = true
                            if p.runModal() == .OK, let u = p.url { Task { await store.grant("", true, path: u.path) } }
                        }
                    }.buttonStyle(.borderless).foregroundStyle(.tint)
                }
            } footer: { Text(L("打开「不再询问」后，它和它运行的程序可以直接使用密钥。「每次必问」和「禁止」的卡片除外。")).foregroundStyle(.secondary) }
        }
    }
}

struct SafetyPage: View {
    @EnvironmentObject var store: Store
    @State var atOpen = Prefs.unlockAtOpen
    var body: some View {
        Form {
            Section(L("密钥明文")) {
                LabeledContent(store.vault == nil ? L("已锁定") : L("正在显示")) {
                    Button(store.vault == nil ? L("解锁") : L("立即锁定")) { if store.vault == nil { Task { await store.unlock() } } else { store.lock() } }.disabled(!store.ready)
                }
                Picker(L("解锁后显示"), selection: Binding(get: { Store.unlockFor }, set: { store.setUnlockFor($0) })) {
                    Text(L("5 分钟")).tag(300.0); Text(L("15 分钟")).tag(900.0); Text(L("1 小时")).tag(3600.0)
                }
                Toggle(L("打开 AI KeyBox 时解锁"), isOn: $atOpen).onChange(of: atOpen) { _, v in Prefs.unlockAtOpen = v }
            }
            Section { LabeledContent(L("拷贝的密钥"), value: L("\(Int(Store.clearAfter)) 秒后从剪贴板清除")) }
        }
    }
}

struct DataPage: View {
    @EnvironmentObject var store: Store
    @State var git: Backup.State?
    @State var working = false
    var body: some View {
        Form {
            Section(L("本机")) {
                LabeledContent(L("卡片"), value: L("\(store.cards.count) 张"))
                LabeledContent(L("位置")) {
                    HStack(spacing: 12) {
                        Text(Local.box.replacingOccurrences(of: Local.home, with: "~")).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Button(L("显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Local.box)]) }.buttonStyle(.borderless).foregroundStyle(.tint)
                    }
                }
            }
            Section {
                if let g = git, g.remote {
                    LabeledContent(g.pending == 0 ? L("已全部备份") : L("有 \(g.pending) 处没备份")) {
                        Button(working ? L("正在备份…") : L("备份到 Git")) { go { try await Backup.push(Local.box) } }.disabled(working || g.pending == 0)
                    }
                    if let d = g.last { LabeledContent(L("上次备份"), value: d.formatted(.dateTime.month().day().hour().minute().locale(Lang.locale))) }
                }
                LabeledContent(L("拷贝一份")) {
                    Button(L("选取位置…")) {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = L("备份到这里")
                        if p.runModal() == .OK, let u = p.url { go { _ = try Backup.copy(Local.box, to: u) } }
                    }.disabled(working)
                }
            } header: { Text(L("备份")) } footer: { Text(L("备份里的密钥是加密的，换 Mac 时要用恢复钥匙打开。")).foregroundStyle(.secondary) }
        }
        .task { git = await Backup.state(Local.box) }
    }
    func go(_ work: @escaping () async throws -> Void) {
        working = true
        Task { if await store.step(work) { store.toast = L("已备份") }; git = await Backup.state(Local.box); working = false }
    }
}

struct AboutPage: View {
    @EnvironmentObject var store: Store
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var body: some View {
        Form {
            Section {
                HStack(spacing: 18) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI KeyBox").font(.title.bold())
                        Text(L("版本 \(version)")).foregroundStyle(.secondary).textSelection(.enabled)
                        Text(L("© 2026 TGwind · MIT 许可")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.updated { Button(L("重新打开新版")) { store.relaunch() }.buttonStyle(.borderedProminent) }
                }.padding(.vertical, 8)
            }
            Section {
                Picker(L("语言"), selection: Binding(get: { Lang.chosen }, set: { store.setLanguage($0) })) {
                    Text(L("跟随系统")).tag(""); Text(verbatim: "中文").tag("zh"); Text(verbatim: "English").tag("en")
                }
            } footer: { Text(L("换语言会重新打开软件，命令和弹窗也一起换。")).foregroundStyle(.secondary) }
        }
    }
}
extension Store {
    /// 记下来再重新打开。命令读的是同一个文件；系统菜单看软件自己的 AppleLanguages。
    func setLanguage(_ l: String) {
        guard l != Lang.chosen else { return }
        guard !drafts.values.contains(where: \.dirty) else { message = L("有没保存的修改，请先保存。"); return }
        do { try saveLanguage(l) } catch { message = error.localizedDescription; return }
        relaunch()
    }
    func saveLanguage(_ l: String) throws {
        try FileManager.default.createDirectory(atPath: Local.keys, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try l.write(toFile: Lang.file, atomically: true, encoding: .utf8)
        if l.isEmpty { Prefs.all.removeObject(forKey: "AppleLanguages") } else { Prefs.all.set([l == "zh" ? "zh-Hans" : "en"], forKey: "AppleLanguages") }
    }
}

/// 备份：数据文件夹是 Git 仓库就提交并推送；也可以整份拷到别处。卡片以外的文件不动。
enum Backup {
    struct State { let last: Date?; let pending: Int; let remote: Bool }
    /// 没有 Git 的 Mac 上运行 git 会弹安装窗口，所以先看是不是仓库。
    static func isRepo(_ box: String) -> Bool { FileManager.default.fileExists(atPath: box + "/.git") }
    static func git(_ box: String, _ args: [String]) async throws -> String {
        try await Task.detached {
            let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", box, "-c", "core.quotepath=off"] + args
            p.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=15"]) { $1 }
            p.standardOutput = o; p.standardError = o; p.standardInput = FileHandle.nullDevice
            try p.run()
            let d = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw Oops(text: L("备份没有成功：") + (d.split(separator: "\n").last.map(String.init) ?? L("Git 出错"))) }
            return d
        }.value
    }
    static func what(_ box: String) -> [String] { ["卡片", "密文"].map { (part(box, $0) as NSString).lastPathComponent } }
    static func state(_ box: String) async -> State? {
        guard isRepo(box), let s = try? await git(box, ["status", "--porcelain", "--untracked-files=all", "--"] + what(box)) else { return nil }
        let remote = ((try? await git(box, ["remote"])) ?? "").isEmpty == false
        let ahead = (try? await git(box, ["rev-list", "--count", "@{u}..HEAD"])).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let t = (try? await git(box, ["log", "-1", "--format=%ct", "@{u}"])).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return State(last: t.map { Date(timeIntervalSince1970: $0) }, pending: s.split(separator: "\n").count + ahead, remote: remote)
    }
    static func push(_ box: String) async throws {
        _ = try await git(box, ["add", "-A", "--"] + what(box))
        if !(try await git(box, ["diff", "--cached", "--name-only", "--"] + what(box))).isEmpty {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
            _ = try await git(box, ["commit", "-q", "-m", L("备份 ") + f.string(from: Date()), "--"] + what(box))
        }
        _ = try await git(box, ["push", "-q"])
    }
    static func copy(_ box: String, to folder: URL) throws -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let to = folder.appendingPathComponent(L("AI KeyBox 备份 ") + f.string(from: Date())), fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for d in what(box) { try fm.copyItem(atPath: box + "/" + d, toPath: to.path + "/" + d) }
        return to
    }
}
