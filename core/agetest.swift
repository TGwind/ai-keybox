// SPDX-FileCopyrightText: 2026 TGwind
// SPDX-License-Identifier: MIT
// 只用来和 fnox / age-plugin-se 互相验证
import Foundation
import LocalAuthentication
@main struct T { static func main() throws {
    let a = CommandLine.arguments
    let input = FileHandle.standardInput.readDataToEndOfFile()
    switch a[1] {
    case "new": print(try Age.newLocal(confirm: false), terminator: "")
    case "recovery": print(Age.newRecovery())
    case "pub": print(Age.publicOf(a[2]) ?? "无")
    case "enc": print(try Age.encrypt(input, to: Array(a[2...])).base64EncodedString())
    case "dec": let ids: [Age.Identity] = a[2].hasPrefix("AGE-SECRET") ? [.recovery(Age.recovery(a[2])!)] : [.enclave(try Age.local(String(contentsOfFile: a[2], encoding: .utf8), LAContext()))]
        FileHandle.standardOutput.write(try Age.decrypt(Age.unb64(String(decoding: input, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!, with: ids))
    default: exit(2)
    }
} }
