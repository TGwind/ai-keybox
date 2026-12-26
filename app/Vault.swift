// 解锁一次，之后在本软件内直接解开密文。按 age 格式自己解，私钥始终在安全芯片里。
import CryptoKit
import Foundation
import LocalAuthentication

struct Oops: LocalizedError { let text: String; var errorDescription: String? { text } }

struct Vault {
    let keys: [(tag: String, key: SecureEnclave.P256.KeyAgreement.PrivateKey)]

    /// 弹一次系统的登录密码窗口；通过后，同一个凭据用于后面所有解密，不再弹窗。
    static func authenticate() async throws -> LAContext {
        let c = LAContext()
        do { try await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "显示密钥") } catch { throw Oops(text: "已取消") }
        return c
    }

    init(folder: String, context: LAContext) throws {
        keys = try ["auto", "ask"].map { level in
            let text = try String(contentsOfFile: "\(folder)/\(level).txt", encoding: .utf8)
            guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("AGE-PLUGIN-SE-1") }) else { throw Oops(text: "本机钥匙文件不对") }
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: Self.bech32(String(line)), authenticationContext: context)
            return (Self.b64(Data(SHA256.hash(data: key.publicKey.compressedRepresentation).prefix(4))), key)
        }
    }

    /// 一份密文里是几个密钥的 JSON。
    func open(_ cipher: String) throws -> [String: String] {
        guard let file = Self.unb64(cipher) else { throw Oops(text: "密文格式不对") }
        return try JSONDecoder().decode([String: String].self, from: decrypt(file))
    }

    func decrypt(_ file: Data) throws -> Data {
        let bad = Oops(text: "密文损坏或不是本机的")
        guard let mark = file.range(of: Data("\n--- ".utf8)), let end = file[mark.upperBound...].firstIndex(of: 10),
              let mac = Self.unb64(String(decoding: file[mark.upperBound..<end], as: UTF8.self)) else { throw bad }
        let lines = String(decoding: file[..<mark.lowerBound], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "age-encryption.org/v1" else { throw bad }
        var fileKey: SymmetricKey?
        for (i, l) in lines.enumerated() where l.hasPrefix("-> piv-p256 ") {
            let a = l.split(separator: " ").map(String.init)
            guard a.count == 4, let key = keys.first(where: { $0.tag == a[2] })?.key, let share = Self.unb64(a[3]),
                  i + 1 < lines.count, let body = Self.unb64(lines[i + 1]), body.count == 32 else { continue }
            let wrap = try key.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(compressedRepresentation: share))
                .hkdfDerivedSymmetricKey(using: SHA256.self, salt: share + key.publicKey.compressedRepresentation, sharedInfo: Data("piv-p256".utf8), outputByteCount: 32)
            fileKey = SymmetricKey(data: try Self.unseal(body, wrap, Data(count: 12)))
            break
        }
        guard let fileKey else { throw bad }
        let macKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: fileKey, salt: Data(), info: Data("header".utf8), outputByteCount: 32)
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: file[..<(mark.lowerBound + 4)], using: macKey) else { throw bad }
        var rest = Data(file[(end + 1)...])
        guard rest.count >= 32 else { throw bad }
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: fileKey, salt: rest.prefix(16), info: Data("payload".utf8), outputByteCount: 32)
        rest = Data(rest.dropFirst(16))
        var out = Data(), n: UInt64 = 0
        while true {
            let last = rest.count <= 65552
            let nonce = Data(count: 3) + withUnsafeBytes(of: n.bigEndian) { Data($0) } + Data([last ? 1 : 0])
            out += try Self.unseal(Data(rest.prefix(65552)), key, nonce)
            if last { return out }
            rest = Data(rest.dropFirst(65552)); n += 1
        }
    }

    private static func unseal(_ d: Data, _ key: SymmetricKey, _ nonce: Data) throws -> Data {
        guard d.count >= 16 else { throw Oops(text: "密文损坏") }
        return try ChaChaPoly.open(.init(nonce: .init(data: nonce), ciphertext: d.dropLast(16), tag: d.suffix(16)), using: key)
    }
    private static func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "=", with: "") }
    private static func unb64(_ s: String) -> Data? {
        let t = s.replacingOccurrences(of: "=", with: ""); return Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }
    private static func bech32(_ s: String) throws -> Data {
        let set = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l"), t = s.lowercased()
        guard let cut = t.lastIndex(of: "1") else { throw Oops(text: "本机钥匙文件不对") }
        var acc = 0, bits = 0, out = Data()
        for c in t[t.index(after: cut)...].dropLast(6) {
            guard let v = set.firstIndex(of: c) else { throw Oops(text: "本机钥匙文件不对") }
            acc = (acc << 5 | v) & 0xFFFF; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8(acc >> bits & 0xFF)) }
        }
        return out
    }
}
