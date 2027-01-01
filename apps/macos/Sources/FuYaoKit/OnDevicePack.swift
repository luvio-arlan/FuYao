import Foundation
import Observation

/// Installs one known model. The user can instead supply the same verified
/// file offline. We never move, modify, or delete a file selected by the user.
@Observable @MainActor
public final class OnDevicePack {
    public enum Stage: Equatable, Sendable {
        case idle, downloading(Double), copying, checking, failed(String)
    }

    public private(set) var installed: Bool
    public private(set) var stage = Stage.idle
    public var isBusy: Bool {
        switch stage {
        case .idle, .failed: false
        default: true
        }
    }
    public var info: URL { LocalWeights.info }
    public var fileName: String { weights.url.lastPathComponent }
    private let weights: LocalWeights
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    init(weights: LocalWeights) {
        self.weights = weights
        installed = weights.identity != nil
    }

    public func install(from source: URL? = nil, into store: ModelStore) {
        guard !isBusy else { return }
        let id = UUID()
        generation = id
        stage = source == nil ? .downloading(0) : .copying
        operation = Task { [weak self, weak store] in
            guard let self, let store, !Task.isCancelled else { return }
            do {
                try await self.prepare(source, id: id)
                guard self.generation == id, !Task.isCancelled else { return }
                self.installed = true
                self.stage = .idle
                self.use(in: store)
            } catch {
                guard self.generation == id, !Task.isCancelled else { return }
                self.stage = .failed(error.localizedDescription)
            }
            if self.generation == id { self.operation = nil }
        }
    }

    public func use(in store: ModelStore) {
        guard installed, weights.identity != nil, let runner = store.runner, runner.weights == weights else {
            installed = false
            stage = .failed(LocalIssue.weights.localizedDescription)
            return
        }
        var local = ModelProfile.native
        local.added = true
        store.put(local)
        store.use(local.id)
    }

    func invalidFile() {
        guard !isBusy else { return }
        installed = false
        stage = .failed(LocalIssue.weights.localizedDescription)
    }

    public func cancel() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        stage = .idle
    }

    /// Only the app-managed copy is moved to the Trash, after verification.
    public func remove(from store: ModelStore) {
        guard installed, !isBusy, let runner = store.runner, runner.weights == weights else { return }
        let id = UUID()
        generation = id
        stage = .checking
        operation = Task { [weak self, weak store, weights] in
            do {
                let stamp = try await Self.check(weights)
                guard let self, let store, self.generation == id, !Task.isCancelled else { return }
                guard weights.identity == stamp else { throw LocalIssue.weights }
                runner.reset()
                try FileManager.default.trashItem(at: weights.url, resultingItemURL: nil)
                store.disconnect(ModelProfile.native.id)
                self.installed = false
                self.stage = .idle
                self.operation = nil
            } catch {
                guard self?.generation == id, !Task.isCancelled else { return }
                self?.stage = .failed(error.localizedDescription)
                self?.operation = nil
            }
        }
    }

    private static func check(_ file: LocalWeights) async throws -> LocalWeights.Identity {
        let job = Task.detached(priority: .utility) { try file.verify() }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private func prepare(_ source: URL?, id: UUID) async throws {
        let folder = weights.url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let space = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           space < weights.bytes + min(960_000_000, weights.bytes / 3) { throw LocalIssue.disk }
        let staged = LocalWeights(url: folder.appending(path: ".\(id).download"), bytes: weights.bytes, sha256: weights.sha256)
        defer { try? fm.removeItem(at: staged.url) }
        if let source {
            guard source.isFileURL, LocalWeights(url: source, bytes: weights.bytes, sha256: weights.sha256).identity != nil else {
                throw LocalIssue.weights
            }
            try await Task.detached(priority: .utility) {
                try FileManager.default.copyItem(at: source, to: staged.url)
            }.value
        } else {
            var last = 0.0
            let progress = try ModelDownload.receive(LocalWeights.download, at: staged.url, expecting: weights.bytes)
            for try await bytes in progress {
                try Task.checkCancellation()
                guard generation == id else { throw CancellationError() }
                let value = Double(bytes) / Double(weights.bytes)
                if value - last > 0.002 || value == 1 {
                    stage = .downloading(value)
                    last = value
                }
            }
        }
        try Task.checkCancellation()
        guard generation == id else { throw CancellationError() }
        stage = .checking
        let verified = try await Self.check(staged)
        try Task.checkCancellation()
        guard generation == id, staged.identity == verified else { throw LocalIssue.weights }
        // A cancelled or corrupted file can never replace a working model.
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.url.path)
        guard rename(staged.url.path, weights.url.path) == 0 else { throw LocalIssue.disk }
    }
}

extension ModelStore {
    /// Exact user commands only. An unavailable local model must never cause
    /// the next instruction to be silently sent to the previous provider.
    func localCommand(_ mode: Guide) -> (text: String, needsSetup: Bool) {
        if mode == .commandsOnly { goOffline() }
        if mode == .useLocalModel {
            if let pack = onDevicePack, pack.installed { pack.use(in: self) }
            if active?.onDevice != true || onDevicePack?.installed != true {
                goOffline()
                if onDevicePack == nil {
                    return (L("已切换到本机指令。这个版本可在模型设置中连接本机服务。",
                              "Local commands only. Connect a local server in Models for this build."), true)
                }
                return (L("正在使用本机指令。请先在模型设置中下载或导入 Qwen 3.5 4B。",
                          "Local commands only. Download or import Qwen 3.5 4B in Models to use it."), true)
            }
        }
        guard let active else {
            return (L("当前仅使用本机指令。", "Using local commands only."), false)
        }
        return (L("正在使用 \(active.short)。\(active.payment)。", "Using \(active.short). \(active.payment)."), false)
    }
}
