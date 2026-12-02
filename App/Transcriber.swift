import Foundation
import AVFoundation

struct Segment: Codable {
    var start: Double
    var end: Double
    var speaker: String
    var text: String
}

/// Downloads a file to a destination, reporting byte progress. Existing complete files are reused.
enum FileDownloader {
    static func download(from url: URL, to dest: URL, expected: Int64 = 0,
                         progress: ((Int64, Int64) -> Void)? = nil) async throws {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: dest.path), let size = attrs[.size] as? Int64 {
            if expected <= 0 && size > 1_000_000 { return }
            if expected > 0 && size == expected { return }
        }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dest.appendingPathExtension("part")
        try? fm.removeItem(at: tmp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = SessionBox(src: url, tmp: tmp, dest: dest, expected: expected, progress: progress, cont: cont)
            box.start()
        }
    }

    private final class SessionBox: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let src: URL
        let tmp: URL
        let dest: URL
        let expected: Int64
        let progress: ((Int64, Int64) -> Void)?
        var cont: CheckedContinuation<Void, Error>?
        var session: URLSession!

        init(src: URL, tmp: URL, dest: URL, expected: Int64,
             progress: ((Int64, Int64) -> Void)?,
             cont: CheckedContinuation<Void, Error>) {
            self.src = src; self.tmp = tmp; self.dest = dest
            self.expected = expected; self.progress = progress; self.cont = cont
            super.init()
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 60
            cfg.timeoutIntervalForResource = 60 * 60 * 6
            session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        }

        func start() {
            session.downloadTask(with: src).resume()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expected
            progress?(totalBytesWritten, total)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                session.invalidateAndCancel()
                cont?.resume(throwing: CAError(status: OSStatus(http.statusCode), what: "download HTTP \(http.statusCode)"))
                cont = nil
                return
            }
            do {
                let fm = FileManager.default
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: location, to: dest)
                session.finishTasksAndInvalidate()
                cont?.resume()
                cont = nil
            } catch {
                session.invalidateAndCancel()
                cont?.resume(throwing: error)
                cont = nil
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                session.invalidateAndCancel()
                cont?.resume(throwing: error)
                cont = nil
            }
        }
    }
}

enum Transcriber {
    static let hallucinations = ["субтитры", "продолжение следует", "спасибо за просмотр", "dimatorzok",
                                 "редактор субтитров", "корректор", "подписывайтесь на канал", "amara.org",
                                 "смотрите продолжение", "до новых встреч"]

    static func ensureModel(_ cfg: AppConfig, progress: ((String, Double?) -> Void)? = nil) async throws -> URL {
        Paths.ensure()
        let url = cfg.model.localURL
        if cfg.model.isDownloaded { return url }
        progress?("Скачиваю модель \(cfg.model.rawValue) (\(cfg.model.sizeLabel))…", 0)
        Log.info("downloading model \(cfg.model.rawValue)")
        try await FileDownloader.download(from: cfg.model.downloadURL, to: url, expected: cfg.model.expectedBytes) { written, total in
            let frac = total > 0 ? Double(written) / Double(total) : 0
            let mb = Double(written) / 1_000_000
            let of = total > 0 ? String(format: " из %.0f", Double(total) / 1_000_000) : ""
            progress?(String(format: "Скачиваю модель \(cfg.model.rawValue)… %.0f%@ МБ", mb, of), frac)
        }
        return url
    }

    static func ensureVAD(_ cfg: AppConfig, progress: ((String, Double?) -> Void)? = nil) async throws {
        let url = cfg.vadModelURL
        if FileManager.default.fileExists(atPath: url.path) { return }
        progress?("Скачиваю модель VAD…", 0)
        try await FileDownloader.download(from: AppConfig.vadDownloadURL, to: url) { written, total in
            let frac = total > 0 ? Double(written) / Double(total) : nil
            progress?("Скачиваю модель VAD…", frac)
        }
    }

