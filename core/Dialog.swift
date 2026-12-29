// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 请求窗口：Agent 要用密钥、请你填密钥、给你看密钥时弹出来的那一个。类型图标和字段名也在这里，桌面软件共用。
import AppKit
import SwiftUI

// MARK: 共用的样子
struct Kind { let icon: String; let color: Color }
let kinds: [String: Kind] = [
    "服务器": Kind(icon: "server.rack", color: .blue), "机器配置": Kind(icon: "desktopcomputer", color: .gray),
    "环境配置": Kind(icon: "slider.horizontal.3", color: .orange), "数据库": Kind(icon: "cylinder.split.1x2.fill", color: .purple),
    "云账号": Kind(icon: "cloud.fill", color: .cyan), "Webhook": Kind(icon: "bell.fill", color: .pink), "网页账号": Kind(icon: "globe", color: .green)]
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
/// 小标签。正式环境用橙色，提醒看清楚再动。
struct Tag: View {
    let text: String; var color = Color.secondary
    static func env(_ e: String) -> Tag { Tag(text: D(e), color: ["生产", "production", "prod"].contains(e.lowercased()) ? .orange : .secondary) }
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2.5).background(color.opacity(0.14), in: Capsule())
    }
}
/// 常见字段给人看的名字；AI 和命令行仍用原名。
func label(_ k: String) -> String {
    let known = ["host": "地址", "port": L("端口"), "user": L("用户名"), "PASSWORD": "密码", "SSH_PASSWORD": L("登录密码"), "DB_PASSWORD": L("数据库密码"),
                 "SSH_PRIVATE_KEY": L("私钥"), "WEBHOOK_URL": L("Webhook 地址")]
    if let v = known[k] { return D(v) }
    if k.hasSuffix("ACCESS_KEY_ID") { return "AccessKey ID" }
    if k.hasSuffix("ACCESS_KEY_SECRET") { return "AccessKey Secret" }
    return D(k)
}
/// 看不见的字符换成编号写出来，免得命令看着是一回事、执行是另一回事。
func visible(_ s: String) -> String {
    var out = String.UnicodeScalarView()
    for u in s.unicodeScalars {
        switch u.properties.generalCategory {
        case .control where u != "\n" && u != "\t", .format, .lineSeparator, .paragraphSeparator: out.append(contentsOf: "⟨U+\(String(u.value, radix: 16, uppercase: true))⟩".unicodeScalars)
        default: out.append(u)
        }
    }
    return String(out)
}
/// 密码和命令要一字不差：关掉智能引号、破折号、文字替换和拼写更正。只管本程序，不动用户的系统设置。
enum Typing {
    private static var on = false
    static func exact() {
        guard !on else { return }; on = true
        var d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        for k in ["Quote", "Dash", "Period"] { d["NSAutomatic\(k)SubstitutionEnabled"] = false }
        for k in ["SpellingCorrection", "Capitalization", "TextCompletion", "InlinePrediction"] { d["NSAutomatic\(k)Enabled"] = false }
        UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
        for n in [NSText.didBeginEditingNotification, NSControl.textDidBeginEditingNotification] {   // 文字替换没有开关，开始输入时逐个关
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { m in
                guard let t = m.object as? NSTextView ?? m.userInfo?["NSFieldEditor"] as? NSTextView else { return }
                t.isAutomaticTextReplacementEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false
                t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false
            }
        }
    }
}

