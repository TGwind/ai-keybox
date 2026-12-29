// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 只编进自检版：真的弹出请求窗口（放在屏幕外面），再像人一样按键。环境变量 KNOKEY_PRESS 里写按什么，看到的情况记到文件里。
import AppKit

@MainActor enum Press {
    static func run(_ r: Request, _ how: String) throws -> (reply: Reply, values: [String: String]) {
        var r = r; if how == "等" { r.limit = 2 }
        Fake.note("confirms", r.said); Session.board = NSPasteboard.withUniqueName()
        let out = try Dialog.run(r, test: { s, p in press(s, p, how.components(separatedBy: " ")) })
        let mine = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? pid_t == getpid() }
        Fake.note("panel", "关掉后消失：\(mine.isEmpty)" + (mine.isEmpty ? "" : " \(mine.map { "\($0[kCGWindowNumber as String] ?? 0) 层\($0[kCGWindowLayer as String] ?? 0) \($0[kCGWindowBounds as String] ?? "") 透明度\($0[kCGWindowAlpha as String] ?? "")" })"))
        return out
    }
    static func press(_ s: Session, _ p: NSPanel, _ how: [String]) {
        let f = p.frame, seen = NSScreen.screens.contains { $0.visibleFrame.contains(f) }
        Fake.note("panel", "整个在屏幕里：\(seen && f.width == 440 && f.height > 200)")
        p.setFrameOrigin(NSPoint(x: -20000, y: 0))
        func later(_ t: Double, _ go: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated(go) } }
        func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) {
            for k in [NSEvent.EventType.keyDown, .keyUp] {
                NSApp.postEvent(NSEvent.keyEvent(with: k, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.windowNumber, context: nil,
                                                 characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!, atStart: false)
            }
        }
        later(0.1) { s.finish(.yes); Fake.note("panel", "刚弹出就点：\(s.reply == nil ? "不算" : "算")") }
        later(0.8) {
            Fake.note("panel", "能打字：\(p.isKeyWindow)"); Fake.note("panel", "在最前：\(p.level.rawValue > NSWindow.Level.floating.rawValue)")
            for (i, x) in how.enumerated() { later(Double(i) * 0.25) {
                switch x {
                case "回车": key("\r", 36)
                case "放行": key("\r", 36, .command)
                case "取消": key("\u{1b}", 53)
                case "打字": for c in "a\"--b" { key(String(c), 0) }
                case "粘贴": Fake.note("panel", "单行也能粘贴：\(NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil) != nil)"); Session.board.clearContents(); Session.board.setString("l1\nl2\n", forType: .string); key("v", 9, .command)
                default: break
                }
            } }
            later(0.6 + Double(how.count) * 0.25) { if s.reply == nil, !how.contains("等") { Fake.note("panel", "还开着"); s.finish(.no) } }
        }
    }
}
