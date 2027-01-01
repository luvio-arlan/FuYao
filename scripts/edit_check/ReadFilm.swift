import Foundation

/// E11b. Time only decoding-independent work on exactly the same RGB24 data.
/// The trace used for visualization is a separate, instrumented pass.
@main struct ReadFilm {
    enum Failure: Error { case arguments, disagreement }
    static let roles: [ShotRole] = [.opening, .action, .detail, .action, .detail, .closing]

    struct Timing: Encodable {
        let trial, workers, chunk: Int
        let readNS, proposeNS, chooseNS: UInt64
    }

    struct Receipt: Encodable {
        let lane, start, end, completed: Int
        let ns: UInt64
    }

    actor Trace {
        private let started = DispatchTime.now().uptimeNanoseconds
        var entries = [Receipt]()
        func add(_ progress: ShotReaders.Progress) {
            entries.append(Receipt(lane: progress.lane, start: progress.range.lowerBound, end: progress.range.upperBound,
                                   completed: progress.completed, ns: DispatchTime.now().uptimeNanoseconds - started))
        }
    }

    struct Report: Encodable {
        let fps, frames, length: Int
        let roles: [ShotRole]
        let cuts, blocked, deltas: [Int]
        let candidates: Int
        let independent: [Int]
        let selection: ShotSelection?
        let times: [Timing]
        let trace: [Receipt]
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, let fps = Int(args[2]), let length = Int(args[3]),
              let repeats = Int(args[4]), (0...100).contains(repeats) else { throw Failure.arguments }
        let rgb = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let film = try ShotFilm(rgb: rgb, width: 96, height: 54, fps: fps)
        let serial = try await ShotReaders.read(film, workers: 1, chunk: 256)
        let choices = try serial.propose(length: length, roles: roles)
        let selection = try ShotAllocator.choose(choices, slots: roles.count)
        let independent = roles.indices.compactMap { slot in
            choices.max { $0.scores[slot] < $1.scores[slot] }?.id
        }
        let configurations = [(1,256),(1,16),(2,16),(4,16),(8,16),(4,1)]
        var times = [Timing]()
        for trial in 0..<repeats {
            for offset in configurations.indices {
                let (workers,chunk) = configurations[(trial + offset) % configurations.count]
                let start = DispatchTime.now().uptimeNanoseconds
                let map = try await ShotReaders.read(film, workers: workers, chunk: chunk)
                let read = DispatchTime.now().uptimeNanoseconds
                let options = try map.propose(length: length, roles: roles)
                let proposed = DispatchTime.now().uptimeNanoseconds
                let plan = try ShotAllocator.choose(options, slots: roles.count)
                let finished = DispatchTime.now().uptimeNanoseconds
                guard map == serial, options == choices, plan == selection else { throw Failure.disagreement }
                times.append(Timing(trial: trial, workers: workers, chunk: chunk, readNS: read-start,
                                    proposeNS: proposed-read, chooseNS: finished-proposed))
            }
        }
        let trace = Trace()
        let traced = try await ShotReaders.read(film, workers: 4, chunk: 16) { await trace.add($0) }
        guard traced == serial else { throw Failure.disagreement }
        let report = Report(fps: fps, frames: film.count, length: length, roles: roles, cuts: serial.cuts,
                            blocked: serial.blocked, deltas: serial.frames.map(\.delta), candidates: choices.count,
                            independent: independent, selection: selection, times: times, trace: await trace.entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        FileHandle.standardOutput.write(try encoder.encode(report))
    }
}
