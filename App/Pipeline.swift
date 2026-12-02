import Foundation
import UserNotifications
import AppKit

enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            Log.info("notifications permission: \(ok) \(err.map { "\($0)" } ?? "")")
        }
    }

    /// `folder` is opened in Finder when the user clicks the notification.
    static func post(title: String, body: String, folder: URL?) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if let folder { c.userInfo = ["folder": folder.path] }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in if let err { Log.info("notification error: \(err)") } }
    }
}

/// Post-recording processing: mix → transcribe both tracks → merge → write .md → notification.
enum Pipeline {
    enum Outcome { case discarded, done(folder: URL), failed(String) }

    static func process(dir: URL, cfg: AppConfig, status: @escaping (String) -> Void) async -> Outcome {
        guard var meta = RecordingMeta.load(dir) else { return .failed("нет meta.json") }
        let duration = (meta.endedAt ?? Date()).timeIntervalSince(meta.startedAt)
        if !meta.manual, duration < cfg.minDurationSeconds, meta.status == .recorded {
            Log.info("discarding short recording \(dir.lastPathComponent) (\(Int(duration))s)")
            try? FileManager.default.removeItem(at: dir)
            return .discarded
        }
        do {
            let fm = FileManager.default
            let micURL = dir.appendingPathComponent("mic.wav")
            let sysURL = dir.appendingPathComponent("system.wav")
            let audioURL = dir.appendingPathComponent("audio.m4a")
            let transcriptURL = dir.appendingPathComponent("transcript.md")
            let segmentsURL = dir.appendingPathComponent("segments.json")

            if !fm.fileExists(atPath: audioURL.path) {
                status("Сохраняю аудио…")
                try await AudioMixer.mix(dir: dir, meta: meta, to: audioURL)
            }

            var segments: [Segment]
            var notes: [String] = []
            if let d = try? Data(contentsOf: segmentsURL), let s = try? JSONDecoder().decode([Segment].self, from: d) {
                segments = s
            } else {
                var mic: [Segment] = [], sys: [Segment] = []
                if fm.fileExists(atPath: micURL.path), meta.micPeak > 0.001 {
                    status("Расшифровываю: Я…")
                    mic = try await Transcriber.transcribe(wav: micURL, speaker: "Я", offset: meta.micOffset, cfg: cfg) { msg, _ in
                        status(msg)
                    }
                } else { notes.append("микрофон был без звука") }
                if fm.fileExists(atPath: sysURL.path), meta.systemPeak > 0.001 {
                    status("Расшифровываю: Собеседник…")
                    sys = try await Transcriber.transcribe(wav: sysURL, speaker: "Собеседник", offset: meta.systemOffset, cfg: cfg) { msg, _ in
                        status(msg)
                    }
                } else { notes.append("системный звук был без звука — проверьте разрешение «Запись системного звука»") }
                segments = TranscriptMerger.merge(mic: mic, system: sys)
                try JSONEncoder().encode(segments).write(to: segmentsURL)
                var md = "# \(RecordingTitle.make(meta.startedAt))\n\n"
                md += "Источник: \(meta.apps.isEmpty ? "вручную" : meta.apps.joined(separator: ", "))\n"
                md += "Расшифровано локально (whisper \(cfg.model.rawValue)).\n"
                if !notes.isEmpty { md += notes.joined(separator: "; ") + "\n" }
                md += "\n" + TranscriptMerger.plainText(segments, startedAt: meta.startedAt) + "\n"
                try md.write(to: transcriptURL, atomically: true, encoding: .utf8)
                meta.status = .transcribed; meta.save(dir)
            }

            if !fm.fileExists(atPath: transcriptURL.path) {
                var md = "# \(RecordingTitle.make(meta.startedAt))\n\n"
                md += TranscriptMerger.plainText(segments, startedAt: meta.startedAt) + "\n"
                try md.write(to: transcriptURL, atomically: true, encoding: .utf8)
            }

            if !cfg.keepWav { try? fm.removeItem(at: micURL); try? fm.removeItem(at: sysURL) }
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".whisper.json") {
                try? fm.removeItem(at: dir.appendingPathComponent(f))
            }
            meta.status = .done; meta.lastError = notes.isEmpty ? nil : notes.joined(separator: "; ")
            meta.save(dir)
            Notifier.post(title: "Расшифровка готова",
                          body: RecordingTitle.make(meta.startedAt) + " — нажмите, чтобы открыть папку",
                          folder: dir)
            Log.info("done: \(dir.lastPathComponent)")
            return .done(folder: dir)
        } catch {
            meta.status = .failed; meta.lastError = "\(error)"; meta.save(dir)
            Log.info("pipeline failed for \(dir.lastPathComponent): \(error)")
            Notifier.post(title: "Не удалось обработать запись", body: "\(error)".prefix(200) + "", folder: dir)
            return .failed("\(error)")
        }
    }

    static func pendingFolders() -> [URL] {
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(at: Paths.recordings, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        return dirs.filter { d in
            guard let m = RecordingMeta.load(d) else { return false }
            return [.recorded, .transcribed, .failed].contains(m.status)
        }
    }
}
