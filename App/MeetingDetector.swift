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
    /// Never count these as a meeting (dictation, Siri, ourselves…).
    static let alwaysIgnored = ["ru.aero.offlinerecorder", "com.apple.SpeechRecognitionCore",
                                "com.apple.corespeechd", "com.apple.siri", "com.apple.assistantd",
                                "com.apple.dictation", "com.apple.controlcenter", "com.apple.VoiceMemos"]

    static func match(_ p: AudioInputProcess, config: AppConfig) -> String? {
        let ids = [p.bundleId, p.rawBundleId].filter { !$0.isEmpty }
        func hit(_ prefix: String) -> Bool { ids.contains { $0.hasPrefix(prefix) } }
        if (alwaysIgnored + config.ignoredBundleIds).contains(where: hit) { return nil }
        if let a = apps.first(where: { hit($0.0) }) { return a.1 }
        // Helper inside Skype for Business.app, or a bundle id whose casing differs from the prefix above.
        if isSkypeForBusiness(p) { return "Skype for Business" }
        if isTrueConf(p) { return "TrueConf" }
        if let x = config.extraBundleIds.first(where: hit) { return x }
        if config.recordBrowsers, let b = browsers.first(where: { hit($0.0) }) { return "\(b.1) (браузер)" }
        if config.recordAnyApp { return ids.first ?? "pid \(p.pid)" }
        return nil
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
        var names: [String] = []
        for p in AudioProcesses.runningInput() {
            if let n = match(p, config: config), !names.contains(n) { names.append(n) }
        }
        return names
    }
}
