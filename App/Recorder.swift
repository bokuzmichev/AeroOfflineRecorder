import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

/// Converts incoming buffers of any format to 16 kHz mono and writes a WAV file (what whisper wants).
final class TrackWriter {
    let url: URL
    private let outFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let lock = NSLock()
    private(set) var firstBufferAt: Date?
    private(set) var framesWritten: AVAudioFramePosition = 0
    private(set) var peak: Float = 0

    init(url: URL) throws {
        self.url = url
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let file, buffer.frameLength > 0 else { return }
        if firstBufferAt == nil { firstBufferAt = Date() }
        else if let first = firstBufferAt {
            // Fill gaps > 1 s (device switch, tap rebuild) with silence to keep the timeline aligned.
            let expected = AVAudioFramePosition(Date().timeIntervalSince(first) * 16_000)
            let gap = expected - framesWritten - AVAudioFramePosition(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate)
            if gap > 16_000, let silence = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(gap)) {
                silence.frameLength = AVAudioFrameCount(gap)
                silence.floatChannelData?[0].update(repeating: 0, count: Int(gap))
                try? file.write(from: silence)
                framesWritten += gap
            }
        }
        if converter == nil || converterInput != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
            converter?.downmix = true
            converterInput = buffer.format
        }
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        _ = converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        if out.frameLength > 0 {
            if let d = out.floatChannelData?[0] {
                for i in stride(from: 0, to: Int(out.frameLength), by: 16) { peak = max(peak, abs(d[i])) }
            }
            try? file.write(from: out)
            framesWritten += AVAudioFramePosition(out.frameLength)
        }
    }

    func close() { lock.lock(); file = nil; lock.unlock() }
    var duration: Double { Double(framesWritten) / 16_000 }
}

/// Microphone capture through AVAudioEngine; survives device changes (e.g. AirPods connected mid-call).
final class MicCapture {
    private var engine = AVAudioEngine()
    private let writer: TrackWriter
    private var observer: NSObjectProtocol?

    init(writer: TrackWriter) { self.writer = writer }

    func start() throws {
        try startEngine()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Log.info("mic: audio configuration changed, restarting engine")
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.engine = AVAudioEngine()
            try? self.startEngine()
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw CAError(status: -1, what: "Микрофон недоступен (нет разрешения или устройства)")
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            self?.writer.append(buf)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writer.close()
    }
}

/// System audio (everything played by other apps = собеседники) via a Core Audio process tap (macOS 14.2+).
/// First use triggers the «System Audio Recording» permission prompt.
///
/// Robustness (bug 2026-11-09: silent track while AirPods were the output):
///  * mode A: private aggregate device that contains ONLY the tap (no dependency on the output device);
///  * mode B (fallback): aggregate with the current default output device as clock + the tap;
///  * watchdog: if no IO callbacks for 3 s, tear down and rebuild (alternating modes);
///  * rebuild when the default output device changes (headphones connected, Zoom switching devices).
final class SystemAudioTap {
    private let writer: TrackWriter
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "system-audio-tap", qos: .userInitiated)
    private let control = DispatchQueue(label: "system-audio-tap-control")
    private var watchdog: DispatchSourceTimer?
    private var lastCallbacks = 0
    private var stalledSeconds = 0
    private var useOutputClock = false
    private var running = false
    private var listener: AudioObjectPropertyListenerBlock?

    final class Stats: @unchecked Sendable {
        var callbacks = 0, nilBuffers = 0, emptyBuffers = 0, rebuilds = 0
        var firstLayout = ""
        var summary: String { "callbacks \(callbacks), nil \(nilBuffers), empty \(emptyBuffers), rebuilds \(rebuilds), first: \(firstLayout)" }
    }
    let stats = Stats()

    init(writer: TrackWriter) { self.writer = writer }

    func start() throws {
        try control.sync { try build() }
        running = true
        startWatchdog()
        listenForOutputChanges()
    }

    private func build() throws {
        var exclude: [AudioObjectID] = []
        if let me = CA.processObject(for: getpid()) { exclude.append(me) }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "AeroOfflineRecorder tap"

        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else { throw CAError(status: err, what: "AudioHardwareCreateProcessTap") }

        var aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AeroOfflineRecorder-Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var clockName = "tap only"
        if useOutputClock, let outputID = try? CA.defaultOutputDevice(),
           let outputUID = CA.string(outputID, kAudioDevicePropertyDeviceUID) {
            aggDesc[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggDesc[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
            clockName = "output \(outputUID)"
        } else {
            aggDesc[kAudioAggregateDeviceSubDeviceListKey] = [[String: Any]]()
        }

        guard var asbd = CA.value(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()) else {
            throw CAError(status: -1, what: "tap format")
        }
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw CAError(status: -1, what: "AVAudioFormat") }

        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggregateID)
        guard err == noErr else { throw CAError(status: err, what: "AudioHardwareCreateAggregateDevice") }

        let writer = self.writer
        let stats = self.stats
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inInputData, _, _, _ in
            stats.callbacks += 1
            if stats.firstLayout.isEmpty {
                let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                stats.firstLayout = "buffers \(abl.count) " + abl.map { "[ch \($0.mNumberChannels) bytes \($0.mDataByteSize)]" }.joined()
            }
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil) else {
                stats.nilBuffers += 1; return
            }
            if buf.frameLength == 0 { stats.emptyBuffers += 1; return }
            writer.append(buf)
        }
        guard err == noErr else { throw CAError(status: err, what: "AudioDeviceCreateIOProcIDWithBlock") }
        err = AudioDeviceStart(aggregateID, procID)
        guard err == noErr else { throw CAError(status: err, what: "AudioDeviceStart") }
        Log.info("system tap started (\(clockName)): \(Int(asbd.mSampleRate)) Hz, \(asbd.mChannelsPerFrame) ch, interleaved \(format.isInterleaved)")
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            procID = nil
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func rebuild(reason: String, switchMode: Bool) {
        guard running else { return }
        stats.rebuilds += 1
        if switchMode { useOutputClock.toggle() }
        Log.info("system tap rebuild (\(reason)), output clock: \(useOutputClock)")
        teardown()
        do { try build() } catch { Log.info("system tap rebuild failed: \(error)") }
        lastCallbacks = stats.callbacks
        stalledSeconds = 0
    }

    private func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: control)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            if self.stats.callbacks == self.lastCallbacks { self.stalledSeconds += 1 } else { self.stalledSeconds = 0 }
            self.lastCallbacks = self.stats.callbacks
            if self.stalledSeconds >= 3 { self.rebuild(reason: "no audio callbacks for 3 s", switchMode: true) }
        }
        t.resume()
        watchdog = t
    }

    private func listenForOutputChanges() {
        var a = CA.addr(kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.control.asyncAfter(deadline: .now() + 0.7) { self?.rebuild(reason: "default output changed", switchMode: false) }
        }
        listener = block
        AudioObjectAddPropertyListenerBlock(CA.system, &a, control, block)
    }

    func stop() {
        control.sync {
            running = false
            watchdog?.cancel(); watchdog = nil
            if let listener {
                var a = CA.addr(kAudioHardwarePropertyDefaultOutputDevice)
                AudioObjectRemovePropertyListenerBlock(CA.system, &a, control, listener)
                self.listener = nil
            }
            Log.info("system tap stats: \(stats.summary)")
            teardown()
        }
        writer.close()
    }
}