// MARK: 一次请求
enum Reply { case yes, forever, no, nobody }
struct Request {
    struct Item { let name, type, sub: String; var env = ""; var must = false }
    struct Input { let name: String; var title = ""; var file = false, replace = false }
    var title: String
    var verified = false          // 数字签名对得上，确实是这个 Agent
    var icon: NSImage?            // 谁在请求；没有就用 AI KeyBox 自己的
    var text = ""
    var cards: [Item] = []
    var pairs: [[String]] = []    // 新旧对照
    var caption = "", command = ""
    var inputs: [Input] = []      // 要用户填的
    var shown: [[String]] = []    // 给用户看的密钥：名字、内容
    var note = ""
    var yes = "", no = L("拒绝"), always = "", alwaysNote = ""
    var careful = false           // 多半该拒绝的：放行不做成醒目的按钮
    var limit = 300.0             // 几秒没人点就关掉
    /// 窗口上写给用户看的话，不含密钥内容。测试拿它核对。
    var said: String {
        var out = [title, text]
        for c in cards { out += [c.name, c.sub, c.env, c.must ? L("每次必问") : ""] }
        for p in pairs { out += p }
        out += [caption, command]
        for i in inputs { out += [i.name, i.replace ? L("会覆盖原来的") : ""] }
        for s in shown { out.append(s[0]) }
        out += [note, yes, no, always, alwaysNote]
        return out.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor final class Session: NSObject, ObservableObject {
    static var board = NSPasteboard.general   // 自检时换成独立的，不动用户的
    let ask: Request
    @Published var values: [String: String] = [:]
    @Published var left: Int
    @Published var copied: String?
    var focused: String?, reply: Reply?
    var close: () -> Void = {}, copy: (String) -> Void = { _ in }
    private let born = Date()
    init(_ r: Request) { ask = r; left = Int(r.limit) }
    func filled(_ n: String) -> Bool { !(values[n] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var ready: Bool { ask.inputs.allSatisfy { filled($0.name) } }
    /// 刚弹出来的半秒里不接受放行：用户可能正要点别处，窗口突然挡在了鼠标下面。
    func finish(_ r: Reply) {
        guard reply == nil else { return }
        if r == .yes || r == .forever { guard ready, Date().timeIntervalSince(born) > 0.5 else { return } }
        reply = r; close()
    }
    func tick() { left = max(0, Int((ask.limit - Date().timeIntervalSince(born)).rounded(.up))); if left == 0 { finish(.nobody) } }
    @objc var worksWhenModal: Bool { true }   // 没有它，窗口开着时菜单里的「粘贴」是灰的，⌘V 没反应
    /// 单行的密码框会丢掉换行，多行内容（私钥、JSON）要整段放进去。
    @objc func paste(_ x: Any?) {
        if let f = focused, let t = Session.board.string(forType: .string), t.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n") { values[f] = t }
        else { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: x) }
    }
    func choose(_ name: String) {
        let p = NSOpenPanel(); p.showsHiddenFiles = true; p.canChooseDirectories = false
        if p.runModal() == .OK, let u = p.url, let t = try? String(contentsOf: u, encoding: .utf8) { values[name] = t }
        if reply != nil { close() }   // 选文件的时候时间到了
    }
}

// MARK: 界面
struct RequestView: View {
    @ObservedObject var s: Session
    @FocusState var focus: String?
    @State var open: Set<String> = []
    var ask: Request { s.ask }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 18) {
            head
            if !ask.cards.isEmpty { list(ask.cards, 232, card) }
            if !ask.pairs.isEmpty { list(ask.pairs, 232, pair) }
            if !ask.command.isEmpty { command }
            if !ask.inputs.isEmpty { inputs }
            if !ask.shown.isEmpty { list(ask.shown, 330, secret) }
            foot
        }
        .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 20).frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .onChange(of: focus) { _, f in s.focused = f }
        .onAppear { focus = ask.inputs.first { !$0.file }?.name }
    }
    /// 几行放在一个圆角框里，中间一条细线。
    func list<T, V: View>(_ all: [T], _ most: CGFloat, @ViewBuilder _ row: @escaping (T) -> V) -> some View {
        hug(most) {
            VStack(spacing: 0) {
                ForEach(all.indices, id: \.self) { i in
                    if i > 0 { Divider().padding(.leading, 14) }
                    row(all[i])
                }
            }.frame(maxWidth: .infinity)
        }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    var inputs: some View { hug(330) { VStack(spacing: 14) { ForEach(ask.inputs, id: \.name) { input($0) } } } }
    /// 内容多高就多高，太高了才滚动。
    func hug<V: View>(_ most: CGFloat, @ViewBuilder _ v: () -> V) -> some View {
        let x = v(); return ViewThatFits(in: .vertical) { x; ScrollView { x }.scrollIndicatorsFlash(onAppear: true) }.frame(maxHeight: most).fixedSize(horizontal: false, vertical: true)
    }

    var head: some View {
        let me = Dialog.icon
        return VStack(spacing: 12) {
            Image(nsImage: ask.icon ?? me).resizable().frame(width: 60, height: 60)
                .overlay(alignment: .bottomTrailing) { if ask.icon != nil { Image(nsImage: me).resizable().frame(width: 28, height: 28).offset(x: 9, y: 6) } }
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text(ask.title).font(.title3.bold()).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if ask.verified { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue).help(L("已核对数字签名")).accessibilityLabel(L("已核对数字签名")) }
                }
                if !ask.text.isEmpty { Text(ask.text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
    func card(_ c: Request.Item) -> some View {
        HStack(spacing: 12) {
            Tile(type: c.type, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.body.weight(.semibold)).lineLimit(2)
                if !c.sub.isEmpty { Text(c.sub).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled) }
            }
            Spacer(minLength: 4)
            if c.must { Tag(text: L("每次必问"), color: .orange) }
            if !c.env.isEmpty { Tag.env(c.env) }
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
    func pair(_ p: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(p[0]).foregroundStyle(.secondary); Spacer(minLength: 0)
            Text(p[1]).font(.callout.monospaced()).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
    static let most = 20000
    /// 大概要占几行。框里放不下时，明说下面还有，免得只看了开头就放行。
    static func rows(_ s: String) -> Int { s.components(separatedBy: "\n").reduce(0) { $0 + max(1, ($1.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2e80 ? 2 : 1) } + 47) / 48) } }
    var command: some View {
        let n = ask.command.count
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(ask.caption); Spacer()
                if Self.rows(ask.command) > 7 { Text(n > Self.most ? L("共 \(n) 字，只显示前 \(Self.most) 字") : L("共 \(n) 字，往下滚动看完")).foregroundStyle(.orange) }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            hug(150) {
                Text(visible(String(ask.command.prefix(Self.most)))).font(.system(size: 12.5, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
            }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
    func input(_ f: Request.Input) -> some View {
        let v = Binding(get: { s.values[f.name] ?? "" }, set: { s.values[f.name] = $0 }), t = v.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines), title = f.title.isEmpty ? label(f.name) : f.title
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).fontWeight(.medium).lineLimit(1).fixedSize()
                if title != f.name, f.title.isEmpty { Text(f.name).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                Spacer(minLength: 0)
                if f.replace { Text(L("会覆盖原来的")).font(.callout).foregroundStyle(.orange).lineLimit(1).fixedSize() }
            }.padding(.horizontal, 4)
            HStack(spacing: 10) {
                if t.contains("\n") {   // 多行的不显示内容，只说收到了多少
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(L("已放入 \(t.components(separatedBy: "\n").count) 行")); Spacer()
                    Button { v.wrappedValue = ""; focus = f.name } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel(L("清除"))
                } else {
                    Group {
                        if open.contains(f.name) { TextField("", text: v, prompt: Text(hint(f))) } else { SecureField("", text: v, prompt: Text(hint(f))) }
                    }.textFieldStyle(.plain).labelsHidden().font(t.isEmpty ? .body : .body.monospaced()).focused($focus, equals: f.name).accessibilityLabel(title)
                    if s.filled(f.name) {
                        Button { open.formSymmetricDifference([f.name]); focus = f.name } label: { Image(systemName: open.contains(f.name) ? "eye.slash" : "eye").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).accessibilityLabel(open.contains(f.name) ? L("隐藏") : L("看一下"))
                    } else if f.file { Button(L("选取文件…")) { s.choose(f.name) }.buttonStyle(.borderless).foregroundStyle(.tint) }
                }
            }
            .padding(.horizontal, 14).frame(height: 42).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.tint, lineWidth: focus == f.name ? 1.5 : 0))
        }
    }
    func hint(_ f: Request.Input) -> String { f.file ? L("粘贴，或选取文件") : L("粘贴或输入") }
    func secret(_ v: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if !v[0].isEmpty { Text(label(v[0])).font(.callout).foregroundStyle(.secondary) }
                Text(v[1]).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { s.copy(v[1]); s.copied = v[0] } label: { Image(systemName: s.copied == v[0] ? "checkmark" : "doc.on.doc").frame(width: 18) }
                .buttonStyle(.borderless).help(L("拷贝")).accessibilityLabel(L("拷贝\(label(v[0]))"))
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
    var foot: some View {
        VStack(spacing: 12) {
            if !ask.note.isEmpty { Label(ask.note, systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary).labelStyle(.titleAndIcon).multilineTextAlignment(.center) }
            HStack(spacing: 10) {
                if !ask.no.isEmpty { big(ask.no, strong: ask.careful || ask.yes.isEmpty) { s.finish(.no) }.keyboardShortcut(.cancelAction) }
                if !ask.yes.isEmpty {   // 放行没有回车键：正在打字时弹出来，不能一个回车就放行
                    big(ask.yes, strong: !ask.careful) { s.finish(.yes) }.disabled(!s.ready)
                        .keyboardShortcut(ask.inputs.isEmpty && ask.shown.isEmpty ? KeyboardShortcut(.return, modifiers: .command) : .defaultAction)
                }
            }
            if !ask.always.isEmpty {
                VStack(spacing: 3) {
                    Button(ask.always) { s.finish(.forever) }.buttonStyle(.borderless).foregroundStyle(.tint).fontWeight(.medium)
                    Text(ask.alwaysNote).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(.top, 2)
            }
            if s.left <= 60 { Text(ask.shown.isEmpty ? L("\(s.left) 秒后自动取消") : L("\(s.left) 秒后关闭")).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder func big(_ t: String, strong: Bool, _ go: @escaping () -> Void) -> some View {
        let x = Button(action: go) { Text(t).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity) }.controlSize(.extraLarge)
        if strong { x.buttonStyle(.borderedProminent) } else { x.buttonStyle(.bordered) }
    }
}

// MARK: 弹出来
enum Dialog {
    /// 软件自己的图标。命令在 Contents/Helpers 里，图标在旁边的 Resources。
    static let icon: NSImage = {
        let me = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
        return NSImage(contentsOf: me.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/icon.icns")) ?? NSApplication.shared.applicationIconImage
    }()
    final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

    /// 浮在最前面等用户点，不抢走正在用的软件。窗口在本进程里：命令被中断，窗口跟着消失，不会留下一个点了没用的。
    @MainActor static func run(_ r: Request, copy: @escaping (String) -> Void = { _ in }, test: ((Session, NSPanel) -> Void)? = nil) throws -> (reply: Reply, values: [String: String]) {
        guard CGSessionCopyCurrentDictionary() != nil else { throw Oops(text: L("这里没有桌面，弹不出窗口。请到这台 Mac 的屏幕前操作。")) }
        let app = NSApplication.shared, s = Session(r)
        app.setActivationPolicy(.accessory); Typing.exact()
        let edit = NSMenu(), top = NSMenuItem(), menu = NSMenu()   // 没有菜单，⌘V 这些快捷键就不起作用
        for (a, k) in [(#selector(NSText.cut(_:)), "x"), (#selector(NSText.copy(_:)), "c"), (#selector(NSText.selectAll(_:)), "a"), (Selector(("undo:")), "z")] { edit.addItem(withTitle: "", action: a, keyEquivalent: k) }
        edit.addItem(withTitle: "", action: #selector(Session.paste(_:)), keyEquivalent: "v").target = s
        top.submenu = edit; menu.addItem(top); app.mainMenu = menu

        let host = NSHostingController(rootView: RequestView(s: s)); host.sizingOptions = [.preferredContentSize]
        let p = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentViewController = host; p.title = "AI KeyBox"; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .modalPanel; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.isMovableByWindowBackground = true; p.hidesOnDeactivate = false
        p.animationBehavior = .none   // 有淡出动画的话，关掉后本进程不再刷新画面，会留下一个半透明的影子
        if !r.shown.isEmpty { p.sharingType = .none }
        host.view.layoutSubtreeIfNeeded(); p.setContentSize(host.view.fittingSize)
        let area = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrameTopLeftPoint(NSPoint(x: area.midX - p.frame.width / 2, y: min(area.maxY - 20, area.midY + p.frame.height / 2 + area.height * 0.08)))
        s.close = { app.stopModal() }; s.copy = copy
        let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { s.tick() } }; RunLoop.main.add(t, forMode: .common)
        p.makeKeyAndOrderFront(nil); test?(s, p)
        app.runModal(for: p)
        t.invalidate(); p.orderOut(nil); app.mainMenu = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))   // 让窗口真的消失，再去做后面的事
        let out = (s.reply ?? .nobody, s.values); s.values = [:]
        return out
    }
}
