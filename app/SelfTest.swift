// 只编进自检版：用假数据走一遍功能，再把各个界面存成图片。
import SwiftUI
import AppKit
import LocalAuthentication

final class SelfTest: NSObject, NSApplicationDelegate {
    var bad = 0
    func check(_ ok: Bool, _ what: String) { print(ok ? "通过" : "失败", what); if !ok { bad += 1 } }

    func applicationDidFinishLaunching(_ n: Notification) {
        setvbuf(stdout, nil, _IONBF, 0)
        guard let dir = ProcessInfo.processInfo.environment["KNOKEY_SNAP"], ProcessInfo.processInfo.environment["KNOKEY_BOX"] != nil else {
            print("自检版只能配假数据运行"); exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        for w in NSApp.windows { w.setFrameOrigin(NSPoint(x: -20000, y: 0)) }
        Task { @MainActor in
            await features()
            await pictures(dir)
            print(bad == 0 ? "全部通过" : "有 \(bad) 项失败"); exit(bad == 0 ? 0 : 1)
        }
    }

    @MainActor func features() async {
        let s = Store.shared
        Store.board = NSPasteboard.withUniqueName(); Store.clearAfter = 1
        let cardFile = Local.box + "/卡片/demo-server.md"
        func pass() { Local.authenticate = { LAContext() } }
        func deny() { Local.authenticate = { throw Oops(text: "已取消") } }
        deny(); await s.reload()
        check(s.cards.count == 4 && s.ready, "读出 4 张卡片")
        check(s.cards.first { $0.id == "demo-web" }?.缺密钥 == ["WEB_PASSWORD"], "认出没填的密钥")

        await s.open("demo-server")
        s.drafts["demo-server"]?.body += "\n- 新加一行"; s.drafts["demo-server"]?.dirty = true
        let w1 = await s.save("demo-server")
        check(w1 == nil && s.card?.body.hasSuffix("新加一行") == true && s.drafts["demo-server"]?.dirty == false, "改说明并保存")

        s.drafts["demo-server"]?.body += "\n密码：Abc12345!"; s.drafts["demo-server"]?.dirty = true
        let w2 = await s.save("demo-server")
        check(w2 != nil && (try? String(contentsOfFile: cardFile, encoding: .utf8))?.contains("Abc12345") == false, "写明文密码会提醒，且没有保存")
        await s.revert("demo-server")
        check(s.drafts["demo-server"]?.body.contains("Abc12345") == false, "还原")

        await s.change("set", ["id": "demo-web", "values": ["WEB_PASSWORD": "dummy-web-5"]])
        check(s.card?.secrets.first?.stored == true && s.cards.first { $0.id == "demo-web" }?.缺密钥.isEmpty == true, "填写密钥")
        await s.unlock(); await s.copySecret("WEB_PASSWORD")
        check(s.plain.isEmpty && s.vault == nil && s.message == nil && Store.board.string(forType: .string) == nil, "取消解锁，看不到也拷贝不到")
        pass(); await s.copySecret("WEB_PASSWORD")
        check(Store.board.string(forType: .string) == "dummy-web-5" && s.plain == ["WEB_PASSWORD": "dummy-web-5"], "解锁后显示明文，可以拷贝")
        deny()   // 从这里起再要密码就会失败，用来确认只输一次
        try? await Task.sleep(for: .seconds(1.5))
        check(Store.board.string(forType: .string) == nil, "到时间清空剪贴板")
        Store.copy("dummy"); Store.board.clearContents(); Store.board.setString("用户后来复制的", forType: .string)
        try? await Task.sleep(for: .seconds(1.5))
        check(Store.board.string(forType: .string) == "用户后来复制的", "不清掉用户后来复制的内容")
        await s.change("set", ["id": "demo-web", "values": ["WEB_PASSWORD": "dummy-web-6"]])
        check(s.plain["WEB_PASSWORD"] == "dummy-web-6", "更换后直接显示新值")
        await s.change("set", ["id": "demo-web", "values": ["SSH_PRIVATE_KEY": "l1\nl2\n", "BIG": String(repeating: "长", count: 60000)]])
        check(s.plain["SSH_PRIVATE_KEY"] == "l1\nl2\n" && s.plain["BIG"]?.count == 60000 && s.plain.count == 3, "多行和超长内容也对")
        await s.change("forget", ["id": "demo-web", "name": "BIG"])
        await s.open("demo-db")
        check(s.plain == ["DB_PASSWORD": "dummy-db-2"], "换一张卡直接显示，不再要密码")

        await s.open("demo-cloud")
        check(s.plain == ["ACCESS_KEY_ID": "dummy-id-3", "ACCESS_KEY_SECRET": "dummy-secret-4"], "「自动」类也能显示")
        s.lock(); await s.unlock()
        check(s.plain.isEmpty, "锁定后，「自动」类也要重新解锁")
        check(Store.unlockFor == 3600, "解锁有效期是 1 小时")
        pass(); Store.unlockFor = 1.5; await s.unlock(); deny()
        try? await Task.sleep(for: .seconds(0.5)); await s.unlock()
        check(s.plain.count == 2 && s.message == nil, "有效期内不再要密码")
        try? await Task.sleep(for: .seconds(1.5))
        check(s.vault == nil && s.plain.isEmpty, "到时间自动锁上")
        await s.open("demo-db"); check(s.plain.isEmpty, "锁上后换卡片也看不到"); await s.open("demo-cloud")
        Store.unlockFor = 3600
        await s.change("level", ["id": "demo-cloud", "level": "问我"])
        check(s.card?.权限 == "问我" && s.card?.secrets.allSatisfy { $0.level == "ask" } == true, "自动改成问我")
        let deny = URL(fileURLWithPath: Local.box).deletingLastPathComponent().appendingPathComponent("deny")
        try? Data().write(to: deny)
        await s.change("level", ["id": "demo-cloud", "level": "自动"])
        check(s.card?.权限 == "问我" && s.message != nil, "没确认就不放宽成自动"); s.message = nil
        try? FileManager.default.removeItem(at: deny)

        await s.open("demo-server")
        s.drafts["demo-server"]?.body += "\n没保存的修改"; s.drafts["demo-server"]?.dirty = true
        await s.change("set", ["id": "demo-server", "values": ["NEW_TOKEN": "dummy-7"]])
        check(s.drafts["demo-server"]?.body.hasSuffix("没保存的修改") == true, "填密钥不会丢掉没保存的编辑")
        let text = try! String(contentsOfFile: cardFile, encoding: .utf8)
        try! text.replacingOccurrences(of: "192.0.2.10", with: "192.0.2.77").write(toFile: cardFile, atomically: true, encoding: .utf8)
        await s.refreshIfChanged()
        check(s.cards.first { $0.id == "demo-server" }?.地址 == "root@192.0.2.77", "别处改了卡片，自动更新")
        _ = await s.save("demo-server")
        check(s.message != nil && s.drafts["demo-server"]?.dirty == true && (try! String(contentsOfFile: cardFile, encoding: .utf8)).contains("192.0.2.77"), "不覆盖别处的改动，也不丢编辑"); s.message = nil
        await s.revert("demo-server")
        await s.change("forget", ["id": "demo-server", "name": "NEW_TOKEN"])
        check(s.card?.secrets.map(\.name) == ["SSH_PASSWORD"], "删除密钥")
        let log = (try? String(contentsOfFile: Local.box + "/使用记录.log", encoding: .utf8)) ?? ""
        check(log.contains("本人解锁") && !log.contains("dummy"), "使用记录有解锁，没有原文")
        await s.change("level", ["id": "demo-cloud", "level": "自动"])
        await s.change("new", ["id": "demo-hook", "type": "Webhook", "name": "示例通知"])
        await s.change("set", ["id": "demo-hook", "values": Dictionary(uniqueKeysWithValues: s.card!.secrets.map { ($0.name, "dummy-8") })])
        await s.change("level", ["id": "demo-hook", "level": "禁止"])
        check(s.message == nil && s.cards.count == 5, "新建卡片并设成禁止")
        s.toast = nil
    }

    @MainActor func snap(_ w: NSWindow, _ path: String) {
        // 有录屏权限时截真实画面（只截自己的窗口）；没有就让窗口自己画一张，侧栏可能画不出来
        if CGPreflightScreenCaptureAccess() {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", path]
            try? p.run(); p.waitUntilExit()
            if p.terminationStatus == 0, FileManager.default.fileExists(atPath: path) { return }
        }
        print("没有录屏权限，改用窗口自绘")
        guard let v = w.contentView?.superview ?? w.contentView else { return }
        w.displayIfNeeded()
        let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    @MainActor func lists(_ v: NSView) -> [NSTableView] {
        ((v as? NSTableView).map { [$0] } ?? []) + v.subviews.flatMap { lists($0) }
    }

    @MainActor func pictures(_ dir: String) async {
        let s = Store.shared
        await s.open("demo-server")
        func shot<V: View>(_ name: String, _ size: NSSize?, dark: Bool = false, _ v: V) async {
            let c = NSHostingController(rootView: v.environmentObject(s))
            c.sceneBridgingOptions = .all
            let w = NSWindow(contentViewController: c)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if let size { w.setContentSize(size) }
            w.setFrameOrigin(NSPoint(x: -20000, y: 0)); w.orderBack(nil)
            try? await Task.sleep(for: .seconds(1.2))
            snap(w, "\(dir)/\(name).png")
            if name == "主界面" {   // 侧栏在毛玻璃层里，窗口自绘画不出来，要单独画
                for (i, list) in lists(w.contentView!).enumerated() {
                    print("列表 \(i)：\(list.numberOfRows) 行，宽 \(Int(list.bounds.width))")
                    let r = list.bitmapImageRepForCachingDisplay(in: list.bounds)!
                    list.cacheDisplay(in: list.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/列表\(i).png"))
                }
            }
            w.orderOut(nil)
        }
        Local.authenticate = { LAContext() }; await s.unlock()
        await shot("主界面", NSSize(width: 1040, height: 720), MainView(selected: "demo-server"))
        await s.open("demo-cloud"); s.lock(); Local.authenticate = { throw Oops(text: "已取消") }
        await shot("主界面-深色-最小", NSSize(width: 860, height: 500), dark: true, MainView(selected: "demo-cloud"))
        await s.open("demo-server"); s.editing = ["demo-server"]
        await shot("编辑", NSSize(width: 1040, height: 820), MainView(selected: "demo-server"))
        await shot("编辑-深色", NSSize(width: 1040, height: 820), dark: true, MainView(selected: "demo-server"))
        s.editing = []
        await shot("添加密钥", nil, FillView(card: s.card!, fixedName: nil, name: "API_KEY", value: "dummy"))
        await shot("更换密钥-深色", nil, dark: true, FillView(card: s.card!, fixedName: "SSH_PASSWORD", value: "l1\nl2"))
        await shot("新建卡片", nil, NewCardView(done: { _ in }, name: "测试服务器 2", id: NewCardView.slug("测试服务器 2")))
        await shot("使用记录", nil, LogView(only: nil))
        await shot("使用记录-深色", nil, dark: true, LogView(only: "demo-web"))
    }
}
