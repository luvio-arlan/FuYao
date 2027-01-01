import CryptoKit
import Foundation
import KeyLink
import Security

// 只做一件事：替扶摇存取钥匙串里的密钥。
// 没有开发者账号的应用，钥匙串按「这一版程序的指纹」放行，扶摇每更新一次就要重新输一遍密码。
// 这个小帮手不随版本变，指纹也就不变，更新之后不再问。改动它会让所有人再被问一次，别轻易动。

final class Keeper: NSObject, KeyKeeper {
    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: KeyLink.item, kSecAttrAccount: account]
    }

    func read(_ account: String, reply: @escaping @Sendable (Data?) -> Void) {
        var q = query(account), out: CFTypeRef?
        q[kSecReturnData] = true
        reply(SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil)
    }

    func write(_ account: String, _ value: Data, reply: @escaping @Sendable (Bool) -> Void) {
        let attributes: [CFString: Any] = [kSecValueData: value, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return reply(status == errSecSuccess) }
        reply(SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess)
    }

    func remove(_ account: String, reply: @escaping @Sendable (Bool) -> Void) {
        let status = SecItemDelete(query(account) as CFDictionary)
        reply(status == errSecSuccess || status == errSecItemNotFound)
    }

    func has(_ account: String, reply: @escaping @Sendable (Bool) -> Void) {
        reply(SecItemCopyMatching(query(account) as CFDictionary, nil) == errSecSuccess)
    }
}

final class Door: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: KeyKeeper.self)
        c.exportedObject = Keeper()
        c.resume()
        return true
    }
}

/// 只认和自己同一张证书签出来的扶摇。没有证书的构建一律不开门。
func requirement() -> String? {
    var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
          SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
          SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let chain = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = chain.first else { return nil }
    let bytes = SecCertificateCopyData(leaf) as Data
    let digest = Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    return "identifier \"app.fuyao.mac\" and certificate leaf = H\"\(digest)\""
}

guard let rule = requirement() else { exit(1) }
let door = Door()
let listener = NSXPCListener.service()
listener.setConnectionCodeSigningRequirement(rule)
listener.delegate = door
listener.resume()
