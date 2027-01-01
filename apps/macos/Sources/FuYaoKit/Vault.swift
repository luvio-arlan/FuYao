import Foundation
import KeyLink
import Security

/// 密钥只进钥匙串，只在发请求的那一刻取出。
///
/// 装好的扶摇请随身的小帮手去存取。小帮手不随版本变，钥匙串认得它，更新之后就不再问密码。
/// 0.5.0 及以前存下的那些，第一次用到时搬过去，只问这最后一次。
enum Vault {
    private static let rehearsing = ProcessInfo.processInfo.environment["FUYAO_SUPPORT_DIR"] != nil
    private static let helped = !rehearsing && FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Contents/XPCServices/FuYaoKeys.xpc")
    /// 用户拒绝过的，这次运行里不再去碰，免得一问再问。
    nonisolated(unsafe) private static var declined = Set<String>()
    private static let lock = NSLock()

    private static func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: rehearsing ? "app.fuyao.model.dev" : "app.fuyao.model", kSecAttrAccount: id]
    }

    // MARK: 小帮手

    private final class Box<T: Sendable>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

    nonisolated(unsafe) private static let line: NSXPCConnection = {
        let c = NSXPCConnection(serviceName: KeyLink.service)
        c.remoteObjectInterface = NSXPCInterface(with: KeyKeeper.self)
        c.resume()
        return c
    }()

    /// 返回 nil 表示小帮手没有回话。
    private static func ask<T: Sendable>(_ none: T, _ call: (KeyKeeper, Box<T>) -> Void) -> T? {
        let failed = Box(false), out = Box(none)
        guard let k = line.synchronousRemoteObjectProxyWithErrorHandler({ _ in failed.value = true }) as? KeyKeeper else { return nil }
        call(k, out)
        return failed.value ? nil : out.value
    }

    // MARK: 存取

    /// `legacy`：新地方没有时，要不要去翻旧版本存的那一份。翻一次，系统可能问一次。
    static func read(_ id: String, legacy: Bool = true) -> String? {
        guard helped else { return direct(id) }
        if let d = ask(Data?.none, { k, b in k.read(id) { b.value = $0 } }) ?? nil { return String(data: d, encoding: .utf8) }
        lock.lock()
        defer { lock.unlock() }
        guard legacy, !declined.contains(id), exists(id) else { return nil }
        guard let old = direct(id) else { declined.insert(id); return nil }
        if ask(false, { k, b in k.write(id, Data(old.utf8)) { b.value = $0 } }) == true { SecItemDelete(query(id) as CFDictionary) }
        return old
    }

    static func has(_ id: String) -> Bool {
        if helped, ask(false, { k, b in k.has(id) { b.value = $0 } }) == true { return true }
        return exists(id)
    }

    @discardableResult
    static func write(_ id: String, _ key: String) -> Bool {
        if helped {
            let done = key.isEmpty ? ask(false, { k, b in k.remove(id) { b.value = $0 } }) : ask(false, { k, b in k.write(id, Data(key.utf8)) { b.value = $0 } })
            guard done == true else { return false }
            let status = SecItemDelete(query(id) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard !key.isEmpty else {
            let status = SecItemDelete(query(id) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let attributes: [CFString: Any] = [
            kSecValueData: Data(key.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query(id).merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess
    }

    /// 只问有没有，不取内容，系统不会弹窗。
    private static func exists(_ id: String) -> Bool { SecItemCopyMatching(query(id) as CFDictionary, nil) == errSecSuccess }

    private static func direct(_ id: String) -> String? {
        var q = query(id), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