    static func transcribe(wav: URL, speaker: String, offset: Double, cfg: AppConfig,
                           progress: ((String, Double?) -> Void)? = nil) async throws -> [Segment] {
        guard cfg.whisperAvailable else {
            throw CAError(status: -1, what: "whisper-cli не найден. Переустановите приложение из .dmg.")
        }
        let model = try await ensureModel(cfg, progress: progress)
        if cfg.useVAD { try? await ensureVAD(cfg, progress: progress) }
        let outBase = wav.deletingPathExtension().path + ".whisper"
        var args = ["-m", model.path, "-f", wav.path, "-l", cfg.language, "-oj", "-of", outBase,
                    "-t", String(cfg.threads), "-np", "-sns", "-mc", "64"]
        if cfg.useVAD, FileManager.default.fileExists(atPath: cfg.vadModelURL.path) {
            args += ["--vad", "-vm", cfg.vadModelURL.path]
        }
        let started = Date()
        let status = try await run(cfg.whisperExecutable, args)
        guard status == 0 else { throw CAError(status: OSStatus(status), what: "whisper-cli") }
        Log.info("whisper \(wav.lastPathComponent): \(Int(Date().timeIntervalSince(started)))s")
        let data = try Data(contentsOf: URL(fileURLWithPath: outBase + ".json"))
        return parse(data, speaker: speaker, offset: offset)
    }

    static func parse(_ data: Data, speaker: String, offset: Double) -> [Segment] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["transcription"] as? [[String: Any]] else { return [] }
        var segs: [Segment] = []
        for it in items {
            let text = ((it["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let off = it["offsets"] as? [String: Any]
            let from = Double((off?["from"] as? NSNumber)?.intValue ?? 0) / 1000
            let to = Double((off?["to"] as? NSNumber)?.intValue ?? 0) / 1000
            if isHallucination(text) { continue }
            segs.append(Segment(start: from + offset, end: to + offset, speaker: speaker, text: text))
        }
        return segs
    }

    static func isHallucination(_ t: String) -> Bool {
        let l = t.lowercased()
        if l.count < 60, hallucinations.contains(where: { l.contains($0) }) { return true }
        let stripped = l.filter { $0.isLetter }
        return stripped.isEmpty
    }

    static func run(_ exe: String, _ args: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let errPipe = Pipe()
            p.standardOutput = FileHandle.nullDevice
            p.standardError = errPipe
            p.terminationHandler = { proc in
                let e = errPipe.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus != 0, let s = String(data: e.suffix(2000), encoding: .utf8) {
                    Log.info("whisper stderr: \(s)")
                }
                cont.resume(returning: proc.terminationStatus)
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}

enum TranscriptMerger {
    static func merge(mic: [Segment], system: [Segment]) -> [Segment] {
        let filteredMic = mic.filter { m in
            !system.contains { s in overlaps(m, s) && similarity(m.text, s.text) > 0.6 }
        }
        let all = (filteredMic + system).sorted { $0.start < $1.start }
        var out: [Segment] = []
        for s in all {
            if var last = out.last, last.speaker == s.speaker, s.start - last.end < 2.0, last.text.count < 600 {
                last.text += " " + s.text
                last.end = max(last.end, s.end)
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }

    static func overlaps(_ a: Segment, _ b: Segment) -> Bool { a.start < b.end + 1 && b.start < a.end + 1 }

    static func similarity(_ a: String, _ b: String) -> Double {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
        }
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        return Double(wa.intersection(wb).count) / Double(min(wa.count, wb.count))
    }

    static func stamp(_ t: Double) -> String { TranscriptFormat.elapsed(t) }

    static func lines(_ segs: [Segment], startedAt: Date? = nil) -> [String] {
        segs.map { "\(TranscriptFormat.bracket(elapsed: $0.start, startedAt: startedAt)) **\($0.speaker):** \(sanitize($0.text))" }
    }

    static func sanitize(_ t: String) -> String {
        t.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
         .replacingOccurrences(of: "\n", with: " ")
    }

    static func plainText(_ segs: [Segment], startedAt: Date? = nil) -> String {
        segs.map { "\(TranscriptFormat.bracket(elapsed: $0.start, startedAt: startedAt)) \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
}

enum AudioMixer {
    static func mix(dir: URL, meta: RecordingMeta, to out: URL) async throws {
        let comp = AVMutableComposition()
        for (name, offset) in [("mic.wav", meta.micOffset), ("system.wav", meta.systemOffset)] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let asset = AVURLAsset(url: url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let dur = try await asset.load(.duration)
            guard dur.seconds > 0.1 else { continue }
            let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try track?.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: src,
                                       at: CMTime(seconds: offset, preferredTimescale: 1000))
        }
        guard !comp.tracks.isEmpty else { throw CAError(status: -1, what: "no audio to mix") }
        try? FileManager.default.removeItem(at: out)
        guard let exp = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw CAError(status: -1, what: "AVAssetExportSession")
        }
        exp.outputURL = out
        exp.outputFileType = .m4a
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            exp.exportAsynchronously { c.resume() }
        }
        if exp.status != .completed { throw exp.error ?? CAError(status: -1, what: "export") }
    }
}
