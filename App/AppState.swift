import Foundation
import AppKit
import AVFoundation
import ServiceManagement
import Combine

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var config = AppConfig.load()
    @Published private(set) var session: RecordingSession?
    @Published private(set) var activeApps: [String] = []
    @Published private(set) var processingStatus: String?
    @Published private(set) var lastFolder: URL?
    @Published private(set) var pendingCount = 0
    @Published private(set) var lastError: String?
    @Published var now = Date()
    @Published var downloadProgress: Double? = nil
    @Published var needsOnboarding: Bool

    private var timer: Timer?
    private var releasedAt: Date?
    private var suppressUntilRelease = false
    private var policy = AutoRecordPolicy.State()
    private var queue: [URL] = []
    private var working = false
    private var started = false

    init() {
        needsOnboarding = !AppConfig.load().consentAccepted
    }

    var isRecording: Bool { session != nil }
    var menuIcon: String {
        if isRecording { return "IconRecord" }
        if processingStatus != nil { return "IconWork" }
        return config.autoRecord ? "IconIdle" : "IconOff"
    }

    func start() {
        guard !started else { return }
        started = true
        Paths.ensure()
        recoverInterrupted()
        AVCaptureDevice.requestAccess(for: .audio) { ok in Log.info("microphone permission: \(ok)") }
        Notifier.requestPermission()
        refreshPending()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        Log.info("AeroOfflineRecorder started")
    }

    func acceptConsent() {
        config.consentAccepted = true
        saveConfig()
        needsOnboarding = false
        start()
    }

    private func recoverInterrupted() {
        for d in (try? FileManager.default.contentsOfDirectory(at: Paths.recordings, includingPropertiesForKeys: nil)) ?? [] {
            if var m = RecordingMeta.load(d), m.status == .recording {
                m.status = .recorded; m.endedAt = m.endedAt ?? Date(); m.micPeak = 1; m.systemPeak = 1
                m.lastError = "Запись прервана (приложение закрылось)"; m.save(d)
            }
        }
    }

    private func tick() {
        now = Date()
        let snap = AutoRecordPolicy.snapshot(AudioProcesses.runningInput(), config: config)
        let names = snap.labels
        if names != activeApps {
            activeApps = names
            if !names.isEmpty { Log.info("meeting apps using mic: \(names)") }
        }

        let decision = AutoRecordPolicy.decide(
            isRecording: session != nil,
            manual: session?.meta.manual ?? false,
            state: &policy,
            snapshot: snap,
            now: now,
            graceSeconds: config.graceSeconds,
            elapsed: session?.elapsed ?? 0,
            maxSeconds: config.maxDurationHours * 3600,
            autoRecord: config.autoRecord
        )
        if let s = session, !s.meta.manual, case .hold = decision {
            for name in names where !s.meta.apps.contains(name) { s.meta.apps.append(name) }
        }
        switch decision {
        case .hold, .armRelease:
            break
        case .stop(let reason):
            switch reason {
            case .grace:
                Log.info("meeting ended, stopping after \(Int(session?.elapsed ?? 0))s")
            case .maxDuration:
                Log.info("max duration reached, stopping")
            }
            stopRecording()
        case .start(let next):
            startRecording(apps: next.labels, manual: false)
        case .rotate(let next):
            Log.info("meeting changed, starting a new recording: \(next.labels.joined(separator: ", "))")
            stopRecording()
            startRecording(apps: next.labels, manual: false)
        }
        releasedAt = policy.releasedAt
        suppressUntilRelease = policy.suppressUntilRelease
    }

    func startRecording(apps: [String], manual: Bool) {
        guard session == nil else { return }
        do {
            let s = try RecordingSession(apps: apps, manual: manual)
            s.start()
            session = s
            releasedAt = nil
            lastError = s.warnings.first
            Log.info("recording started (\(manual ? "manual" : "auto")): \(apps) -> \(s.dir.lastPathComponent)")
        } catch {
            lastError = "Не удалось начать запись: \(error)"
            Log.info(lastError!)
        }
    }

    func userStop() {
        AutoRecordPolicy.userDidStop(state: &policy, meetingStillLive: !activeApps.isEmpty)
        stopRecording()
        releasedAt = policy.releasedAt
        suppressUntilRelease = policy.suppressUntilRelease
    }

    func stopRecording() {
        guard let s = session else { return }
        s.stop()
        session = nil
        releasedAt = nil
        enqueue(s.dir)
    }

    func enqueue(_ dir: URL) {
        if !queue.contains(dir) { queue.append(dir) }
        runQueue()
    }

    func retryPending() {
        for d in Pipeline.pendingFolders() { enqueue(d) }
    }

    private func runQueue() {
        guard !working, !queue.isEmpty else { refreshPending(); return }
        working = true
        let dir = queue.removeFirst()
        let cfg = config
        Task {
            let outcome = await Pipeline.process(dir: dir, cfg: cfg) { msg in
                Task { @MainActor in self.processingStatus = msg }
            }
            await MainActor.run {
                switch outcome {
                case .done(let folder): self.lastFolder = folder; self.lastError = nil
                case .failed(let e): self.lastError = e
                case .discarded: break
                }
                self.processingStatus = nil
                self.working = false
                self.runQueue()
            }
        }
    }

    func refreshPending() { pendingCount = Pipeline.pendingFolders().count }

    func saveConfig() { config.save() }

    func openLastFolder() {
        if let f = lastFolder { NSWorkspace.shared.open(f) }
    }

    func openRecordings() {
        Paths.ensure()
        NSWorkspace.shared.open(Paths.recordings)
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { lastError = "Автозапуск: \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }

    var menuImage: NSImage {
        let img = (NSImage(named: menuIcon)?.copy() as? NSImage) ?? NSImage(systemSymbolName: "mic", accessibilityDescription: nil)!
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        img.accessibilityDescription = "AeroOfflineRecorder"
        return img
    }

    var statusLine: String {
        if let s = session {
            let t = Int(now.timeIntervalSince(s.meta.startedAt))
            let src = s.meta.manual ? "вручную" : (s.meta.apps.joined(separator: ", "))
            var line = String(format: "● Идёт запись (%@) %02d:%02d", src, t / 60, t % 60)
            if let r = releasedAt, !s.meta.manual {
                line += " · остановлю через \(max(0, Int(config.graceSeconds - now.timeIntervalSince(r)))) с"
            }
            return line
        }
        if let p = processingStatus { return p }
        if suppressUntilRelease { return "Пауза до конца текущего звонка" }
        return config.autoRecord ? "Жду начала встречи" : "Автозапись выключена"
    }

    func downloadSelectedModel() async {
        let cfg = config
        await MainActor.run { downloadProgress = 0 }
        do {
            _ = try await Transcriber.ensureModel(cfg) { [weak self] _, frac in
                Task { @MainActor in self?.downloadProgress = frac }
            }
            if cfg.useVAD {
                try await Transcriber.ensureVAD(cfg) { [weak self] _, frac in
                    Task { @MainActor in self?.downloadProgress = frac }
                }
            }
            await MainActor.run { downloadProgress = 1; lastError = nil }
        } catch {
            await MainActor.run {
                lastError = "Не удалось скачать модель: \(error)"
                downloadProgress = nil
            }
        }
    }
}
