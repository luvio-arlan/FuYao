import Foundation
import XCTest
@testable import FuYaoKit

final class BundledSampleTests: XCTestCase {
    func testSamplesContainOnlyTheExpectedFilesAndNeverShareOutputs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for english in [true, false] {
            for kind in [BundledSample.quotes, .todos] {
                let base = english ? "Samples/en" : "Samples"
                let src = root.appending(path: "\(base)/\(kind.rawValue)")
                try fm.createDirectory(at: src, withIntermediateDirectories: true)
                let count = english && kind == .todos ? 2 : 3
                for i in 1...count {
                    let ext = kind == .quotes ? "txt" : "md"
                    try Data([UInt8(i)]).write(to: src.appending(path: "\(i).\(ext)"))
                }
                let first = try kind.copyFiles(english: english, resources: root, scratch: root)
                let second = try kind.copyFiles(english: english, resources: root, scratch: root)
                XCTAssertEqual(first.count, count)
                XCTAssertNotEqual(first.first, second.first)
                XCTAssertEqual(try first.map { try Data(contentsOf: $0) }, (1...count).map { Data([UInt8($0)]) })
                try Data([123]).write(to: first[0])
                XCTAssertEqual(try Data(contentsOf: second[0]), Data([1]))
                XCTAssertEqual(try Data(contentsOf: src.appending(path: first[0].lastPathComponent)), Data([1]))
            }
        }
    }

    func testMissingFilesExtrasAndLinksCannotImportPrivateMaterial() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let src = root.appending(path: "Samples/quotes")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let personal = root.appending(path: "mine.txt")
        try Data([42]).write(to: personal)
        for name in ["A.txt", "B.txt"] { try Data([1]).write(to: src.appending(path: name)) }
        func copy() throws { _ = try BundledSample.quotes.copyFiles(english: false, resources: root, scratch: root) }
        XCTAssertThrowsError(try copy())
        let link = src.appending(path: "C.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: personal)
        XCTAssertThrowsError(try copy())
        try fm.removeItem(at: link)
        try Data([1]).write(to: link)
        try Data([1]).write(to: src.appending(path: "D.txt"))
        XCTAssertThrowsError(try copy())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), ["Samples", "mine.txt"])
    }
}
