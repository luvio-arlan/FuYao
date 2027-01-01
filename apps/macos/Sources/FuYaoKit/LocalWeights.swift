import CryptoKit
import Foundation

/// A pinned, non-executable data file. The application bundle never contains
/// weights and an arbitrary local model cannot redirect the native transport.
struct LocalWeights: Sendable, Equatable {
    let url: URL
    let bytes: Int64
    let sha256: String

    static let modelID = "Qwen3.5-4B-Q4_K_M"
    static let revision = "8d43d974efc48399cb58957ad49c8b26bf5a109c"
    static let download = URL(string: "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/resolve/\(revision)/\(modelID).gguf")!
    static let info = URL(string: "https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF")!

    static func qwen(in folder: URL) -> Self {
        .init(url: folder.appending(path: modelID + ".gguf"), bytes: 3_032_091_584,
              sha256: "217002fa8008ef4fc6d548353a3aebef055a96e6ff8e0e2c0953ef8254a89c14")
    }

    /// Uses a filesystem identity to reuse the digest only within one launch.
    /// File changes or an app restart invalidate the cached verification.
    struct Identity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int
        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    var identity: Identity? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == bytes else { return nil }
        return Identity(info)
    }

    func verify(cached: Identity? = nil) throws -> Identity {
        try Task.checkCancellation()
        guard let stamp = identity else { throw LocalIssue.weights }
        if stamp == cached { return stamp }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw LocalIssue.weights }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Identity(info) == stamp else { throw LocalIssue.weights }
        // Reuse one buffer. A FileHandle read per chunk can retain all of
        // the bridged Data objects until a background autorelease pool drains.
        let block = UnsafeMutableRawBufferPointer.allocate(byteCount: 1_048_576, alignment: 64)
        defer { block.deallocate() }
        var hash = SHA256(), count: Int64 = 0
        while true {
            try Task.checkCancellation()
            let n = Darwin.read(fd, block.baseAddress, block.count)
            if n == 0 { break }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw LocalIssue.weights }
            count += Int64(n)
            guard count <= bytes else { throw LocalIssue.weights }
            hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: block.prefix(n)))
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == bytes, sha256 == digest, identity == stamp else { throw LocalIssue.weights }
        return stamp
    }
}

enum LocalIssue: LocalizedError {
    case weights, runner, stopped, timeout, invalid, request, tooLarge, download, disk
    var errorDescription: String? {
        switch self {
        case .weights: L("本机模型文件不完整，请重新下载。", "The local model file is missing or damaged. Download it again.")
        case .runner: L("这个版本不含本机推理组件。", "This build doesn’t include the local model runner.")
        case .stopped: L("本机模型已停止。请重试。", "The local model stopped. Please try again.")
        case .timeout: L("本机模型响应超时，已停止。", "The local model timed out and stopped.")
        case .invalid: L("无法读取本机模型的回复。", "Couldn’t read the local model’s reply.")
        case .request: L("本机模型无法处理这次请求。可以缩短内容后重试。", "The local model couldn’t process this. Try a shorter request.")
        case .tooLarge: L("这段内容超出了本机模型的限制。", "The content exceeds this local model’s limit.")
        case .download: L("下载未完成，检查网络后可以重试。", "The download didn’t finish. Check your connection and retry.")
        case .disk: L("可用空间不足，请留出至少 4 GB。", "Free at least 4 GB to install this model.")
        }
    }
}
