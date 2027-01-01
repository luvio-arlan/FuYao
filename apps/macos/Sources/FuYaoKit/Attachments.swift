import Foundation

/// One user selection is one batch. Reading and decoding run off the main
/// actor, one file at a time. Only a complete batch can reach the task router.
@MainActor
final class AttachmentBatch {
    let worker: Task<[MaterialFile], Error>
    var request: (text: String, source: String)?

    let announce: Bool
    init(current: [MaterialFile], announce: Bool, select: @escaping @MainActor () async throws -> [URL]) {
        self.announce = announce
        worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let urls = try await select()
            try Task.checkCancellation()
            guard !urls.isEmpty else {
                throw Brain.Refusal(text: L("请先在访达里选中文件。", "Select files in Finder first."))
            }
            var seen = Set(current.map(\.url))
            var remaining = 64 * 1024 * 1024 - current.reduce(0, { $0 + $1.text.utf8.count })
            var files = [MaterialFile]()
            let limit = Brain.Refusal(text: L("附件太多了，分几次添加。一次最多 128 份、64 MB。", "Try a smaller batch. Attach up to 128 files and 64 MB of decoded text."))
            for url in urls where seen.insert(url).inserted {
                guard seen.count <= 128 else { throw limit }
                try Task.checkCancellation()
                try autoreleasepool {
                    let item = try MaterialFile(url: url)
                    remaining -= item.text.utf8.count
                    guard remaining >= 0 else { throw limit }
                    files.append(item)
                }
            }
            try Task.checkCancellation()
            return files
        }
    }

    deinit { worker.cancel() }
}

extension TaskEngine {
    public var importing: Bool { attachmentBatch != nil }

    /// Admit a drop synchronously, then return control to AppKit immediately.
    /// Existing materials are preserved on error, cancellation or a reset.
    @discardableResult
    public func attach(_ urls: [URL], announce: Bool = false) -> Bool {
        guard !urls.isEmpty else { return false }
        return importBatch(announce: announce) { urls }
    }

    public var canStartSample: Bool {
        !busy && !hearing && !speaking && !micActive && interaction == .auto && scopeLock == nil &&
            !textOnly && materials.isEmpty && consent == nil && confirmation == nil && question == nil &&
            (idle || notice?.offersSample != nil)
    }

