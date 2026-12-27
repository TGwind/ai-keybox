// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 解锁一次，之后在本软件内直接解开密文。解密本身在 core/Age.swift，私钥始终在安全芯片里。
import Foundation
import LocalAuthentication

struct Vault {
    let ids: [Age.Identity]

    /// 弹一次系统的登录密码窗口；通过后，同一个凭据用于后面所有解密，不再弹窗。
    static func authenticate() async throws -> LAContext {
        let c = LAContext()
        do { try await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("显示密钥")) } catch { throw Oops(text: L("已取消")) }
        return c
    }
    init(folder: String, context: LAContext) throws {
        ids = try ["auto", "ask"].map { .enclave(try Age.local(String(contentsOfFile: "\(folder)/\($0).txt", encoding: .utf8), context)) }
    }
    /// 一份密文里是几个密钥的 JSON。
    func open(_ cipher: String) throws -> [String: String] { try Age.open(cipher, with: ids) }
}
