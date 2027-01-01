import Darwin
import Foundation

/// One worker per desktop controller. A cancelled exchange cannot leave
/// unread bytes for the next turn: discard the process and its private pipes.
@MainActor
final class LocalRunner {
    typealias Stream = AsyncThrowingStream<Link.Piece, Error>
    let executable: URL
    let weights: LocalWeights
    private let idle: Duration
    private let timeout: Duration
    private var verified: LocalWeights.Identity?
    private var verifier: Task<LocalWeights.Identity, Error>?
    private var pipe: ModelPipe?
    private var token: UUID?
    private var unload: Task<Void, Never>?
    private(set) var launches = 0

    var isLoaded: Bool { pipe?.running == true }

    init(executable: URL, weights: LocalWeights, idle: Duration = .seconds(120), timeout: Duration = .seconds(120)) {
        self.executable = executable
        self.weights = weights
        self.idle = idle
        self.timeout = timeout
    }

    isolated deinit { verifier?.cancel(); unload?.cancel(); pipe?.stop() }

    func reset() {
        unload?.cancel()
        unload = nil
        verifier?.cancel()
        verifier = nil
        token = nil
        pipe?.stop()
        pipe = nil
        // Only the file identity survives. No prompt or model state is retained.
    }

    func stream(_ body: Data) -> Stream {
        let (stream, output) = Stream.makeStream()
        // Reserve this turn synchronously. Reset, screen lock or a newer
        // request may arrive before the unstructured Task gets CPU time.
        if token != nil { reset() }
        let id = UUID()
        token = id
        unload?.cancel()
        unload = nil
        let operation = Task { [weak self] in
            guard let self, self.token == id else { output.finish(throwing: CancellationError()); return }
            do {
                try await self.request(body, id: id, output: output)
                output.finish()
            } catch {
                guard self.token == id else { output.finish(throwing: CancellationError()); return }
                self.reset()
                output.finish(throwing: error)
            }
        }
        output.onTermination = { [weak self] status in
            if case .cancelled = status {
                operation.cancel()
                Task { @MainActor in if self?.token == id { self?.reset() } }
            }
        }
        return stream
    }

    private func request(_ body: Data, id: UUID, output: Stream.Continuation) async throws {
        try Task.checkCancellation()
        guard !body.isEmpty, body.count <= ModelPipe.limit else { throw LocalIssue.tooLarge }
        let verifier = Task.detached(priority: .userInitiated) { [weights, verified] in try weights.verify(cached: verified) }
        self.verifier = verifier
        let stamp = try await withTaskCancellationHandler { try await verifier.value } onCancel: { verifier.cancel() }
        try Task.checkCancellation()
        guard token == id, weights.identity == stamp else { throw CancellationError() }
        self.verifier = nil
        let cold = stamp != verified || pipe?.running != true
        if cold {
            pipe?.stop()
            pipe = try ModelPipe(executable: executable, weights: weights.url)
            launches += 1
            verified = stamp
        }
        guard let pipe else { throw LocalIssue.runner }
        let expiry = Task { [weak self, timeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, self?.token == id else { return }
            output.finish(throwing: LocalIssue.timeout)
            self?.reset()
        }
        defer { expiry.cancel() }
        try await pipe.exchange(body, cold: cold, output: output)
        try Task.checkCancellation()
        guard token == id else { throw CancellationError() }
        token = nil
        unload = Task { [weak self, weak pipe, idle] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled, let self, self.token == nil, self.pipe === pipe else { return }
            self.pipe?.stop()
            self.pipe = nil
        }
    }
}

/// Blocking pipe I/O runs on a private serial queue, never on the main actor
/// or on a cooperative Swift executor. No inherited proxy, path or API keys.
private final class ModelPipe: Sendable {
    typealias Output = AsyncThrowingStream<Link.Piece, Error>.Continuation
    static let limit = 2 * 1_024 * 1_024
    private let process = Process()
    private let incoming: FileHandle
    private let outgoing: FileHandle
    private let queue = DispatchQueue(label: "app.fuyao.local", qos: .userInitiated)

    init(executable: URL, weights: URL) throws {
        let input = Pipe(), output = Pipe()
        incoming = output.fileHandleForReading
        outgoing = input.fileHandleForWriting
        guard fcntl(outgoing.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LocalIssue.runner }
        process.executableURL = executable
        process.arguments = [weights.path]
        process.currentDirectoryURL = weights.deletingLastPathComponent()
        process.environment = ["LANG": "en_US.UTF-8"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw LocalIssue.runner }
    }

    var running: Bool { process.isRunning }
    func stop() { if process.isRunning { process.terminate() } }

    func exchange(_ body: Data, cold: Bool, output: Output) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try sendAndReceive(body, cold: cold, output: output)
                    done.resume()
                } catch let e as LocalIssue { done.resume(throwing: e) }
                catch { done.resume(throwing: LocalIssue.stopped) }
            }
        }
    }

    private func sendAndReceive(_ body: Data, cold: Bool, output: Output) throws {
        if cold {
            let (type, hello) = try next()
            guard type == 72, hello == Data("FY01".utf8) else { throw LocalIssue.invalid }
        }
        var size = UInt32(body.count).bigEndian
        var data = Data([81]) // Q
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(body)
        try outgoing.write(contentsOf: data)
        var received = 0, started = false
        while true {
            let (type, bytes) = try next()
            switch type {
            case 83 where !started && bytes == Data("200".utf8): // S
                started = true
                output.yield(.status(200))
            case 68 where started && !bytes.isEmpty: // D
                received += bytes.count
                guard received <= 16_000_000 else { throw LocalIssue.tooLarge }
                if case .terminated = output.yield(.data(bytes)) { throw LocalIssue.stopped }
            case 69 where started && bytes.isEmpty && received > 0: return // E
            case 70: throw LocalIssue.request // F
            default: throw LocalIssue.invalid
            }
        }
    }

    private func next() throws -> (UInt8, Data) {
        let header = try read(5)
        let size = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
        guard size <= Self.limit else { throw LocalIssue.tooLarge }
        return (header[0], try read(size))
    }

    private func read(_ size: Int) throws -> Data {
        var data = Data()
        while data.count < size {
            guard let chunk = try incoming.read(upToCount: size - data.count), !chunk.isEmpty else {
                throw LocalIssue.stopped
            }
            data.append(chunk)
        }
        return data
    }
}