    @discardableResult public func startSample(_ sample: Sample) -> Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        return startSample(sample, resources: resources, scratch: FileManager.default.temporaryDirectory)
    }

    func startSample(_ sample: Sample, resources: URL, scratch: URL) -> Bool {
        guard canStartSample, idle || notice?.offersSample == sample else { return false }
        let english = AppLanguage.usesEnglish
        return importBatch(announce: false, sample: sample) {
            try await Self.prepareSample(sample, english: english, resources: resources, scratch: scratch)
        }
    }

    @concurrent nonisolated private static func prepareSample(_ sample: Sample, english: Bool, resources: URL, scratch: URL) async throws -> [URL] {
        try sample.copyFiles(english: english, resources: resources, scratch: scratch)
    }

    /// 按钮的含义固定。直接交给本机报表引擎，不走访达、模型或桌面动作。
    private func runSample(_ sample: Sample) {
        transcript = sample == .quotes ?
            L("把这三份供应商报价放到一张表里，按单价排", "Compare the supplier quotes by unit price") :
            L("把会议记录里的待办合到一份新文稿", "Extract action items from the meeting notes")
        begin(transcript, source: "keyboard")
        renderOffice(sample == .quotes ? .quotes(QuoteLens(), []) : .todos(TodoLens()), save: true)
    }

    /// Defer the entire utterance until the Finder batch has been imported.
    /// A second utterance replaces it. Never replay a mixed instruction that
    /// might already have changed something outside the report.
    func importForReport(_ parsed: Parsed, text: String, source: String, inFinder: Bool) -> Bool {
        guard inFinder, interaction == .auto, materials.isEmpty, parsed.unresolved.isEmpty,
              parsed.commands.contains(where: { $0 == .quotes || $0 == .todos }),
              parsed.commands.allSatisfy({ command in
                  switch command {
                  case .quotes, .todos, .quoteLens, .todoLens, .fact: true
                  default: false
                  }
              }), importBatch(announce: false, select: selectedFiles) else { return false }
        attachmentBatch?.request = (text, source)
        return true
    }

    private func importBatch(announce: Bool, sample: Sample? = nil, select: @escaping @MainActor () async throws -> [URL]) -> Bool {
        guard !busy, confirmation == nil, consent == nil else { return false }
        let batch = AttachmentBatch(current: materials, announce: announce, select: select)
        attachmentBatch = batch
        notice = nil
        let started = Ledger.now
        Task { [weak self, weak batch, worker = batch.worker] in
            let result = await worker.result
            guard let self, let batch, batch === attachmentBatch else { return }
            attachmentBatch = nil
            switch result {
            case .success(let additions):
                ledger.log("documents_loaded", ["count": additions.count, "ms": Ledger.now - started])
                materials.append(contentsOf: additions)
                if let request = batch.request {
                    submit(request.text, source: request.source)
                } else if let sample {
                    runSample(sample)
                } else {
                    if batch.announce { describeAttachments(spoken: micLive) }
                }
            case .failure(let error):
                notice = Notice(kind: .attention, text: error.localizedDescription)
                if batch.announce || batch.request?.source == "voice", micLive {
                    voice.say(L("有文件没读到，所以还没开始。", "I couldn’t read all the files. The task hasn’t started."))
                }
            }
        }
        return true
    }

    func cancelImport() {
        attachmentBatch?.worker.cancel()
        attachmentBatch = nil
    }

    func queueForImport(_ text: String, source: String) {
        guard let batch = attachmentBatch else { return }
        let p = Skills.parse(VoiceInput.command(text), context)
        if p.commands == [.stop] && p.unresolved.isEmpty {
            stop()
        } else if p.commands == [.guide(.newTask)] && p.unresolved.isEmpty {
            reset()
        } else {
            // A correction supersedes the queued utterance. It can never run
            // after a cancellation or acquire a different set of files.
            batch.request = (text, source)
        }
    }
}

extension TaskEngine {
    func manageAttachments(_ mode: Guide, spoken: Bool) {
        func reply(_ line: String, kind: Notice.Kind = .info) {
            notice = Notice(kind: kind, text: line)
            if spoken, micLive { voice.say(line) }
        }
        switch mode {
        case .chooseFiles:
            onGuide(.chooseFiles)
        case .selectedFiles:
            if !importBatch(announce: true, select: selectedFiles) {
                reply(L("请等当前操作结束再添加文件。", "Wait for the current action to finish before adding files."), kind: .ask)
            }
        case .listFiles:
            describeAttachments(spoken: spoken)
        case .detachLast, .detachAll:
            guard let last = materials.last else {
                reply(L("还没有附件。", "No files attached."))
                return
            }
            if mode == .detachLast { remove(last) }
            else { materials.removeAll(); clearResult() }
            onGuide(.listFiles)
            reply(materials.isEmpty ? L("附件已移除，原文件已保留。", "Files detached. Originals kept.")
                  : L("已移除最后一个附件，还剩 \(materials.count) 份。", "Last file detached. \(materials.count) remaining."))
        default: break
        }
    }

    fileprivate func describeAttachments(spoken: Bool) {
        onGuide(.listFiles)
        let count = materials.count
        let line = count == 0 ? L("还没有附件。", "No files attached.")
            : L("已添加 \(count) 份文件。", count == 1 ? "1 file attached." : "\(count) files attached.")
        notice = Notice(text: line)
        if spoken, micLive {
            let names = materials.prefix(3).map { String($0.name.prefix(22)) }.joined(separator: L("、", ", "))
            voice.say(line + (names.isEmpty ? "" : " " + names))
        }
    }
}
