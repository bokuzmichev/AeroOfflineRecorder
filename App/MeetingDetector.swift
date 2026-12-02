import Foundation

/// One process that currently holds audio input (the microphone).
/// `bundleId` is the owning .app id when a helper path can be resolved; `rawBundleId` is the id Core Audio reported.
struct AudioInputProcess: Hashable {
    let pid: Int32
    let bundleId: String
    let rawBundleId: String
    let path: String
}

/// Maps processes holding the microphone to known meeting apps.
enum MeetingApps {
    /// bundle-id prefix -> human name. `com.microsoft.teams2` stays before `com.microsoft.teams` because the check is a prefix match.
    static let apps: [(String, String)] = [
        ("us.zoom.xos", "Zoom"),
        ("com.microsoft.teams2", "Microsoft Teams"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("ru.keepcoder.Telegram", "Telegram"),
        ("org.telegram.desktop", "Telegram"),
        ("com.tdesktop.Telegram", "Telegram"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.hnc.Discord", "Discord"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("desktop.WhatsApp", "WhatsApp"),
        ("com.skype.skype", "Skype"),
        // Desktop Skype for Business. com.skype.skype is not a prefix of this id.
        ("com.microsoft.SkypeForBusiness", "Skype for Business"),
        ("com.cisco.webexmeetingsapp", "Webex"),
        ("Cisco-Systems.Spark", "Webex"),
        ("com.webex.meetingmanager", "Webex"),
        ("ru.yandex.telemost", "Яндекс Телемост"),
        ("com.vk.teams", "VK Teams"),
        ("ru.mail.myteam", "VK Teams"),
        ("com.ringcentral", "RingCentral"),
        ("com.gotomeeting", "GoTo Meeting"),
        ("com.loom.desktop", "Loom"),
        // Confirmed on the installed client: /Applications/TrueConf Client.app
        // kMDItemCFBundleIdentifier = org.trueconf.client
        ("org.trueconf.client", "TrueConf"),
    ]
    static let browsers: [(String, String)] = [
        ("com.google.Chrome", "Chrome"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.WebKit.GPU", "Safari"),
        ("company.thebrowser.Browser", "Arc"),
        ("company.thebrowser.dia", "Dia"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.microsoft.edgemac", "Edge"),
        ("ru.yandex.desktop.yandex-browser", "Яндекс Браузер"),
        ("com.brave.Browser", "Brave"),
        ("com.operasoftware.Opera", "Opera"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("org.chromium.Chromium", "Chromium"),
    ]

    /// Never a meeting, even when "any app that uses the mic" is on.
    ///
    /// `com.apple.CoreSpeech` / `corespeechd` keep `IsRunningInput` after the real call has
    /// dropped the microphone (dictation, Siri, on-device speech). The prefix is
    /// case-insensitive: the old `com.apple.corespeechd` entry did not match `com.apple.CoreSpeech`,
    /// so that process was shown as the meeting and the recording never ended.
    static let alwaysIgnoredPrefixes = [
        "ru.aero.offlinerecorder",
        "com.apple.corespeech",
        "com.apple.speechrecognitioncore",
        "com.apple.speech",
        "com.apple.siri",
        "com.apple.assistant",
        "com.apple.dictation",
        "com.apple.controlcenter",
        "com.apple.voicememos",
        "com.apple.accessibility",
        "com.apple.inputmethod",
        "com.apple.voicecontrol",
        "com.apple.mediaremote",
        "com.apple.replayd",
        "com.apple.audioanalyticsd",
        "com.apple.coreaudiod",
        "com.apple.audio.coreaudiod",
        "com.apple.systemuiserver",
        "com.apple.notificationcenterui",
        "com.apple.notificationcenter",
        "com.apple.loginwindow",
        "com.apple.windowserver",
        "com.apple.finder",
        "com.apple.spotlight",
    ]
    static let ignoredExecutableNames: Set<String> = [
        "corespeechd", "corespeech", "assistantd", "siriactionsd", "speechrecognitiond",
        "dictationim", "coreaudiod", "audioanalyticsd", "replayd",
    ]

    enum Match: Equatable {
        case dedicated(String)
        case browser(String)
        var label: String {
            switch self {
            case .dedicated(let name), .browser(let name): return name
            }
        }
    }

    static func match(_ p: AudioInputProcess, config: AppConfig) -> String? {
        classify(p, config: config)?.label
    }

    /// Owning meeting app wins over a system raw bundle id. A Zoom helper whose Core Audio id
    /// is `com.apple.CoreSpeech` is still Zoom. A process that is only CoreSpeech is not a meeting.
    static func classify(_ p: AudioInputProcess, config: AppConfig) -> Match? {
        let ids = [p.bundleId, p.rawBundleId].filter { !$0.isEmpty }
        if config.ignoredBundleIds.contains(where: { anyHasPrefix(ids, $0) }) { return nil }
        if let name = dedicatedName(p, ids: ids) { return .dedicated(name) }
        if config.recordBrowsers, let browser = browsers.first(where: { anyHasPrefix(ids, $0.0) }) {
            return .browser("\(browser.1) (браузер)")
        }
        if isIgnoredSystem(p) { return nil }
        if let extra = config.extraBundleIds.first(where: { anyHasPrefix(ids, $0) }) {
            return .dedicated(extra)
        }
        if config.recordAnyApp {
            return .dedicated(ids.first ?? "pid \(p.pid)")
        }
        return nil
    }

    static func isIgnoredSystem(_ p: AudioInputProcess) -> Bool {
        let ids = [p.bundleId, p.rawBundleId]
        if alwaysIgnoredPrefixes.contains(where: { anyHasPrefix(ids, $0) }) { return true }
        let exe = URL(fileURLWithPath: p.path).lastPathComponent.lowercased()
        if ignoredExecutableNames.contains(exe) { return true }
        let path = p.path.lowercased()
        return path.contains("corespeech.framework") || path.contains("/corespeechd")
    }

    private static func dedicatedName(_ p: AudioInputProcess, ids: [String]) -> String? {
        if let app = apps.first(where: { anyHasPrefix(ids, $0.0) }) { return app.1 }
        if isSkypeForBusiness(p) { return "Skype for Business" }
        if isTrueConf(p) { return "TrueConf" }
        return nil
    }

    private static func anyHasPrefix(_ ids: [String], _ prefix: String) -> Bool {
        let needle = prefix.lowercased()
        return ids.contains { $0.lowercased().hasPrefix(needle) }
    }

    /// True when this process is the Skype for Business client or a helper it spawned.
    /// Bundle id, `.app` path, and executable name are all accepted: Core Audio sometimes reports the helper's own id, and `Bundle(path:)` cannot always turn that path back into `com.microsoft.SkypeForBusiness`.
    static func isSkypeForBusiness(_ p: AudioInputProcess) -> Bool {
        let ids = [p.bundleId, p.rawBundleId]
        if ids.contains(where: { id in
            id.range(of: "com.microsoft.skypeforbusiness", options: [.anchored, .caseInsensitive]) != nil
        }) { return true }
        if p.path.range(of: "Skype for Business.app", options: .caseInsensitive) != nil { return true }
        let exe = URL(fileURLWithPath: p.path).lastPathComponent
        return exe.range(of: "Skype for Business", options: .caseInsensitive) != nil
    }

    /// True when this process is the TrueConf Client or a helper it spawned.
    /// Bundle id prefix `org.trueconf.client` is in `apps`; this also accepts a helper
    /// whose Core Audio id differs, if the path is inside `TrueConf Client.app` or the
    /// executable is named `TrueConf Client` (the installed binary name).
    static func isTrueConf(_ p: AudioInputProcess) -> Bool {
        let ids = [p.bundleId, p.rawBundleId]
        if ids.contains(where: { id in
            id.range(of: "org.trueconf.client", options: [.anchored, .caseInsensitive]) != nil
        }) { return true }
        if p.path.range(of: "TrueConf Client.app", options: .caseInsensitive) != nil { return true }
        let exe = URL(fileURLWithPath: p.path).lastPathComponent
        return exe.range(of: "TrueConf Client", options: .caseInsensitive) != nil
    }

    static func activeMeetingApps(config: AppConfig) -> [String] {
        AutoRecordPolicy.snapshot(AudioProcesses.runningInput(), config: config).labels
    }
}

struct MeetingSnapshot: Equatable {
    var dedicated: [String]
    var browsers: [String]
    var labels: [String] { dedicated + browsers }
    static let none = MeetingSnapshot(dedicated: [], browsers: [])
}

enum AutoRecordStop: Equatable {
    case grace
    case maxDuration
}

enum AutoRecordDecision: Equatable {
    case hold
    case armRelease
    /// End the current file. A later meeting starts a new one.
    case stop(AutoRecordStop)
    case start(MeetingSnapshot)
    /// End the current file and start another for a different meeting or a new call.
    case rotate(MeetingSnapshot)
}

/// Decides when an automatic recording starts, stops, and splits.
/// System speech processes are already removed by `MeetingApps` before this runs.
enum AutoRecordPolicy {
    /// Mic must stay away from the current meeting at least this long before a return
    /// is a new call. Shorter gaps are device blips inside the same call.
    static let boundarySeconds: TimeInterval = 6

    struct State: Equatable {
        var anchorDedicated: [String] = []
        var anchorBrowsers: [String] = []
        var releasedAt: Date? = nil
        var boundaryConfirmed: Bool = false
        var suppressUntilRelease: Bool = false
    }

    static func snapshot(_ processes: [AudioInputProcess], config: AppConfig) -> MeetingSnapshot {
        var dedicated: [String] = []
        var browsers: [String] = []
        for process in processes {
            switch MeetingApps.classify(process, config: config) {
            case .dedicated(let name):
                if !dedicated.contains(name) { dedicated.append(name) }
            case .browser(let name):
                if !browsers.contains(name) { browsers.append(name) }
            case nil:
                break
            }
        }
        return MeetingSnapshot(dedicated: dedicated, browsers: browsers)
    }

    static func userDidStop(state: inout State, meetingStillLive: Bool) {
        state.suppressUntilRelease = meetingStillLive
        state.releasedAt = nil
        state.boundaryConfirmed = false
        state.anchorDedicated = []
        state.anchorBrowsers = []
    }

    static func decide(
        isRecording: Bool,
        manual: Bool,
        state: inout State,
        snapshot: MeetingSnapshot,
        now: Date,
        graceSeconds: TimeInterval,
        elapsed: TimeInterval,
        maxSeconds: TimeInterval,
        autoRecord: Bool
    ) -> AutoRecordDecision {
        let live = !snapshot.labels.isEmpty

        if !isRecording {
            if !live {
                state.releasedAt = nil
                state.boundaryConfirmed = false
                state.suppressUntilRelease = false
                state.anchorDedicated = []
                state.anchorBrowsers = []
                return .hold
            }
            if state.suppressUntilRelease || !autoRecord { return .hold }
            adopt(&state, snapshot)
            return .start(snapshot)
        }

        if manual { return .hold }

        if elapsed >= maxSeconds {
            state.suppressUntilRelease = true
            state.releasedAt = nil
            state.boundaryConfirmed = false
            return .stop(.maxDuration)
        }

        if state.anchorDedicated.isEmpty && state.anchorBrowsers.isEmpty && live {
            adopt(&state, snapshot)
            return .hold
        }

        let dedicatedEnded = !state.anchorDedicated.isEmpty && snapshot.dedicated.isEmpty
        if !live || dedicatedEnded {
            return release(state: &state, snapshot: snapshot, now: now, graceSeconds: graceSeconds)
        }

        if state.boundaryConfirmed {
            adopt(&state, snapshot)
            return .rotate(snapshot)
        }
        if identityChanged(state: state, snapshot: snapshot) {
            adopt(&state, snapshot)
            return .rotate(snapshot)
        }

        state.releasedAt = nil
        state.boundaryConfirmed = false
        return .hold
    }

    private static func release(
        state: inout State,
        snapshot: MeetingSnapshot,
        now: Date,
        graceSeconds: TimeInterval
    ) -> AutoRecordDecision {
        if state.releasedAt == nil { state.releasedAt = now }
        let quiet = now.timeIntervalSince(state.releasedAt!)
        let successor = !snapshot.labels.isEmpty
        // A different real source is already on the mic: split once the gap is past a blip,
        // instead of appending that call onto the file that just ended.
        if successor && quiet >= boundarySeconds {
            adopt(&state, snapshot)
            return .rotate(snapshot)
        }
        if quiet >= graceSeconds {
            state.releasedAt = nil
            state.boundaryConfirmed = false
            if successor {
                adopt(&state, snapshot)
                return .rotate(snapshot)
            }
            return .stop(.grace)
        }
        if quiet >= boundarySeconds { state.boundaryConfirmed = true }
        return .armRelease
    }

    private static func identityChanged(state: State, snapshot: MeetingSnapshot) -> Bool {
        if !state.anchorDedicated.isEmpty && !snapshot.dedicated.isEmpty {
            return Set(state.anchorDedicated).isDisjoint(with: snapshot.dedicated)
        }
        if state.anchorDedicated.isEmpty && !snapshot.dedicated.isEmpty { return true }
        if state.anchorDedicated.isEmpty {
            if state.anchorBrowsers.isEmpty { return !snapshot.browsers.isEmpty }
            return Set(state.anchorBrowsers).isDisjoint(with: snapshot.browsers)
        }
        return false
    }

    private static func adopt(_ state: inout State, _ snapshot: MeetingSnapshot) {
        state.anchorDedicated = snapshot.dedicated
        state.anchorBrowsers = snapshot.browsers
        state.releasedAt = nil
        state.boundaryConfirmed = false
        state.suppressUntilRelease = false
    }
}
