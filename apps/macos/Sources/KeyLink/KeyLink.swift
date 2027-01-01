import Foundation

/// 扶摇和钥匙串小帮手之间说的话。
@objc public protocol KeyKeeper {
    func read(_ account: String, reply: @escaping @Sendable (Data?) -> Void)
    func write(_ account: String, _ value: Data, reply: @escaping @Sendable (Bool) -> Void)
    func remove(_ account: String, reply: @escaping @Sendable (Bool) -> Void)
    func has(_ account: String, reply: @escaping @Sendable (Bool) -> Void)
}

public enum KeyLink {
    public static let service = "app.fuyao.keys"
    public static let item = "app.fuyao.vault"
}
