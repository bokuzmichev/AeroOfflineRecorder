import Foundation

/// App support (config, log, models) and the user-visible recordings folder.
enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AeroOfflineRecorder", isDirectory: true)
    }()
    static let recordings: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("AeroOfflineRecorder", isDirectory: true)
    }()
    static var models: URL { support.appendingPathComponent("models", isDirectory: true) }
    static var config: URL { support.appendingPathComponent("config.json") }
    static var log: URL { support.appendingPathComponent("AeroOfflineRecorder.log") }

    static func ensure() {
        let fm = FileManager.default
        for dir in [support, recordings, models] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
    }

    /// whisper-cli shipped inside the .app (Contents/Helpers/whisper-cli).
    static var bundledWhisper: String? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli").path,
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/whisper-cli").path,
            Bundle.main.path(forResource: "whisper-cli", ofType: nil)
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum WhisperModel: String, Codable, CaseIterable, Identifiable {
    case small = "small"
    case medium = "medium"
    case largeV3Turbo = "large-v3-turbo"
    case largeV3 = "large-v3"
    var id: String { rawValue }
    var fileName: String { "ggml-\(rawValue).bin" }
    /// Official ggml sizes from ggerganov/whisper.cpp, used to skip a re-download and to show progress.
    var expectedBytes: Int64 {
        switch self {
        case .small: return 487_601_967
        case .medium: return 1_533_763_059
        case .largeV3Turbo: return 1_624_555_275
        case .largeV3: return 3_095_033_483
        }
    }
    var sizeLabel: String {
        switch self {
        case .small: return "≈ 466 МБ"
        case .medium: return "≈ 1,5 ГБ"
        case .largeV3Turbo: return "≈ 1,6 ГБ"
        case .largeV3: return "≈ 3,1 ГБ"
        }
    }
    var title: String {
        switch self {
        case .small: return "small — быстрее, менее точно (\(sizeLabel))"
        case .medium: return "medium — баланс скорости и качества (\(sizeLabel))"
        case .largeV3Turbo: return "large-v3-turbo — рекомендуется (\(sizeLabel))"
        case .largeV3: return "large-v3 — точнее, медленнее (\(sizeLabel))"
        }
    }
    var downloadURL: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")! }
    var localURL: URL { Paths.models.appendingPathComponent(fileName) }
    var isDownloaded: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path),
              let size = attrs[.size] as? Int64 else { return false }
        // Accept a complete-looking file (exact size when known, or at least 1 MB if the host reports 0).
        return expectedBytes > 0 ? size == expectedBytes : size > 1_000_000
    }
}

/// Settings stored as JSON with 0600 permissions. No secrets are kept.
struct AppConfig: Codable, Equatable {
    var consentAccepted: Bool = false
    var autoRecord: Bool = true
    var recordBrowsers: Bool = true
    var recordAnyApp: Bool = false
    var extraBundleIds: [String] = []
    var ignoredBundleIds: [String] = []
    var graceSeconds: Double = 20
    var minDurationSeconds: Double = 60
    var maxDurationHours: Double = 4

    var whisperPath: String = ""
    var model: WhisperModel = .largeV3Turbo
    var useVAD: Bool = true
    var language: String = "ru"
    var threads: Int = 8
    var keepWav: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        consentAccepted = (try? c.decode(Bool.self, forKey: .consentAccepted)) ?? d.consentAccepted
        autoRecord = (try? c.decode(Bool.self, forKey: .autoRecord)) ?? d.autoRecord
        recordBrowsers = (try? c.decode(Bool.self, forKey: .recordBrowsers)) ?? d.recordBrowsers
        recordAnyApp = (try? c.decode(Bool.self, forKey: .recordAnyApp)) ?? d.recordAnyApp
        extraBundleIds = (try? c.decode([String].self, forKey: .extraBundleIds)) ?? d.extraBundleIds
        ignoredBundleIds = (try? c.decode([String].self, forKey: .ignoredBundleIds)) ?? d.ignoredBundleIds
        graceSeconds = (try? c.decode(Double.self, forKey: .graceSeconds)) ?? d.graceSeconds
        minDurationSeconds = (try? c.decode(Double.self, forKey: .minDurationSeconds)) ?? d.minDurationSeconds
        maxDurationHours = (try? c.decode(Double.self, forKey: .maxDurationHours)) ?? d.maxDurationHours
        whisperPath = (try? c.decode(String.self, forKey: .whisperPath)) ?? d.whisperPath
        model = (try? c.decode(WhisperModel.self, forKey: .model)) ?? d.model
        useVAD = (try? c.decode(Bool.self, forKey: .useVAD)) ?? d.useVAD
        language = (try? c.decode(String.self, forKey: .language)) ?? d.language
        threads = (try? c.decode(Int.self, forKey: .threads)) ?? d.threads
        keepWav = (try? c.decode(Bool.self, forKey: .keepWav)) ?? d.keepWav
    }

    static func load() -> AppConfig {
        Paths.ensure()
        guard let data = try? Data(contentsOf: Paths.config),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            let cfg = AppConfig()
            cfg.save()
            return cfg
        }
        return cfg
    }

    func save() {
        Paths.ensure()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(self) else { return }
        let path = Paths.config.path
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? data.write(to: Paths.config, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    var whisperExecutable: String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var list: [String] = []
        if let bundled = Paths.bundledWhisper { list.append(bundled) }
        list += [whisperPath,
                 Paths.support.appendingPathComponent("bin/whisper-cli").path,
                 "/opt/homebrew/bin/whisper-cli",
                 "/opt/homebrew/opt/whisper.cpp/bin/whisper-cli",
                 "/usr/local/bin/whisper-cli",
                 home + "/.local/bin/whisper-cli"]
        return list.first { !$0.isEmpty && fm.isExecutableFile(atPath: $0) } ?? (Paths.bundledWhisper ?? "whisper-cli")
    }

    var whisperAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: whisperExecutable)
    }

    var vadModelURL: URL { Paths.models.appendingPathComponent("ggml-silero-v5.1.2.bin") }
    static let vadDownloadURL = URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin")!
}

enum Log {
    private static let queue = DispatchQueue(label: "log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    static var echoToStdout = false

    static func info(_ msg: String) {
        let line = "\(fmt.string(from: Date())) \(msg)\n"
        if echoToStdout { FileHandle.standardError.write(line.data(using: .utf8)!) }
        queue.async {
            Paths.ensure()
            if let h = try? FileHandle(forWritingTo: Paths.log) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.data(using: .utf8)!.write(to: Paths.log)
            }
        }
    }
}

enum RecordingTitle {
    static func make(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "dd.MM.yyyy HH:mm"
        return "Расшифровка \(f.string(from: d))"
    }
}

enum AeroColor {
    // Palette from aeroidea.ru: --css-primary, --css-secondary, black/white.
    static let limeR = 0xCC / 255.0
    static let limeG = 0xFF / 255.0
    static let limeB = 0x00 / 255.0
    static let violetR = 0x50 / 255.0
    static let violetG = 0x36 / 255.0
    static let violetB = 0xED / 255.0
}
