// Replace an entire, verified bundle on the same volume. Never modify a
// running executable in place. The previous tree stays available for rollback.
import Darwin
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func signTool(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardError = pipe
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else { throw Failure("Code signature check failed. \(output)") }
    return output
}

func verify(_ url: URL, _ identifier: String) throws {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory,
          let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
          plist["CFBundleIdentifier"] as? String == identifier,
          plist["CFBundleExecutable"] as? String == "FuYao" else {
        throw Failure("Unexpected bundle or symbolic link at \(url.path). Nothing replaced.")
    }
    _ = try signTool(["--verify", "--deep", "--strict", url.path])
}

func verifyContinuity(old: URL, new: URL) throws {
    let signature = try signTool(["--display", "-r-", "--verbose", old.path])
    if signature.contains("Signature=adhoc") {
        fputs("The previous ad hoc build may require a new permission grant.\n", stderr)
        return
    }
    guard let line = signature.components(separatedBy: "\n").first(where: { $0.hasPrefix("designated => ") }) else {
        throw Failure("The installed identity could not be checked. Nothing replaced.")
    }
    let requirement = String(line.dropFirst("designated => ".count))
    do {
        _ = try signTool(["--verify", "--test-requirement", "=" + requirement, new.path])
    } catch {
        throw Failure("The signing identity changed. Set FUYAO_SIGN_ID to the existing identity. Nothing replaced.")
    }
}

func rename(_ src: URL, _ dst: URL, _ flags: UInt32) throws {
    guard renamex_np(src.path, dst.path, flags) == 0 else {
        throw Failure("Could not atomically replace \(dst.path). \(String(cString: strerror(errno)))")
    }
}

func install(source: URL, destination: URL, release: Bool) throws {
    let fm = FileManager.default
    let identifier = !release && destination.lastPathComponent == "扶摇开发版.app" ? "app.fuyao.mac.dev" : "app.fuyao.mac"
    guard source.pathExtension == "app", destination.pathExtension == "app", source != destination else {
        throw Failure("Expected distinct application paths.")
    }
    try verify(source, identifier)
    let parent = destination.deletingLastPathComponent()
    let temporary = parent.appendingPathComponent(".fuyao-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var preserve = false
    defer { if !preserve { try? fm.removeItem(at: temporary) } }
    let staged = temporary.appendingPathComponent(destination.lastPathComponent)
    if release {
        try fm.copyItem(at: source, to: staged)
        try verify(staged, identifier)
    } else {
        try fm.moveItem(at: source, to: staged)
    }
    let exists = fm.fileExists(atPath: destination.path)
    if exists {
        try verify(destination, identifier)
        if release { try verifyContinuity(old: destination, new: staged) }
    }
    let swap = UInt32(RENAME_SWAP)
    try rename(staged, destination, exists ? swap : UInt32(RENAME_EXCL))
    do {
        try verify(destination, identifier)
    } catch {
        do {
            if exists { try rename(staged, destination, swap) }
            else { try rename(destination, staged, UInt32(RENAME_EXCL)) }
        } catch {
            preserve = true
            throw Failure("Verification and rollback failed. Recovery folder \(temporary.path)")
        }
        throw error
    }
}

do {
    guard CommandLine.arguments.count == 4, ["--build", "--install"].contains(CommandLine.arguments[1]) else {
        throw Failure("Usage: swift install_bundle.swift --build|--install Source.app Destination.app")
    }
    let paths = CommandLine.arguments.suffix(2).map { URL(fileURLWithPath: $0).standardizedFileURL }
    try install(source: paths[0], destination: paths[1], release: CommandLine.arguments[1] == "--install")
} catch {
    fputs("✗ \(error)\n", stderr)
    exit(1)
}
