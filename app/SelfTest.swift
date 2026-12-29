// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 只编进自检版：用假数据走一遍功能，再把各个界面存成图片。
import SwiftUI
import AppKit
import LocalAuthentication

final class SelfTest: NSObject, NSApplicationDelegate {
    var bad = 0
    func check(_ ok: Bool, _ what: String) { print(ok ? "通过" : "失败", what); if !ok { bad += 1 } }

    func applicationDidFinishLaunching(_ n: Notification) {
        setvbuf(stdout, nil, _IONBF, 0)
        guard let dir = ProcessInfo.processInfo.environment["KNOKEY_SNAP"], Local.env["KNOKEY_BOX"] != nil, Local.env["KNOKEY_KEYS"] != nil, Local.env["KNOKEY_FAKE"] != nil else {
            print("自检版只能配假数据运行"); exit(1)
        }
        NSApp.setActivationPolicy(.accessory); Typing.exact()
        for w in NSApp.windows { w.setFrameOrigin(NSPoint(x: -20000, y: 0)) }
        Task { @MainActor in
            await first(); await features()
            await pictures(dir)
            print(bad == 0 ? "全部通过" : "有 \(bad) 项失败"); exit(bad == 0 ? 0 : 1)
        }
    }

    func allow(_ yes: Bool) { try! (yes ? "yes" : "no").write(toFile: Local.env["KNOKEY_FAKE"]! + "/allow", atomically: true, encoding: .utf8) }

