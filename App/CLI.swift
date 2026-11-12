import Foundation
import AVFoundation

/// Command-line test modes (run the binary inside the .app):
///   AeroOfflineRecorder --list-audio
///   AeroOfflineRecorder --transcribe <system.wav> [--mic <mic.wav>]
///   AeroOfflineRecorder --mix-test <dir>
///   AeroOfflineRecorder --process <recording dir>
///   AeroOfflineRecorder --record-test <seconds>
enum CLI {
    static func run(_ args: [String]) -> Int32 {
        Log.echoToStdout = true
        final class Box: @unchecked Sendable { var code: Int32 = 0 }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do { try await dispatch(args) } catch { print("ERROR: \(error)"); box.code = 1 }
            sem.signal()
        }
        while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        return box.code
    }

    static func value(_ args: [String], _ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func dispatch(_ args: [String]) async throws {
        let cfg = AppConfig.load()
        switch args[0] {
        case "--list-audio":
            for p in AudioProcesses.all() { print("pid \(p.pid)\tin=\(p.input)\tout=\(p.output)\t\(p.bundleId)") }
            print("input now: \(AudioProcesses.runningInput().map { "\($0.bundleId) [\($0.rawBundleId)]" })")
            print("meeting apps: \(MeetingApps.activeMeetingApps(config: cfg))")

        case "--transcribe":
            let sys = URL(fileURLWithPath: args[1])
            let micSegs: [Segment]
            if let m = value(args, "--mic") {
                micSegs = try await Transcriber.transcribe(wav: URL(fileURLWithPath: m), speaker: "Я", offset: 0, cfg: cfg)
            } else { micSegs = [] }
            let sysSegs = try await Transcriber.transcribe(wav: sys, speaker: "Собеседник", offset: 0, cfg: cfg)
            let merged = TranscriptMerger.merge(mic: micSegs, system: sysSegs)
            print(TranscriptMerger.lines(merged).joined(separator: "\n"))

        case "--mix-test":
            let dir = URL(fileURLWithPath: args[1])
            let meta = RecordingMeta.load(dir) ?? RecordingMeta(startedAt: Date(), apps: [], manual: true)
            try await AudioMixer.mix(dir: dir, meta: meta, to: dir.appendingPathComponent("audio.m4a"))
            print("ok: \(dir.appendingPathComponent("audio.m4a").path)")

        case "--process":
            let out = await Pipeline.process(dir: URL(fileURLWithPath: args[1]), cfg: cfg) { print("status: \($0)") }
            print("outcome: \(out)")

        case "--record-test":
            let secs = Double(args.count > 1 ? args[1] : "10") ?? 10
            let s = try RecordingSession(apps: ["тест"], manual: true, root: Paths.support.appendingPathComponent("test", isDirectory: true))
            s.start()
            print("warnings: \(s.warnings)")
            try await Task.sleep(nanoseconds: UInt64(secs * 1e9))
            s.stop()
            Log.info("record-test saved: \(s.dir.path) micPeak \(s.meta.micPeak) systemPeak \(s.meta.systemPeak) warnings \(s.warnings)")

        default:
            print("unknown command \(args[0])")
        }
    }
}
