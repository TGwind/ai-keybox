// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// age 标准格式的加密和解密，只用系统自带的 CryptoKit。本机私钥始终在安全芯片里。
// 格式：https://age-encryption.org/v1 ；本机钥匙与 age-plugin-se 相同（piv-p256）。
import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct Oops: LocalizedError { let text: String; var errorDescription: String? { text } }

enum Age {
    enum Identity {
        case enclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
        case recovery(Curve25519.KeyAgreement.PrivateKey)
    }
    static let bad = Oops(text: L("密文损坏，或者不是给这把钥匙的"))

    // MARK: 编码
    static func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "=", with: "") }
    static func unb64(_ s: String) -> Data? {
        let t = s.replacingOccurrences(of: "=", with: "")
        return Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }

    private static let set = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    private static func polymod(_ vals: [UInt32]) -> UInt32 {
        var c: UInt32 = 1
        for v in vals {
            let b = c >> 25
            c = (c & 0x1ffffff) << 5 ^ v
            for (i, g) in [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3].enumerated() where b >> UInt32(i) & 1 == 1 { c ^= UInt32(g) }
        }
        return c
    }
    private static func regroup(_ d: [UInt32], _ a: UInt32, _ b: UInt32, pad: Bool) -> [UInt32] {
        var acc: UInt32 = 0, bits: UInt32 = 0, out: [UInt32] = []
        for v in d {
            acc = (acc << a | v) & 0xFFFFF; bits += a
            while bits >= b { bits -= b; out.append(acc >> bits & ((1 << b) - 1)) }
        }
        if pad && bits > 0 { out.append(acc << (b - bits) & ((1 << b) - 1)) }
        return out
    }
    private static func expand(_ hrp: String) -> [UInt32] { hrp.utf8.map { UInt32($0) >> 5 } + [0] + hrp.utf8.map { UInt32($0) & 31 } }

    static func bech32(_ hrp: String, _ data: Data) -> String {
        let d = regroup(data.map(UInt32.init), 8, 5, pad: true)
        let chk = polymod(expand(hrp) + d + [0, 0, 0, 0, 0, 0]) ^ 1
        let all = d + (0..<6).map { chk >> UInt32(5 * (5 - $0)) & 31 }
        return hrp + "1" + String(decoding: all.map { set[Int($0)] }, as: UTF8.self)
    }
    static func unbech32(_ s: String) -> (hrp: String, data: Data)? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let cut = t.lastIndex(of: "1"), cut != t.startIndex else { return nil }
        let hrp = String(t[..<cut]), d = t[t.index(after: cut)...].utf8.map { c in set.firstIndex(of: c).map(UInt32.init) }
        guard d.count >= 6, !d.contains(nil) else { return nil }
        let v = d.compactMap { $0 }
        guard polymod(expand(hrp) + v) == 1 else { return nil }
        return (hrp, Data(regroup(Array(v.dropLast(6)), 5, 8, pad: false).map(UInt8.init)))
    }

    // MARK: 钥匙
    static func newRecovery() -> String { bech32("age-secret-key-", Curve25519.KeyAgreement.PrivateKey().rawRepresentation).uppercased() }
    static func recovery(_ s: String) -> Curve25519.KeyAgreement.PrivateKey? {
        guard let (hrp, raw) = unbech32(s), hrp == "age-secret-key-" else { return nil }
        return try? .init(rawRepresentation: raw)
    }
    static func publicOf(_ s: String) -> String? { recovery(s).map { bech32("age", $0.publicKey.rawRepresentation) } }

    /// 在安全芯片里新建一把，返回钥匙文件的内容。confirm 为真时，每次使用都要本人确认。
    static func newLocal(confirm: Bool) throws -> String {
        let flags: SecAccessControlCreateFlags = confirm ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage]   // 有指纹用指纹，没有就用登录密码
        guard SecureEnclave.isAvailable, let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw Oops(text: L("这台 Mac 没有可用的安全芯片"))
        }
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: ac)
        return "# created: \(ISO8601DateFormatter().string(from: Date()))\n# access control: \(confirm ? "any biometry or passcode" : "none")\n"
            + "# public key: \(bech32("age1se", k.publicKey.compressedRepresentation))\n\(bech32("age-plugin-se-", k.dataRepresentation).uppercased())\n"
    }
    static func local(_ file: String, _ context: LAContext) throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        guard let line = file.components(separatedBy: "\n").first(where: { $0.hasPrefix("AGE-PLUGIN-SE-1") }), let (_, raw) = unbech32(line) else { throw Oops(text: L("本机钥匙文件不对")) }
        return try .init(dataRepresentation: raw, authenticationContext: context)
    }

    // MARK: 加密
    private static let zero = Data(count: 12)
    private static func seal(_ d: Data, _ k: SymmetricKey, _ nonce: Data) throws -> Data {
        let b = try ChaChaPoly.seal(d, using: k, nonce: .init(data: nonce)); return b.ciphertext + b.tag
    }
    private static func unseal(_ d: Data, _ k: SymmetricKey, _ nonce: Data) throws -> Data {
        guard d.count >= 16 else { throw bad }
        do { return try ChaChaPoly.open(.init(nonce: .init(data: nonce), ciphertext: d.dropLast(16), tag: d.suffix(16)), using: k) } catch { throw bad }
    }
    static func tag(_ pub: Data) -> String { b64(Data(SHA256.hash(data: pub).prefix(4))) }
    private static func derive(_ k: SymmetricKey, salt: Data, _ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: k, salt: salt, info: Data(info.utf8), outputByteCount: 32)
    }
    private static func nonce(_ n: UInt64, last: Bool) -> Data { Data(count: 3) + withUnsafeBytes(of: n.bigEndian) { Data($0) } + Data([last ? 1 : 0]) }
    private static let xInfo = Data("age-encryption.org/v1/X25519".utf8), pInfo = Data("piv-p256".utf8)

    static func encrypt(_ plain: Data, to recipients: [String]) throws -> Data {
        guard !recipients.isEmpty else { throw Oops(text: L("还没有初始化")) }
        let fileKey = SymmetricKey(size: .bits128), raw = fileKey.withUnsafeBytes { Data($0) }
        var head = "age-encryption.org/v1\n"
        for r in recipients {
            guard let (hrp, pub) = unbech32(r) else { throw Oops(text: L("加密用的公钥不对")) }
            let share: Data, wrap: SymmetricKey, name: String
            if hrp == "age" {
                let e = Curve25519.KeyAgreement.PrivateKey(); share = e.publicKey.rawRepresentation
                wrap = try e.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: pub)).hkdfDerivedSymmetricKey(using: SHA256.self, salt: share + pub, sharedInfo: xInfo, outputByteCount: 32)
                name = "X25519"
            } else if hrp == "age1se" {
                let e = P256.KeyAgreement.PrivateKey(); share = e.publicKey.compressedRepresentation
                wrap = try e.sharedSecretFromKeyAgreement(with: .init(compressedRepresentation: pub)).hkdfDerivedSymmetricKey(using: SHA256.self, salt: share + pub, sharedInfo: pInfo, outputByteCount: 32)
                name = "piv-p256 \(tag(pub))"
            } else { throw Oops(text: L("加密用的公钥不对")) }
            head += "-> \(name) \(b64(share))\n\(b64(try seal(raw, wrap, zero)))\n"
        }
        head += "---"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(head.utf8), using: derive(fileKey, salt: Data(), "header"))
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }, k = derive(fileKey, salt: salt, "payload")
        var out = Data((head + " " + b64(Data(mac)) + "\n").utf8) + salt, rest = plain, n: UInt64 = 0
        while true {
            let last = rest.count <= 65536
            out += try seal(Data(rest.prefix(65536)), k, nonce(n, last: last))
            if last { return out }
            rest = Data(rest.dropFirst(65536)); n += 1
        }
    }

    // MARK: 解密
    static func stanzas(_ file: Data) throws -> (list: [(args: [String], body: Data)], macEnd: Int, mac: Data, payload: Data) {
        guard let mark = file.range(of: Data("\n--- ".utf8)), let end = file[mark.upperBound...].firstIndex(of: 10),
              let mac = unb64(String(decoding: file[mark.upperBound..<end], as: UTF8.self)) else { throw bad }
        let lines = String(decoding: file[..<mark.lowerBound], as: UTF8.self).components(separatedBy: "\n")
        guard lines.first == "age-encryption.org/v1" else { throw bad }
        var out: [(args: [String], body: Data)] = [], i = 1
        while i < lines.count {
            guard lines[i].hasPrefix("-> ") else { throw bad }
            let args = lines[i].dropFirst(3).components(separatedBy: " "); i += 1
            var body = ""
            while i < lines.count { body += lines[i]; i += 1; if lines[i - 1].count < 64 { break } }
            guard let b = unb64(body) else { throw bad }
            out.append((args, b))
        }
        return (out, mark.lowerBound + 4, mac, Data(file[(end + 1)...]))
    }

    static func decrypt(_ file: Data, with ids: [Identity]) throws -> Data {
        let file = Data(file), h = try stanzas(file)
        var fileKey: SymmetricKey?
        search: for s in h.list {
            for id in ids {
                switch id {
                case .enclave(let k):
                    let pub = k.publicKey.compressedRepresentation
                    guard s.args.count == 3, s.args[0] == "piv-p256", s.args[1] == tag(pub), let share = unb64(s.args[2]) else { continue }
                    let wrap = try k.sharedSecretFromKeyAgreement(with: .init(compressedRepresentation: share)).hkdfDerivedSymmetricKey(using: SHA256.self, salt: share + pub, sharedInfo: pInfo, outputByteCount: 32)
                    fileKey = SymmetricKey(data: try unseal(s.body, wrap, zero)); break search
                case .recovery(let k):
                    guard s.args.count == 2, s.args[0] == "X25519", let share = unb64(s.args[1]), share.count == 32 else { continue }
                    let wrap = try k.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: share)).hkdfDerivedSymmetricKey(using: SHA256.self, salt: share + k.publicKey.rawRepresentation, sharedInfo: xInfo, outputByteCount: 32)
                    if let raw = try? unseal(s.body, wrap, zero) { fileKey = SymmetricKey(data: raw); break search }   // 可能是给别的恢复钥匙的
                }
            }
        }
        guard let fileKey, HMAC<SHA256>.isValidAuthenticationCode(h.mac, authenticating: file[..<h.macEnd], using: derive(fileKey, salt: Data(), "header")), h.payload.count >= 32 else { throw bad }
        let k = derive(fileKey, salt: h.payload.prefix(16), "payload")
        var rest = Data(h.payload.dropFirst(16)), out = Data(), n: UInt64 = 0
        while true {
            let last = rest.count <= 65552
            out += try unseal(Data(rest.prefix(65552)), k, nonce(n, last: last))
            if last { return out }
            rest = Data(rest.dropFirst(65552)); n += 1
        }
    }

    // MARK: 一组密钥
    static func seal(_ values: [String: String], to recipients: [String]) throws -> String {
        try encrypt(JSONSerialization.data(withJSONObject: values, options: [.withoutEscapingSlashes]), to: recipients).base64EncodedString()
    }
    static func open(_ cipher: String, with ids: [Identity]) throws -> [String: String] {
        guard let f = unb64(cipher) else { throw bad }
        return try JSONDecoder().decode([String: String].self, from: decrypt(f, with: ids))
    }
}