    /// 一台没设置过的 Mac：设置、连接 Agent、恢复，再放进示例卡片。
    @MainActor func first() async {
        let s = Store.shared; allow(true)
        await s.reload()
        check(s.setup && !s.ready && !s.other, "第一次打开，进入设置")
        let id = Age.newRecovery()
        let bad = await s.enable("乱写的")
        check(!bad && s.message != nil, "恢复钥匙不对就不启用"); s.message = nil
        let ok = await s.enable(id)
        await s.reload()
        check(ok && s.ready && s.setup, "启用后，还停在设置里等用户点完成")
        let files = FileManager.default.enumerator(atPath: Local.keys)!.allObjects.compactMap { try? String(contentsOfFile: "\(Local.keys)/\($0)", encoding: .utf8) }
        check(files.count >= 2 && !files.joined().contains(id), "恢复钥匙没有存在这台电脑上")
        await s.loadAgents()
        check(s.agents.map(\.id) == ["claude", "codex"] && s.agents.map(\.found) == [true, false], "认出装了哪些 Agent")
        let md = Local.env["KNOKEY_HOME"]! + "/.claude/CLAUDE.md", read = { (try? String(contentsOfFile: md, encoding: .utf8)) ?? "" }
        await s.setAgent("claude", true)
        check(s.agents[0].on && read().hasPrefix("# 原来的规矩\n") && read().contains("key find"), "连接 Claude Code，原来的内容还在")
        await s.setAgent("claude", false)
        check(!s.agents[0].on && read() == "# 原来的规矩\n", "断开后一字不差地还原")

        // 真正的「问我」钥匙：没有本人确认就用不了
        let real = try! Age.newLocal(confirm: true), quiet = LAContext(); quiet.interactionNotAllowed = true
        let pub = String(real[real.range(of: #"age1se1[a-z0-9]+"#, options: .regularExpression)!])
        let sealed = try! Age.seal(["A": "b"], to: [pub])
        var opened = true
        do { _ = try Age.open(sealed, with: [.enclave(try Age.local(real, quiet))]) } catch { opened = false }
        check(!opened, "「每次问我」的钥匙，没有本人确认就解不开")

        let host = "db-example-very-long-hostname.internal.example.com"
        for (cid, kind, name, own, vals, body) in (english ? [
            ("demo-server", "服务器", "Example web server", "公司", ["host": "192.0.2.10", "user": "root"], "Runs the example site and its database.\n\n- Back up before changing config\n- A restart drops connections for about 10 seconds"),
            ("demo-db", "数据库", "Example orders database", "公司", ["host": host], "Read-only account for reports."),
            ("demo-cloud", "云账号", "Example cloud account", "个人", [:], "Used for DNS."),
            ("demo-web", "网页账号", "Example billing site", "个人", [:], "Export the bill once a month.")] : [
            ("demo-server", "服务器", "示例生产服务器", "公司", ["host": "192.0.2.10", "user": "root"], "跑示例网站和数据库。\n\n- 改配置前先备份\n- 重启服务会断线约 10 秒"),
            ("demo-db", "数据库", "示例业务数据库", "公司", ["host": host], "只读账号，查报表用。"),
            ("demo-cloud", "云账号", "示例云账号", "个人", [:], "域名解析用。"),
            ("demo-web", "网页账号", "示例网页账号", "个人", [:], "每月导一次账单。")]) as [(String, String, String, String, [String: String], String)] {
            await s.change("new", ["id": cid, "type": kind, "name": name])
            guard let c = s.card else { return check(false, "建示例卡片") }
            let f = c.fields.map { [$0[0], $0[0] == "归属" ? own : $0[0] == "环境" ? L("生产") : vals[$0[0]] ?? $0[1]] }
            _ = try? await Local.api("save", ["id": cid, "rev": c.rev, "body": body, "fields": f])
        }
        await s.change("set", ["id": "demo-server", "values": ["SSH_PASSWORD": "dummy-ssh-1"]])
        await s.change("set", ["id": "demo-db", "values": ["DB_PASSWORD": "dummy-db-2"]])
        await s.change("set", ["id": "demo-cloud", "values": ["ACCESS_KEY_ID": "dummy-id-3", "ACCESS_KEY_SECRET": "dummy-secret-4"]])
        await s.change("level", ["id": "demo-cloud", "level": "自动"])
        let web = part(Local.box, "卡片") + "/demo-web.md", t = try! String(contentsOfFile: web, encoding: .utf8)
        try! t.replacingOccurrences(of: "\n---\n\n", with: "\nWEB_PASSWORD: secret\n---\n\n").write(toFile: web, atomically: true, encoding: .utf8)
        check(s.message == nil, "建好示例卡片")
        let made = (try? String(contentsOfFile: part(Local.box, "卡片") + "/demo-server.md", encoding: .utf8)) ?? ""
        let want = english ? ["type: server", "env: Production", "owner: company", "permission: ask"] : ["类型: 服务器", "环境: 生产", "归属: 公司", "权限: 问我"]
        check(want.allSatisfy { made.contains("\n" + $0 + "\n") }, "卡片按当前语言写")

        // 换电脑：钥匙没了，只剩数据
        let away = Local.keys + "-old"
        try! FileManager.default.moveItem(atPath: Local.keys, toPath: away)
        await s.reload(); check(s.other && !s.ready && s.setup, "认出从别的 Mac 拷来的数据")
        let no = await s.restore(Age.newRecovery(), from: nil); check(!no && s.message != nil, "别人的恢复钥匙恢复不了"); s.message = nil
        let yes = await s.restore(id, from: nil); await s.reload()
        check(yes && s.ready && !s.other, "用恢复钥匙在新电脑上启用")
        await s.open("demo-cloud"); s.setup = false; s.toast = nil
    }

    @MainActor func features() async {
        let s = Store.shared
        Store.board = NSPasteboard.withUniqueName(); Store.clearAfter = 1
        let cardFile = part(Local.box, "卡片") + "/demo-server.md"
        func pass() { Local.authenticate = { LAContext() } }
        func deny() { Local.authenticate = { throw Oops(text: L("已取消")) } }
        deny(); await s.reload()
        check(s.cards.count == 4 && s.ready, "读出 4 张卡片")
        check(s.cards.first { $0.id == "demo-web" }?.缺密钥 == ["WEB_PASSWORD"], "认出没填的密钥")

        await s.open("demo-server")
        s.drafts["demo-server"]?.body += (english ? "\n- New line" : "\n- 新加一行"); s.drafts["demo-server"]?.dirty = true
        let w1 = await s.save("demo-server")
        check(w1 == nil && s.card?.body.hasSuffix(english ? "New line" : "新加一行") == true && s.drafts["demo-server"]?.dirty == false, "改说明并保存")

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
        let no1 = await s.tried("new", ["id": "demo-db", "type": "数据库", "name": "重复"]), no2 = await s.tried("set", ["id": "demo-server", "values": ["bad name": "x"]])
        check(no1 != nil && no2 != nil && s.message == nil, "编号重复、名称不对，原因留在小窗口里，不关窗口"); await s.open("demo-web")
        check(s.cards.filter(\.可连接).map(\.id).sorted() == ["demo-db", "demo-server"], "列表知道哪些能直接连接")
        await exact()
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
        allow(false)
        await s.change("level", ["id": "demo-cloud", "level": "自动"])
        check(s.card?.权限 == "问我" && s.message != nil, "没确认就不放宽成自动"); s.message = nil
        allow(true)

        allow(false); await s.grant("claude", true)
        check(s.message != nil && s.agents[0].granted == false, "没输登录密码，授权不生效"); s.message = nil
        allow(true); await s.grant("claude", true)
        check(s.message == nil && s.agents.map(\.granted) == [true, false] && s.cards.first { $0.id == "demo-server" }?.权限 == "问我", "只授权给 Claude，卡片权限不变")
        await s.grant("claude", false); check(s.agents[0].granted == false && s.message == nil, "随时可以关掉")
        // 软件更新后，钥匙串里那份读不到了
        await s.grant("claude", true); allow(false)
        let root = URL(fileURLWithPath: Local.env["KNOKEY_FAKE"]!).deletingLastPathComponent().path, fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where f.hasPrefix("chain-") { try! fm.removeItem(atPath: root + "/" + f) }
        await s.reload(); check(s.expired && s.before == ["Claude Code"] && !s.agents[0].granted, "授权失效会显示出来，也记得原来给了谁")
        await s.regrant(); check(s.expired && s.message != nil, "没输登录密码，不会重新打开"); s.message = nil
        allow(true); await s.regrant(); check(!s.expired && s.agents[0].granted && s.message == nil, "输一次密码就重新打开")
        await s.grant("claude", false); check(!s.expired, "关掉以后不算失效")
        let tool = root + "/tool"; try! "1".write(toFile: tool, atomically: true, encoding: .utf8); let was = Local.stamp(tool)
        try! "1".write(toFile: tool, atomically: true, encoding: .utf8); check(Local.stamp(tool) != was && Local.stamp(Local.program) == Local.started, "软件被换成新版能看出来")
        Local.authenticate = { throw Oops(text: L("已取消")) }

        await s.open("demo-server"); let srv = s.card!
        check(srv.canConnect && srv.line == "root@192.0.2.10" && s.command(srv) == "~/.local/bin/key connect demo-server", "服务器给连接命令")
        await s.copyCommand(srv.id, connect: srv.canConnect); check(Store.board.string(forType: .string) == "~/.local/bin/key connect demo-server" && fm.fileExists(atPath: Local.env["KNOKEY_HOME"]! + "/.local/bin/key"), "拷贝的命令能直接用")
        let sh = try! Store.script("a'b", folder: root), text0 = try! String(contentsOf: sh, encoding: .utf8)
        check(text0.contains(#"connect 'a'\''b'"#) && fm.isExecutableFile(atPath: sh.path), "打开终端的脚本不会被特殊字符带偏"); try? fm.removeItem(at: sh)
        await s.open("demo-cloud"); check(!s.card!.canConnect && s.command(s.card!) == "~/.local/bin/key run demo-cloud -- ", "云账号给执行命令")

        // 备份：拷贝一份，和推送到 Git
        let copyTo = try? Backup.copy(Local.box, to: URL(fileURLWithPath: root))
        check(copyTo.map { fm.fileExists(atPath: part($0.path, "密文") + "/providers.toml") && !fm.fileExists(atPath: part($0.path, "使用记录.log")) } == true, "拷贝一份备份，不带使用记录")
        let none = await Backup.state(Local.box); check(none == nil, "不是 Git 仓库就不提 Git")
        do {
            let far = root + "/far.git"; try fm.createDirectory(atPath: far, withIntermediateDirectories: true); _ = try await Backup.git(far, ["init", "-q", "--bare", "-b", "main"])
            for a in [["init", "-q", "-b", "main"], ["config", "user.name", "t"], ["config", "user.email", "t@example.com"], ["config", "commit.gpgsign", "false"], ["remote", "add", "origin", far], ["config", "push.autoSetupRemote", "true"]] { _ = try await Backup.git(Local.box, a) }
            try "x".write(toFile: Local.box + "/别的文件", atomically: true, encoding: .utf8)
            let a = await Backup.state(Local.box); try await Backup.push(Local.box); let b = await Backup.state(Local.box)
            let files = try await Backup.git(far, ["ls-tree", "-r", "--name-only", "main"])
            check((a?.pending ?? 0) > 5 && b?.pending == 0 && b?.last != nil && files.contains(english ? "secrets/providers.toml" : "密文/providers.toml") && !files.contains("别的文件") && !files.contains("使用记录") && !files.contains("usage.log"), "推送备份，只带卡片和密文")
            try fm.moveItem(atPath: far, toPath: far + "-x"); try "\n".write(toFile: part(Local.box, "卡片") + "/.t", atomically: true, encoding: .utf8)
            var failed = false; do { try await Backup.push(Local.box) } catch { failed = true }
            let c = await Backup.state(Local.box); check(failed && (c?.pending ?? 0) > 0, "推送失败会报错，仍算没备份")
            try fm.removeItem(atPath: part(Local.box, "卡片") + "/.t"); try fm.removeItem(atPath: Local.box + "/别的文件"); try fm.removeItem(atPath: Local.box + "/.git")
        } catch { check(false, "备份测试出错：\(error)") }

        s.handle(URL(string: "knokey://card/没有这张")!); let none1 = s.goTo; s.handle(URL(string: "knokey://card/demo-db")!)
        check(none1 == nil && s.goTo == "demo-db", "从外面打开指定卡片"); s.goTo = nil
        check(Bundle.main.preferredLocalizations.first == (english ? "en" : "zh-Hans"), "系统菜单和按钮也是当前语言")
        try? s.saveLanguage("en"); let kept = try? String(contentsOfFile: Lang.file, encoding: .utf8), menus = Prefs.all.persistentDomain(forName: Prefs.name)?["AppleLanguages"] as? [String]
        try? s.saveLanguage(""); check(kept == "en" && menus == ["en"] && Prefs.all.persistentDomain(forName: Prefs.name)?["AppleLanguages"] == nil && (try? String(contentsOfFile: Lang.file, encoding: .utf8)) == "", "选的语言会记下来，也能改回跟随系统")
        s.setUnlockFor(900); check(Store.unlockFor == 900, "可以改明文显示时长"); s.setUnlockFor(3600)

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
        let log = (try? String(contentsOfFile: part(Local.box, "使用记录.log"), encoding: .utf8)) ?? ""
        check(log.contains(english ? "user-unlock" : "本人解锁") && !log.contains("dummy"), "使用记录有解锁，没有原文")
        await s.change("level", ["id": "demo-cloud", "level": "自动"])
        await s.change("new", ["id": "demo-hook", "type": "Webhook", "name": english ? "Example alerts" : "示例通知"])
        await s.change("set", ["id": "demo-hook", "values": Dictionary(uniqueKeysWithValues: s.card!.secrets.map { ($0.name, "dummy-8") })])
        await s.change("level", ["id": "demo-hook", "level": "禁止"])
        check(s.message == nil && s.cards.count == 5, "新建卡片并设成禁止")
        s.toast = nil
    }

    /// 手打的密码要一字不差：引号、破折号、文字替换、拼写更正都不能动它。
    @MainActor func exact() async {
        struct V: View { @State var a = ""; @State var b = ""; var body: some View { VStack { TextEditor(text: $a); TextField("", text: $b) }.frame(width: 300, height: 120) } }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let w = Dialog.Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.contentViewController = NSHostingController(rootView: V()); w.setFrameOrigin(NSPoint(x: -20000, y: 0)); w.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(0.4))
        let views = all(w.contentView!), many = views.compactMap { $0 as? NSTextView }.first, one = views.compactMap { $0 as? NSTextField }.first { $0.isEditable }
        w.makeFirstResponder(many); many?.insertText("a", replacementRange: NSRange(location: 0, length: 0)); let x = many
        func clean(_ t: NSTextView?) -> Bool { t.map { !$0.isAutomaticQuoteSubstitutionEnabled && !$0.isAutomaticDashSubstitutionEnabled && !$0.isAutomaticTextReplacementEnabled && !$0.isAutomaticSpellingCorrectionEnabled } ?? false }
        let first = clean(x); w.makeFirstResponder(one); let y = one?.currentEditor() as? NSTextView; y?.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        check(first && clean(y), "输入框不会自动改动密码"); w.orderOut(nil)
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
        // 侧栏在毛玻璃层里，窗口自绘画不出来，单独画好再贴上去
        for list in lists(v) where list.bounds.width < 240 && list.visibleRect.height > 200 {
            var area = list.visibleRect; area.origin.y += 100; area.size.height -= 160   // 上面是搜索，下面是状态栏
            let x = list.bitmapImageRepForCachingDisplay(in: area)!
            list.cacheDisplay(in: area, to: x)
            var to = list.convert(area, to: v); if v.isFlipped { to.origin.y = v.bounds.height - to.maxY }
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
            x.draw(in: to); NSGraphicsContext.restoreGraphicsState()
        }
        // 侧栏的底是透明的，放到深色网页上会透出来，所以垫一层窗口底色
        let whole = NSRect(origin: .zero, size: r.size)
        let solid = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: r.pixelsWide, pixelsHigh: r.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        solid.size = r.size
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: solid)
        w.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); whole.fill() }
        r.draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil); NSGraphicsContext.restoreGraphicsState()
        try? solid.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    @MainActor func lists(_ v: NSView) -> [NSTableView] {
        ((v as? NSTableView).map { [$0] } ?? []) + v.subviews.flatMap { lists($0) }
    }

    @MainActor func pictures(_ dir: String) async {
        let s = Store.shared
        await s.open("demo-server")
        func shot<V: View>(_ name: String, _ size: NSSize?, dark: Bool = false, _ v: V) async {
            let c = NSHostingController(rootView: v.environmentObject(s).environment(\.controlActiveState, .key))   // 按正在使用时的样子画
            c.sceneBridgingOptions = .all
            let w = NSWindow(contentViewController: c)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.title = "AI KeyBox"
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if let size { w.setContentSize(size) }
            w.setFrameOrigin(NSPoint(x: -20000, y: 0)); w.orderBack(nil)
            try? await Task.sleep(for: .seconds(size == nil ? 0.35 : 0.6))
            snap(w, "\(dir)/\(name).png")
            w.orderOut(nil)
        }
        Local.authenticate = { LAContext() }; await s.unlock()
        _ = try? await Local.run(["run", "demo-cloud", "--", "/bin/echo", english ? "sync DNS records" : "同步域名解析"], input: Data()); await s.reload()
        check(s.recent == ["demo-cloud"], "用过的卡片进「最近使用」")
        await shot("状态-没授权", NSSize(width: 220, height: 80), StatusBar())
        allow(true); await s.grant("claude", true); s.toast = nil; await s.open("demo-server"); await shot("状态-已授权", NSSize(width: 220, height: 80), StatusBar())
        await shot("主界面", NSSize(width: 1180, height: 780), MainView(filter: nil, selected: "demo-server"))
        await s.open("demo-cloud"); await shot("云账号", NSSize(width: 1180, height: 780), MainView(filter: nil, selected: "demo-cloud")); s.lock(); Local.authenticate = { throw Oops(text: L("已取消")) }
        await shot("主界面-深色-最小", NSSize(width: 920, height: 580), dark: true, MainView(filter: nil, selected: "demo-cloud"))
        await s.open("demo-server"); s.editing = ["demo-server"]
        await shot("编辑", NSSize(width: 1040, height: 820), MainView(selected: "demo-server"))
        await shot("编辑-深色", NSSize(width: 1040, height: 820), dark: true, MainView(selected: "demo-server"))
        s.editing = []
        await shot("添加密钥", nil, FillView(card: s.card!, fixedName: nil, name: "API_KEY", value: "dummy"))
        await shot("更换密钥-深色", nil, dark: true, FillView(card: s.card!, fixedName: "SSH_PASSWORD", value: "l1\nl2"))
        await shot("添加密钥-出错", nil, FillView(card: s.card!, fixedName: nil, name: "HOST", problem: L("\("HOST") 已经是普通字段，请先删掉那个字段。")))
        await shot("新建卡片", nil, NewCardView(done: { _ in }, name: L("测试服务器") + " 2", id: NewCardView.slug(L("测试服务器") + " 2")))
        await shot("使用记录", nil, LogView(only: nil)); await shot("使用记录-没放行", nil, LogView(only: nil, show: .denied))
        let none = Local.keys + "/box"; try? (Local.box + "-空").write(toFile: none, atomically: true, encoding: .utf8)   // 指到一个空文件夹
        await s.reload(); await shot("空的", NSSize(width: 1180, height: 780), MainView()); try? FileManager.default.removeItem(atPath: none); await s.reload(); s.setup = false; s.message = nil
        await dialogs { n, size, dark, v in await shot(n, size, dark: dark, v) }
        await s.loadAgents(); let win = NSSize(width: 860, height: 600)
        await shot("设置1-欢迎", win, SetupView())
        await shot("设置2-恢复钥匙", win, SetupView(step: .key, identity: "AGE-SECRET-KEY-1" + String(repeating: "EXAMPLE", count: 8) + "XY"))
        await shot("设置3-连接", win, SetupView(step: .agents))
        await shot("设置4-恢复", win, dark: true, SetupView(step: .restore))
        allow(true); await s.grant("claude", true); s.toast = nil
        for p in Page.allCases { s.page = p; await shot("设置页-" + p.rawValue, nil, SettingsView()) }
        let root = URL(fileURLWithPath: Local.env["KNOKEY_FAKE"]!).deletingLastPathComponent().path
        for f in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] where f.hasPrefix("chain-") { try? FileManager.default.removeItem(atPath: root + "/" + f) }
        s.page = .agent; await s.loadAgents(); await shot("设置页-失效", nil, SettingsView()); await shot("设置页-失效-深色", nil, dark: true, SettingsView()); await shot("状态-失效", NSSize(width: 220, height: 80), StatusBar())
        s.updated = true; await shot("状态-有新版", NSSize(width: 220, height: 80), StatusBar()); s.updated = false
        await s.grant("claude", false); await s.loadAgents(); s.toast = nil
        s.goTo = "demo-db"; let jumper = MainView(); await shot("跳转", NSSize(width: 1180, height: 780), jumper); check(s.goTo == nil && s.card?.id == "demo-db", "界面翻到指定卡片")
        await shot("使用记录-深色", nil, dark: true, LogView(only: "demo-web"))
    }