/// Metadata stored next to the audio of every recording (recordings/<timestamp>/meta.json).
struct RecordingMeta: Codable {
    enum Status: String, Codable { case recording, recorded, transcribed, done, failed, discarded }
    var startedAt: Date
    var endedAt: Date?
    var apps: [String]
    var manual: Bool
    var micOffset: Double = 0
    var systemOffset: Double = 0
    var micPeak: Float = 0
    var systemPeak: Float = 0
    var status: Status = .recording
    var lastError: String?

    static func load(_ dir: URL) -> RecordingMeta? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(RecordingMeta.self, from: d)
    }
    func save(_ dir: URL) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
    }
}

/// One recording session = two tracks in their own folder.
final class RecordingSession {
    let dir: URL
    var meta: RecordingMeta
    private let micWriter: TrackWriter
    private let sysWriter: TrackWriter
    private var mic: MicCapture?
    private var tap: SystemAudioTap?
    private(set) var warnings: [String] = []

    static func folderName(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; return f.string(from: d)
    }

    init(apps: [String], manual: Bool, root: URL = Paths.recordings) throws {
        let now = Date()
        dir = root.appendingPathComponent(Self.folderName(now), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        meta = RecordingMeta(startedAt: now, apps: apps, manual: manual)
        micWriter = try TrackWriter(url: dir.appendingPathComponent("mic.wav"))
        sysWriter = try TrackWriter(url: dir.appendingPathComponent("system.wav"))
        meta.save(dir)
    }

    func start() {
        let t = SystemAudioTap(writer: sysWriter)
        do { try t.start(); tap = t } catch {
            warnings.append("Системный звук не пишется: \(error)"); Log.info("system tap error: \(error)")
        }
        let m = MicCapture(writer: micWriter)
        do { try m.start(); mic = m } catch {
            warnings.append("Микрофон не пишется: \(error)"); Log.info("mic error: \(error)")
        }
    }

    func stop() {
        mic?.stop(); tap?.stop()
        micWriter.close(); sysWriter.close()
        meta.endedAt = Date()
        if let f = micWriter.firstBufferAt { meta.micOffset = max(0, f.timeIntervalSince(meta.startedAt)) }
        if let f = sysWriter.firstBufferAt { meta.systemOffset = max(0, f.timeIntervalSince(meta.startedAt)) }
        meta.micPeak = micWriter.peak
        meta.systemPeak = sysWriter.peak
        meta.status = .recorded
        meta.save(dir)
        Log.info("recording stopped: \(dir.lastPathComponent) mic \(Int(micWriter.duration))s peak \(micWriter.peak), system \(Int(sysWriter.duration))s peak \(sysWriter.peak)")
    }

    var elapsed: TimeInterval { Date().timeIntervalSince(meta.startedAt) }
}
