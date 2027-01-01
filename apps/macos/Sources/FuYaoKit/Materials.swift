import AppKit
import CryptoKit
import Darwin
import PDFKit

/// 用户交给扶摇的一份材料。读入时记下哈希，之后只读。
public struct MaterialFile: Identifiable, Sendable, Equatable {
    public let url: URL
    public let name: String
    public let text: String
    public let sha256: String
    /// Exact visible names in workbook order, independent of the truncated text preview.
    public let sheets: [String]
    public var id: URL { url }
    public let lineCount: Int
    private let checkpoints: [Int]
    private static let block = 128
    let modelText: String
    let truncated: Bool
    /// Workbook inspection can itself stop before the complete visible grid.
    /// This flag is independent of the model's smaller context window.
    let incompletePreview: Bool
    public let reportSheet: String?
    public var referenceName: String { reportSheet.map { name + " · " + $0 } ?? name }

    /// Byte offsets for every 128th row give bounded random access without
    /// materializing a String for every row of a large file.
    public func line(_ index: Int) -> String? {
        guard (0..<lineCount).contains(index) else { return nil }
        let bytes = text.utf8
        var start = bytes.index(bytes.startIndex, offsetBy: checkpoints[index / Self.block])
        for _ in 0..<(index % Self.block) {
            guard let eol = bytes[start...].firstIndex(of: 10) else { return nil }
            start = bytes.index(after: eol)
        }
        let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.url == b.url && a.sha256 == b.sha256
    }

    public enum ReadError: LocalizedError {
        case unsupported(String), empty(String), tooLarge(String), unsafeFile(String), encoding(String)
        public var errorDescription: String? {
            switch self {
            case .unsupported(let n): L("无法读取 \(n)。请选择文本、CSV、Excel、PDF、Word 或 RTF 文件。", "Can’t read \(n). Choose text, CSV, Excel, PDF, Word or RTF.")
            case .encoding(let n): L("\(n) 的文本编码无法识别。请将文件另存为 UTF-8。", "Couldn’t decode \(n). Save it as UTF-8 and try again.")
            case .empty(let n): L("\(n) 里没有可读的文字，可能是扫描件。", "No readable text in \(n). It may be a scan.")
            case .tooLarge(let n): L("\(n) 超过 20 MB，没有读取。", "\(n) exceeds the 20 MB file limit.")
            case .unsafeFile(let n): L("无法安全读取 \(n)。请选择原文件，避开文件夹和符号链接。", "Couldn’t safely read \(n). Select the original file, avoiding folders and symbolic links.")
            }
        }
    }