    /// 请求窗口的几种样子。
    @MainActor func dialogs(_ shot: (String, NSSize?, Bool, RequestView) async -> Void) async {
        let claude = asks("Claude Code"), server = Request.Item(name: (english ? "Example web server" : "示例服务器"), type: "服务器", sub: "root@192.0.2.10:22", env: "生产"), cloud = Request.Item(name: (english ? "Example cloud account" : "示例云账号"), type: "云账号", sub: D("云账号"))
        var a = Request(title: L("\(claude)想连接"), verified: true, cards: [server], caption: L("连上后执行"), command: "df -h && systemctl status nginx --no-pager | head -20", note: L("放行后，系统会再要登录密码"), yes: L("放行这一次"))
        a.always = L("以后不再问 \("Claude Code")"); a.alwaysNote = L("只输这一次密码，随时能在设置里关掉")
        var b = Request(title: L("\(asks(D("终端")))想使用密钥"), cards: [cloud, server], caption: L("在这台 Mac 上执行"), command: (1...30).map { "echo \($0)\u{202E}" }.joined(separator: "\n"), yes: L("放行这一次"))
        b.cards[0].must = true; check(visible(b.command).contains("⟨U+202E⟩") && b.said.contains("echo 30") && RequestView.rows(b.command) == 30 && RequestView.rows(a.command) == 2, "请求窗口把看不见的字符写出来，长命令不截断")
        var c = Request(title: L("\(claude)请你填写密钥"), verified: true, text: L("对方说的用途：\(english ? "sync DNS records" : "同步域名解析")"), cards: [cloud], note: L("加密保存在这台 Mac，AI 看不到内容"), yes: L("存储"), no: L("取消"))
        c.inputs = [.init(name: "ACCESS_KEY_ID"), .init(name: "ACCESS_KEY_SECRET", replace: true), .init(name: "SSH_PRIVATE_KEY", file: true)]
        var d = Request(title: L("「\((english ? "Example web server" : "示例服务器"))」的地址和存密码时不一样"), text: L("是你改的才放行，否则密码会发给别人。"), pairs: [[L("原来"), "root@192.0.2.10:22"], [L("现在"), "root@203.0.113.66:22"]], yes: L("是我改的，放行")); d.careful = true
        var e = Request(title: L("\(claude)请你查看密钥"), verified: true, cards: [cloud], note: L("拷贝后 30 秒从剪贴板清除"), no: L("关闭"), limit: 60); e.shown = [["ACCESS_KEY_ID", "dummy-id-3"], ["ACCESS_KEY_SECRET", "dummy-secret-4"]]
        let f = Request(title: L("把「\((english ? "Example cloud account" : "示例云账号"))」改成\(D("自动"))？"), text: L("以后 AI 直接使用，不再问你"), yes: L("改成\(D("自动"))"), no: L("取消"))
        for (n, r, dark) in [("连接", a, false), ("连接-深色", a, true), ("长命令", b, true), ("填写", c, false), ("地址变了", d, false), ("查看", e, false), ("改权限", f, false)] {
            let x = Session(r); if n == "填写" { x.values = ["ACCESS_KEY_ID": "dummy", "SSH_PRIVATE_KEY": "l1\nl2\nl3"] }
            await shot("请求-" + n, nil, dark, RequestView(s: x))
        }
    }
    func asks(_ n: String) -> String { !english && n.last?.isASCII == true ? n + " " : n }
}
