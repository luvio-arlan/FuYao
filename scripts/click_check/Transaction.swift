// Headless fixture driver. Use the production verifier for every prefix.
import Foundation

@main
enum TransactionProbe {
    struct Request: Decodable {
        let before: FormSnapshot
        let live: FormSnapshot
        let changes: [FormChange]
        let completed: Int
        let undoFrom: FormSnapshot?
    }

    static func main() throws {
        while let line = readLine() {
            let r = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
            var t = FormTransaction(before: r.before, changes: r.changes)
            if let undoFrom = r.undoFrom { t = t?.reversing(after: undoFrom) }
            let result = ["ready": t?.ready(r.live, completed: r.completed) == true,
                          "saved": t?.saved(r.live) == true]
            var data = try JSONEncoder().encode(result)
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }
}