    public init(url: URL) throws {
        let name = url.lastPathComponent
        let data = try Self.read(url)
        let text: String?
        var sheets: [String] = []
        var incomplete = false
        switch url.pathExtension.lowercased() {
        case "txt", "md", "markdown", "csv", "tsv", "text", "log", "":
            guard let decoded = Self.decode(data) else { throw ReadError.encoding(name) }
            text = decoded
        case "xlsx":
            let result = try SheetBook.inspect(data)
            sheets = result.sheets
            incomplete = result.previewTruncated == true
            text = result.text
        case "pdf":
            text = PDFDocument(data: data)?.string
        case "docx":
            text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string
        case "doc":
            text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.docFormat], documentAttributes: nil).string
        case "rtf":
            text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
        default:
            throw ReadError.unsupported(name)
        }
        guard var text, text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { throw ReadError.empty(name) }
        self.url = url
        self.name = name
        self.sheets = sheets
        incompletePreview = incomplete
        reportSheet = nil
        (lineCount, checkpoints) = Self.index(&text)
        self.text = text
        if text.utf8.count > 120_000,
           let limit = text.index(text.startIndex, offsetBy: 120_000, limitedBy: text.endIndex), limit < text.endIndex {
            modelText = String(text[..<limit])
            truncated = true
        } else {
            modelText = text
            truncated = incomplete
        }
        sha256 = Self.hash(data)
    }

    /// A row-aligned source for a local report. Keep it out of model
    /// history and retain the original file identity for every later check.
    func reportRows(in sheet: String) throws -> Self {
        guard isWorkbook, sheets.contains(sheet) else { throw WorkbookError(code:"sheet") }
        let bytes = try Self.read(url)
        guard Self.hash(bytes) == sha256 else { throw WorkbookError(code:"changed") }
        let spec = try JSONSerialization.data(withJSONObject:["op":"report_rows","sheet":sheet])
        let report = try SheetBook.run(spec,workbook:bytes).report
        guard report.sheet == sheet, report.previewTruncated != true else { throw WorkbookError(code:"verification") }
        return Self(source:self, sheet:sheet, rows:report.text)
    }

    private init(source:Self, sheet:String, rows:String) {
        url = source.url
        name = source.name
        sheets = [sheet]
        sha256 = source.sha256
        reportSheet = sheet
        var lines = rows
        (lineCount,checkpoints) = Self.index(&lines)
        text = lines
        incompletePreview = false
        modelText = ""
        truncated = true
    }

    /// Normalize CR, CRLF and Unicode separators to LF while building the
    /// sparse index. Native LF files need no intermediate buffer.
    private static func index(_ text: inout String) -> (Int, [Int]) {
        var row = 1, offsets = [0]
        let replacement: String? = text.withUTF8 { bytes in
            var cursor = 0, copied = 0, out = [UInt8]()
            while cursor < bytes.count {
                let pos = cursor
                let first = bytes[pos]
                cursor += 1
                if first != 10 {
                    if first == 13 {
                        if cursor < bytes.count, bytes[cursor] == 10 { cursor += 1 }
                    } else if first == 0xe2, cursor + 1 < bytes.count, bytes[cursor] == 0x80,
                              bytes[cursor + 1] == 0xa8 || bytes[cursor + 1] == 0xa9 {
                        cursor += 2
                    } else { continue }
                    if copied == 0 { out.reserveCapacity(bytes.count) }
                    out.append(contentsOf: bytes[copied..<pos])
                    out.append(10)
                    copied = cursor
                }
                if row.isMultiple(of: block) { offsets.append(out.count + cursor - copied) }
                row += 1
            }
            if copied == 0 { return nil }
            out.append(contentsOf: bytes[copied...])
            return String(decoding: out, as: UTF8.self)
        }
        if let replacement { text = replacement }
        return (row, offsets)
    }

    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 当前磁盘上的哈希；文件不在则为 `absent`。
    public static func hashOnDisk(_ path: String) -> String {
        do { return hash(try read(URL(filePath: path), limit: 64_000_000)) }
        catch CocoaError.fileReadNoSuchFile { return "absent" }
        catch { return "unreadable" }
    }

    /// Check the opened descriptor. Never follow a symlink or block on a pipe.
    static func read(_ url: URL, limit: Int = 20_000_000) throws -> Data {
        guard url.isFileURL else { throw ReadError.unsafeFile(url.lastPathComponent) }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
            throw ReadError.unsafeFile(url.lastPathComponent)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ReadError.unsafeFile(url.lastPathComponent) }
        guard info.st_size <= limit else { throw ReadError.tooLarge(url.lastPathComponent) }
        let data = try handle.read(upToCount: min(Int(info.st_size), limit) + 1) ?? Data()
        guard data.count == info.st_size else { throw ReadError.unsafeFile(url.lastPathComponent) }
        return data
    }

    /// A BOM commits to that encoding. Never retry a malformed Unicode file
    /// with a different decoder or replace invalid bytes with a guessed value.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xff,0xfe,0,0]) || data.starts(with: [0,0,0xfe,0xff]) { return nil }
        if data.starts(with: [0xfe,0xff]) || data.starts(with: [0xff,0xfe]) {
            let encoding: String.Encoding = data.first == 0xff ? .utf16LittleEndian : .utf16BigEndian
            let bytes = data.dropFirst(2)
            guard bytes.count.isMultiple(of: 2), let value = String(data: bytes, encoding: encoding),
                  !value.utf8.contains(0), value.data(using: encoding) == bytes else { return nil }
            return value
        }
        guard !data.contains(0) else { return nil }
        if data.starts(with: [0xef,0xbb,0xbf]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let encoding = String.Encoding(rawValue: gb)
        guard let value = String(data: data, encoding: encoding), value.data(using: encoding) == data else { return nil }
        return value
    }
}

/// Paths may contain quotes, newlines and predicates. Only opaque keys cross
/// the effect language. The platform retains actual URLs until settlement.
struct FileEffects: Sendable {
    let inputs: [MaterialFile]
    let expected: [(URL, String)]

    init(checking inputs: [MaterialFile] = [], results: [(URL, String)] = [], trash: Bool = false) {
        self.inputs = inputs
        expected = results + inputs.map { ($0.url, trash ? "absent" : $0.sha256) }
    }

    var goal: String { EffectID.equals(expected.enumerated().map { ("file:\($0.offset)", $0.element.1) }) }

    func unchanged() async -> Bool {
        let task = Task.detached(priority: .userInitiated) {
            inputs.allSatisfy { !Task.isCancelled && MaterialFile.hashOnDisk($0.url.path) == $0.sha256 }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func observe() async -> [String: String] {
        await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: expected.enumerated().map { ("file:\($0.offset)", MaterialFile.hashOnDisk($0.element.0.path)) })
        }.value
    }
}
