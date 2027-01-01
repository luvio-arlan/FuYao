import Foundation

/// Two passes. Choose a crop from the first recognition alone, then
/// evaluate text from a later exposure without access to the answer key.
private struct Line: Decodable {
    let text: String
    let box: [Int] // absolute pixels, x0 y0 x1 y1
    let score: Float

    func word(in pixels: CGSize, scale: Double) throws -> VisualWord {
        guard box.count == 4, box[0] >= 0, box[1] >= 0, Double(box[2]) <= pixels.width,
              Double(box[3]) <= pixels.height, box[0] < box[2], box[1] < box[3],
              (0...1).contains(score) else { throw Probe.Invalid.line }
        let rect = CGRect(x: Double(box[0])/scale, y: Double(box[1])/scale,
                          width: Double(box[2] - box[0])/scale, height: Double(box[3] - box[1])/scale)
        return VisualWord(text: text, rect: rect, id: 1, confidence: score)
    }
}

private struct Input: Decodable {
    let id, width, height: Int
    let scale: Double
    let anchor: Line
    let lines: [Line]?
}

private struct Result: Encodable {
    let id: Int
    let crop: [Int]
    let accepted: Bool?
}

@main struct Probe {
    enum Invalid: Error { case geometry, line }

    static func main() throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        while let data = readLine() {
            let input = try decoder.decode(Input.self, from: Data(data.utf8))
            guard (2...16384).contains(input.width), (2...16384).contains(input.height),
                  (0.5...4).contains(input.scale) else { throw Invalid.geometry }
            let size = CGSize(width: input.width, height: input.height)
            let window = CGRect(x: 0, y: 0, width: size.width/input.scale, height: size.height/input.scale)
            let original = try input.anchor.word(in: size, scale: input.scale)
            guard let area = VisualRegion(window: window, pixels: size, target: original.rect) else {
                throw Invalid.geometry
            }
            let accepted = try input.lines.map { lines in
                let words = try lines.map { try $0.word(in: size, scale: input.scale) }
                return original.present(at: original.center, among: words, window: 1, bounds: window, masks: [])
            }
            let r = area.crop
            let result = Result(id: input.id, crop: [r.minX, r.minY, r.width, r.height].map(Int.init),
                                accepted: accepted)
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        }
    }
}
