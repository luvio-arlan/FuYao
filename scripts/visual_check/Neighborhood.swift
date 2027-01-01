import Foundation

/// Pixels are synthetic grayscale fixtures in arbitrary order. The judge
/// remains outside this process. No image data is returned or persisted.
@main struct Neighborhood {
    enum Failure: Error { case invalid }
    struct Batch: Decodable {
        let width, height, count: Int
        let scale: Double
        let box: [Int]
    }
    struct Result: Encodable {
        let index: Int
        let same: Bool
        let change: String
        let ns: UInt64
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.invalid }
        let b = try JSONDecoder().decode(Batch.self, from: Data(CommandLine.arguments[1].utf8))
        guard (1...4096).contains(b.width), (1...4096).contains(b.height), (2...24).contains(b.count),
              (0.5...4).contains(b.scale), b.box.count == 4,
              b.box.allSatisfy({ (0...4096).contains($0) }) else { throw Failure.invalid }
        let size = b.width*b.height
        let target = CGRect(x: Double(b.box[0])/b.scale, y: Double(b.box[1])/b.scale,
                            width: Double(b.box[2]-b.box[0])/b.scale, height: Double(b.box[3]-b.box[1])/b.scale)
        let window = CGRect(x: 0, y: 0, width: Double(b.width)/b.scale, height: Double(b.height)/b.scale)
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard window.encloses(target), data.count == size*b.count else { throw Failure.invalid }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var base: VisualTiles?
            for i in 0..<b.count {
                let begin = DispatchTime.now().uptimeNanoseconds
                let bytes = UnsafeRawBufferPointer(rebasing: raw[i*size..<(i+1)*size])
                guard let tiles = VisualTiles(bytes, width: b.width, height: b.height, row: b.width,
                                              channels: 1, bounds: window) else { throw Failure.invalid }
                guard let prev = base else { base = tiles; continue }
                let change = prev.check(tiles, around: target)
                let ns = DispatchTime.now().uptimeNanoseconds - begin
                let item = Result(index: i, same: prev == tiles, change: String(describing: change), ns: ns)
                print(String(decoding: try JSONEncoder().encode(item), as: UTF8.self))
            }
        }
    }
}
