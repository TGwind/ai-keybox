// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 第一次打开时的设置流程。设置页在 Settings.swift。
import SwiftUI
import AppKit

struct AgentRow: Codable, Identifiable, Hashable { let id, name: String; let found, on, granted, added: Bool }
struct AgentReply: Codable { let agents: [AgentRow]; let text: String; let expired: Bool; let before: [String] }
struct Empty: Codable {}

/// 设置流程和主界面二选一。
struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if store.setup { SetupView() } else { MainView() }
    }
}

struct SetupView: View {
    enum Step { case hello, key, restore, agents }
    @EnvironmentObject var store: Store
    @State var step = Step.hello
    @State var identity = Age.newRecovery()   // 只在内存里，存好并核对后就丢掉
    @State var typed = ""
    @State var folder: URL?
    var clean: String { typed.filter { !$0.isWhitespace }.uppercased() }
    var same: Bool { !identity.isEmpty && clean == identity }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            Group {
                switch step {
                case .hello: hello
                case .key: key
                case .restore: restore
                case .agents: agents
                }
            }.frame(width: 460)
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button(L("好")) {} }
        .onAppear { if store.other, step == .hello { step = .restore } }
        .onChange(of: store.other) { _, o in if o, step == .hello { step = .restore } }
    }

    func head(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40, weight: .medium)).foregroundStyle(.tint).frame(height: 52)
            Text(title).font(.title.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 20)
    }
    func main(_ title: String, ready: Bool = true, _ go: @escaping () async -> Void) -> some View {
        Button { Task { await go() } } label: { Text(title).fontWeight(.semibold).frame(width: 220) }
            .buttonStyle(.borderedProminent).controlSize(.extraLarge).keyboardShortcut(.defaultAction).disabled(!ready || store.busy)
    }

    var hello: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
            Text("AI KeyBox").font(.largeTitle.bold())
            Text(L("让 AI 用上密钥，不用把密钥发给它")).font(.title3).foregroundStyle(.secondary).padding(.bottom, 28)
            main(L("开始使用")) { step = .key }
            Button(L("从旧 Mac 恢复")) { step = .restore }.buttonStyle(.borderless).foregroundStyle(.tint)
        }
    }
    var key: some View {
        VStack(spacing: 14) {
            head("key.fill", L("存好恢复钥匙"), L("这台 Mac 坏了，只能靠它找回密钥。\n请存进「密码」App，不要发给任何人。"))
            Text(identity.prefix(37) + "\n" + identity.dropFirst(37)).font(.callout.monospaced()).textSelection(.enabled).multilineTextAlignment(.center)
                .padding(16).frame(maxWidth: .infinity).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button(L("拷贝")) { Store.copy(identity); store.toast = nil }.buttonStyle(.borderless).foregroundStyle(.tint)
            TextField(L("存好后，粘贴回来核对"), text: $typed).textFieldStyle(.roundedBorder).controlSize(.large).multilineTextAlignment(.center).padding(.bottom, 14)
            main(L("继续"), ready: same) { if await store.enable(identity) { typed = ""; identity = ""; step = .agents } }
            Button(L("返回")) { step = .hello }.buttonStyle(.borderless).foregroundStyle(.tint)
        }
    }
    var restore: some View {
        VStack(spacing: 14) {
            head("arrow.clockwise", L("从旧 Mac 恢复"), store.other ? L("找到了原来的数据。输入恢复钥匙，就能在这台 Mac 上使用。") : L("先把旧 Mac 上的 AI-KeyBox 文件夹拷过来，再输入恢复钥匙。"))
            if !store.other {
                Button(folder?.lastPathComponent ?? L("选取文件夹…")) {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    if p.runModal() == .OK { folder = p.url }
                }.controlSize(.large)
            }
            SecureField(L("恢复钥匙"), text: $typed).textFieldStyle(.roundedBorder).controlSize(.large).multilineTextAlignment(.center).padding(.bottom, 14)
            main(L("恢复"), ready: !typed.isEmpty && (store.other || folder != nil)) {
                if await store.restore(clean, from: store.other ? nil : folder?.path) { typed = ""; step = .agents }
            }
            Button(L("返回")) { typed = ""; step = .hello }.buttonStyle(.borderless).foregroundStyle(.tint)
        }
    }
    var agents: some View {
        VStack(spacing: 0) {
            head("sparkles", L("连接 Agent"), L("打开后，它会先到 AI KeyBox 查连接信息。"))
            Form { AgentSection() }.formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden).frame(height: 190)
            main(L("完成")) { await store.reload(); store.setup = false }
        }
    }
}

struct AgentSection: View {
    @EnvironmentObject var store: Store
    @State var copied = false
    var body: some View {
        Section {
            ForEach(store.agents.filter { !$0.added }) { a in
                Toggle(isOn: Binding(get: { a.on }, set: { on in Task { await store.setAgent(a.id, on) } })) {
                    Text(a.name)
                    if !a.found { Text(L("没有安装")) }
                }.disabled(!a.found || store.busy)
            }
            LabeledContent(L("其他 Agent")) {
                Button(copied ? L("已拷贝") : L("拷贝说明")) { Task { copied = await store.copyRule() } }.buttonStyle(.borderless).foregroundStyle(.tint)
            }
        }
        .task { await store.loadAgents() }
    }
}

extension Store {
    func enable(_ identity: String) async -> Bool { await step { let _: Empty = try await Local.get("enable", ["identity": identity]) } }
    func restore(_ identity: String, from folder: String?) async -> Bool {
        await step { let _: Count = try await Local.get("restore", folder.map { ["identity": identity, "box": $0] } ?? ["identity": identity]) }
    }
    func loadAgents() async { if let r: AgentReply = try? await Local.get("agents") { take(r) } }
    private func take(_ r: AgentReply) { agents = r.agents; expired = r.expired; before = r.before }
    func setAgent(_ id: String, _ on: Bool) async { _ = await step { let r: AgentReply = try await Local.get("agent", ["id": id, "on": on]); take(r) } }
    func grant(_ id: String, _ on: Bool, path: String? = nil) async { if await step({ let r: AgentReply = try await Local.get("grant", path.map { ["path": $0, "on": on] } ?? ["id": id, "on": on]); take(r) }) { toast = on ? L("已允许") : L("已关闭"); await reload(); if let c = card?.id { await open(c) } } }
    /// 更新后失效的，输一次密码全部重新打开。
    func regrant() async { if await step({ take(try await Local.get("regrant")) }) { toast = L("已允许"); await reload(); if let c = card?.id { await open(c) } } }
    /// 给没有列出的 Agent：先装好命令入口，再把说明放进剪贴板，由用户贴到它的规则里。
    func copyRule() async -> Bool {
        await step {
            let p: CommandPath = try await Local.get("command"), r: AgentReply = try await Local.get("agents")
            Store.copyPlain(r.text.replacingOccurrences(of: "~/.local/bin/key", with: p.path))
        }
    }
    func step(_ work: () async throws -> Void) async -> Bool {
        var ok = false
        await attempt { try await work(); ok = true }
        return ok
    }
}
