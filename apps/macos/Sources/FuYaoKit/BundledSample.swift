import Foundation

/// 示例只接受应用里的整组普通文件。每次试用各用一份副本，结果保存在副本旁。
public enum BundledSample: String, Sendable {
    case quotes, todos

    func copyFiles(english: Bool, resources: URL, scratch: URL) throws -> [URL] {
        let fm = FileManager.default
        let components = english ? ["Samples", "en", rawValue] : ["Samples", rawValue]
        var source = resources
        for part in components {
            source.append(path: part)
            let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else { throw CocoaError(.fileReadCorruptFile) }
        }
        let files = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let count = english && self == .todos ? 2 : 3
        guard files.count == count else { throw CocoaError(.fileReadCorruptFile) }
        for url in files {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  url.pathExtension == (self == .quotes ? "txt" : "md") else { throw CocoaError(.fileReadCorruptFile) }
        }
        let dir = scratch.appending(path: (english ? "FuYao-" : "扶摇示例-") + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            return try files.map { file in
                try Task.checkCancellation()
                let url = dir.appending(path: file.lastPathComponent)
                try fm.copyItem(at: file, to: url)
                return url
            }
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
}
