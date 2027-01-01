import Darwin
import XCTest
@testable import FuYaoKit

/// Measures the full call including decoding the projection and obtaining the
/// export bytes, but excluding disk I/O. Opt in and compare on the same machine.
final class OfficePerformanceTests: XCTestCase {
    func testReportRoundTrips() throws {
        guard ProcessInfo.processInfo.environment["FUYAO_MEASURE_REPORTS"] == "1" else {
            throw XCTSkip("Set FUYAO_MEASURE_REPORTS=1 to collect release timings.")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func material(_ name: String, _ text: String) throws -> MaterialFile {
            let url = root.appending(path: name)
            try Data(text.utf8).write(to: url)
            return try MaterialFile(url: url)
        }
        func run(_ label: String, _ produce: () throws -> (Int, Data?)) throws {
            var durations: [Double] = []
            var bytes = 0, count = 0
            for i in 0...5 {
                let start = DispatchTime.now()
                let output = try autoreleasepool(invoking: produce)
                let data = try XCTUnwrap(output.1)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
                if i != 0 { durations.append(Double(elapsed) / 1_000_000) }
                XCTAssertTrue(data.starts(with: [0x50,0x4b]))
                bytes = data.count
                count = output.0
            }
            var usage = rusage()
            _ = getrusage(RUSAGE_SELF, &usage)
            let median = String(format: "%.2f", durations.sorted()[2])
            print("REPORT \(label) count=\(count) bytes=\(bytes) median_ms=\(median) process_max_rss_bytes=\(usage.ru_maxrss)")
        }
        let files = try (1...6).map { supplier in
            let body = (1...100).map { "Item\($0),100,USD \(supplier).10,10%" }.joined(separator: "\n")
            return try material("Supplier \(supplier).csv", "Supplier: Company \(supplier)\nItem,Qty,Unit price excl tax,Tax\n\(body)\nShipping: 10")
        }
        try run("quotes-6x100") {
            let r = try Skills.quotes(files, user: [], lens: QuoteLens(), export: true, english: true)
            XCTAssertEqual(r.table.rows.count, 6)
            XCTAssertEqual(r.items.count, 100)
            return (r.items.count * r.table.rows.count, r.bytes)
        }
        for n in [100, 2_500, 6_000] {
            let text = (1...n).map { "- [ ] Collect feedback for site \($0) | Owner: Jo | Due: Feb 20, 2027" }.joined(separator: "\n")
            let note = try material("Workshop.md", text)
            try run("todos-\(n)") {
                let r = try Skills.todos([note], lens: TodoLens(), export: true, english: true)
                XCTAssertEqual(r.list.total, n)
                return (r.list.total, r.bytes)
            }
        }
    }
}
