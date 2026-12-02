import Foundation

// Entry point must be named main.swift when swiftc is given several files.
// Run from the repo root: ./run_tests.sh

private var failures = 0

private func expect(_ name: String, _ got: String?, _ want: String?) {
    if got == want {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name): got \(got ?? "nil"), want \(want ?? "nil")")
    }
}

private func expectEqual<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name): got \(got), want \(want)")
    }
}

private func step(
    _ name: String,
    state: inout AutoRecordPolicy.State,
    recording: inout Bool,
    processes: [AudioInputProcess],
    at time: Date,
    want: AutoRecordDecision,
    manual: Bool = false,
    config: AppConfig = AppConfig(),
    grace: Double = 20,
    maxHours: Double = 4,
    autoRecord: Bool = true,
    elapsed: TimeInterval = 0
) {
    let snapshot = AutoRecordPolicy.snapshot(processes, config: config)
    let got = AutoRecordPolicy.decide(
        isRecording: recording,
        manual: manual,
        state: &state,
        snapshot: snapshot,
        now: time,
        graceSeconds: grace,
        elapsed: elapsed,
        maxSeconds: maxHours * 3600,
        autoRecord: autoRecord
    )
    expectEqual(name, got, want)
    switch got {
    case .start, .rotate:
        recording = true
    case .stop:
        recording = false
    case .hold, .armRelease:
        break
    }
}

private func process(bundle: String = "", raw: String = "", path: String = "") -> AudioInputProcess {
    AudioInputProcess(pid: 1, bundleId: bundle, rawBundleId: raw, path: path)
}

let config = AppConfig()
var noBrowsers = config
noBrowsers.recordBrowsers = false
var ignoreSfB = config
ignoreSfB.ignoredBundleIds = ["com.microsoft.SkypeForBusiness"]

let sfbApp = "/Applications/Skype for Business.app/Contents/MacOS/Skype for Business"
let sfbHelper = "/Applications/Skype for Business.app/Contents/XPCServices/Media.xpc/Contents/MacOS/Media"

expect("sfb bundle id",
       MeetingApps.match(process(bundle: "com.microsoft.SkypeForBusiness", path: sfbApp), config: config),
       "Skype for Business")
expect("sfb helper bundle prefix",
       MeetingApps.match(process(bundle: "com.microsoft.SkypeForBusiness.Media", raw: "com.microsoft.SkypeForBusiness.Media", path: sfbHelper), config: config),
       "Skype for Business")
expect("sfb lowercase bundle id",
       MeetingApps.match(process(bundle: "com.microsoft.skypeforbusiness"), config: config),
       "Skype for Business")
expect("sfb plugin bundle id",
       MeetingApps.match(process(bundle: "com.microsoft.skypeforbusiness.plugin"), config: config),
       "Skype for Business")
expect("sfb helper path with foreign bundle id",
       MeetingApps.match(process(bundle: "com.example.MediaHelper", raw: "com.example.MediaHelper", path: sfbHelper), config: config),
       "Skype for Business")
expect("sfb raw bundle id only",
       MeetingApps.match(process(raw: "com.microsoft.SkypeForBusiness", path: sfbApp), config: config),
       "Skype for Business")
expect("sfb executable name only",
       MeetingApps.match(process(path: "/tmp/Skype for Business"), config: config),
       "Skype for Business")
expect("sfb ignored bundle id",
       MeetingApps.match(process(bundle: "com.microsoft.SkypeForBusiness", path: sfbApp), config: ignoreSfB),
       nil)
expect("consumer skype stays skype",
       MeetingApps.match(process(bundle: "com.skype.skype", path: "/Applications/Skype.app/Contents/MacOS/Skype"), config: config),
       "Skype")
expect("skype executable is not skype for business",
       MeetingApps.match(process(path: "/Applications/Skype.app/Contents/MacOS/Skype"), config: noBrowsers),
       nil)

expect("zoom",
       MeetingApps.match(process(bundle: "us.zoom.xos"), config: config),
       "Zoom")
expect("teams2",
       MeetingApps.match(process(bundle: "com.microsoft.teams2"), config: config),
       "Microsoft Teams")
expect("teams classic",
       MeetingApps.match(process(bundle: "com.microsoft.teams"), config: config),
       "Microsoft Teams")
expect("sfb is not teams",
       MeetingApps.match(process(bundle: "com.microsoft.SkypeForBusiness"), config: config),
       "Skype for Business")

let tcApp = "/Applications/TrueConf Client.app/Contents/MacOS/TrueConf Client"
let tcHelper = "/Applications/TrueConf Client.app/Contents/Frameworks/Some.framework/Helpers/Helper"
var ignoreTC = config
ignoreTC.ignoredBundleIds = ["org.trueconf.client"]

expect("trueconf bundle id",
       MeetingApps.match(process(bundle: "org.trueconf.client", path: tcApp), config: config),
       "TrueConf")
expect("trueconf helper bundle prefix",
       MeetingApps.match(process(bundle: "org.trueconf.client.helper", raw: "org.trueconf.client.helper"), config: config),
       "TrueConf")
expect("trueconf lowercase bundle id",
       MeetingApps.match(process(bundle: "org.trueconf.client"), config: config),
       "TrueConf")
expect("trueconf helper path with foreign bundle id",
       MeetingApps.match(process(bundle: "org.qt-project.QtCore", raw: "org.qt-project.QtCore", path: tcHelper), config: config),
       "TrueConf")
expect("trueconf executable name only",
       MeetingApps.match(process(path: "/tmp/TrueConf Client"), config: config),
       "TrueConf")
expect("trueconf ignored bundle id",
       MeetingApps.match(process(bundle: "org.trueconf.client", path: tcApp), config: ignoreTC),
       nil)
expect("unrelated conf is not trueconf",
       MeetingApps.match(process(bundle: "com.example.conference", path: "/Applications/Conference.app/Contents/MacOS/Conference"), config: noBrowsers),
       nil)

expect("chrome browser",
       MeetingApps.match(process(bundle: "com.google.Chrome"), config: config),
       "Chrome (браузер)")
expect("chrome helper resolved to chrome",
       MeetingApps.match(process(bundle: "com.google.Chrome", raw: "com.google.Chrome.helper"), config: config),
       "Chrome (браузер)")
expect("safari",
       MeetingApps.match(process(bundle: "com.apple.Safari"), config: config),
       "Safari (браузер)")
expect("webkit gpu",
       MeetingApps.match(process(bundle: "com.apple.WebKit.GPU"), config: config),
       "Safari (браузер)")
expect("chrome off when browsers disabled",
       MeetingApps.match(process(bundle: "com.google.Chrome"), config: noBrowsers),
       nil)
expect("edge",
       MeetingApps.match(process(bundle: "com.microsoft.edgemac"), config: config),
       "Edge (браузер)")

// System speech processes are not meetings, including when "any app" is enabled.
var anyApp = config
anyApp.recordAnyApp = true
let coreSpeech = process(bundle: "com.apple.CoreSpeech", raw: "com.apple.CoreSpeech",
                         path: "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd")
let coreSpeechDaemon = process(bundle: "com.apple.corespeechd", raw: "com.apple.corespeechd",
                              path: "/usr/libexec/corespeechd")

expect("corespeech bundle is not a meeting", MeetingApps.match(coreSpeech, config: config), nil)
expect("corespeech bundle is not a meeting with recordAnyApp", MeetingApps.match(coreSpeech, config: anyApp), nil)
expect("corespeechd is not a meeting", MeetingApps.match(coreSpeechDaemon, config: anyApp), nil)
expect("corespeech case variant",
       MeetingApps.match(process(bundle: "COM.APPLE.CORESPEECHD"), config: anyApp), nil)
expect("corespeech helper prefix",
       MeetingApps.match(process(bundle: "com.apple.CoreSpeech.XPC"), config: anyApp), nil)
expect("speech recognition core",
       MeetingApps.match(process(bundle: "com.apple.SpeechRecognitionCore"), config: anyApp), nil)
expect("siri", MeetingApps.match(process(bundle: "com.apple.siri"), config: anyApp), nil)
expect("siri service",
       MeetingApps.match(process(bundle: "com.apple.Siri.SiriTTSService"), config: anyApp), nil)
expect("assistantd", MeetingApps.match(process(bundle: "com.apple.assistantd"), config: anyApp), nil)
expect("dictation", MeetingApps.match(process(bundle: "com.apple.dictation"), config: anyApp), nil)
expect("control center",
       MeetingApps.match(process(bundle: "com.apple.controlcenter"), config: anyApp), nil)
expect("voice memos",
       MeetingApps.match(process(bundle: "com.apple.VoiceMemos"), config: anyApp), nil)
expect("our own bundle",
       MeetingApps.match(process(bundle: "ru.aero.offlinerecorder"), config: anyApp), nil)
expect("corespeechd path with empty bundle",
       MeetingApps.match(process(path: "/usr/libexec/corespeechd"), config: anyApp), nil)
expect("corespeech executable name",
       MeetingApps.match(process(bundle: "com.example.helper", path: "/tmp/corespeechd"), config: anyApp), nil)

expect("facetime still a meeting",
       MeetingApps.match(process(bundle: "com.apple.FaceTime"), config: config),
       "FaceTime")
expect("zoom wins over a corespeech raw id",
       MeetingApps.match(process(bundle: "us.zoom.xos", raw: "com.apple.CoreSpeech",
                                path: "/Applications/zoom.us.app/Contents/MacOS/zoom.us"), config: config),
       "Zoom")
expect("recordAnyApp still records a third-party app",
       MeetingApps.match(process(bundle: "com.example.Notes"), config: anyApp),
       "com.example.Notes")
expect("recordAnyApp still records QuickTime",
       MeetingApps.match(process(bundle: "com.apple.QuickTimePlayerX"), config: anyApp),
       "com.apple.QuickTimePlayerX")
expect("recordAnyApp off ignores unknown apps",
       MeetingApps.match(process(bundle: "com.example.Notes"), config: config),
       nil)
expect("telemost",
       MeetingApps.match(process(bundle: "ru.yandex.telemost"), config: config),
       "Яндекс Телемост")

expectEqual("default grace is 20s", AppConfig().graceSeconds, 20.0)
expectEqual("default max is 4h", AppConfig().maxDurationHours, 4.0)
expectEqual("boundary is 6s", AutoRecordPolicy.boundarySeconds, 6.0)

let zoomP = process(bundle: "us.zoom.xos", path: "/Applications/zoom.us.app/Contents/MacOS/zoom.us")
let teamsP = process(bundle: "com.microsoft.teams2")
let telemostP = process(bundle: "ru.yandex.telemost")
let chromeP = process(bundle: "com.google.Chrome")
let safariP = process(bundle: "com.apple.Safari")
let zoomSnap = AutoRecordPolicy.snapshot([zoomP], config: config)
let teamsSnap = AutoRecordPolicy.snapshot([teamsP], config: config)
let telemostSnap = AutoRecordPolicy.snapshot([telemostP], config: config)
let chromeSnap = AutoRecordPolicy.snapshot([chromeP], config: config)
let safariSnap = AutoRecordPolicy.snapshot([safariP], config: config)
let zoomChromeSnap = AutoRecordPolicy.snapshot([zoomP, chromeP], config: config)
expectEqual("corespeech snapshot is empty", AutoRecordPolicy.snapshot([coreSpeech], config: config).labels, [])
expectEqual("zoom plus corespeech is zoom",
            AutoRecordPolicy.snapshot([zoomP, coreSpeech], config: config).labels, ["Zoom"])
expectEqual("zoom label", zoomSnap.labels, ["Zoom"])
expectEqual("chrome label", chromeSnap.labels, ["Chrome (браузер)"])
expectEqual("zoom and chrome together", zoomChromeSnap.labels, ["Zoom", "Chrome (браузер)"])

let t0 = Date(timeIntervalSince1970: 1_700_000_000)
var state = AutoRecordPolicy.State()
var recording = false

step("corespeech alone does not start", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0, want: .hold)
expectEqual("still idle", recording, false)

step("zoom starts", state: &state, recording: &recording,
     processes: [zoomP, coreSpeech], at: t0, want: .start(zoomSnap))
expectEqual("anchor is zoom", state.anchorDedicated, ["Zoom"])

step("corespeech does not keep the zoom recording looking active", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0.addingTimeInterval(2), want: .armRelease)
expectEqual("recording continues during grace", recording, true)

step("short blip returns to the same zoom call", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(4), want: .hold)
expectEqual("blip did not split", recording, true)
expectEqual("blip cleared the boundary", state.boundaryConfirmed, false)
expectEqual("blip cleared release", state.releasedAt, nil)

step("zoom leaves and only corespeech remains", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0.addingTimeInterval(10), want: .armRelease)
step("six seconds of only corespeech confirms the call ended", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0.addingTimeInterval(16), want: .armRelease)
expectEqual("boundary confirmed while corespeech holds the mic", state.boundaryConfirmed, true)
step("zoom coming back after that gap is a new file", state: &state, recording: &recording,
     processes: [zoomP, coreSpeech], at: t0.addingTimeInterval(18), want: .rotate(zoomSnap))

step("switching to Teams splits immediately", state: &state, recording: &recording,
     processes: [teamsP], at: t0.addingTimeInterval(20), want: .rotate(teamsSnap))
step("switching to Telemost splits immediately", state: &state, recording: &recording,
     processes: [telemostP], at: t0.addingTimeInterval(22), want: .rotate(telemostSnap))

step("meeting mic released", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0.addingTimeInterval(30), want: .armRelease)
step("grace elapsed with only corespeech stops the file", state: &state, recording: &recording,
     processes: [], at: t0.addingTimeInterval(50), want: .stop(.grace))
expectEqual("stopped", recording, false)
expectEqual("idle corespeech still does not start", 
            AutoRecordPolicy.decide(isRecording: false, manual: false, state: &state,
                                    snapshot: AutoRecordPolicy.snapshot([coreSpeech], config: config),
                                    now: t0.addingTimeInterval(52), graceSeconds: 20, elapsed: 0,
                                    maxSeconds: 4 * 3600, autoRecord: true),
            AutoRecordDecision.hold)

state = AutoRecordPolicy.State()
recording = false
step("zoom starts again", state: &state, recording: &recording,
     processes: [zoomP], at: t0, want: .start(zoomSnap))
step("chrome joining zoom stays one file", state: &state, recording: &recording,
     processes: [zoomP, chromeP], at: t0.addingTimeInterval(2), want: .hold)
step("zoom dropping to chrome only arms release", state: &state, recording: &recording,
     processes: [chromeP], at: t0.addingTimeInterval(4), want: .armRelease)
step("chrome still there past the boundary becomes its own file", state: &state, recording: &recording,
     processes: [chromeP], at: t0.addingTimeInterval(10), want: .rotate(chromeSnap))

state = AutoRecordPolicy.State()
recording = false
step("browser meeting starts", state: &state, recording: &recording,
     processes: [chromeP], at: t0, want: .start(chromeSnap))
step("switching browsers splits", state: &state, recording: &recording,
     processes: [safariP], at: t0.addingTimeInterval(2), want: .rotate(safariSnap))
step("browser to zoom splits", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(4), want: .rotate(zoomSnap))

state = AutoRecordPolicy.State()
recording = false
step("auto record off does not start", state: &state, recording: &recording,
     processes: [zoomP], at: t0, want: .hold, autoRecord: false)
expectEqual("auto off stayed idle", recording, false)

state = AutoRecordPolicy.State()
recording = true
step("manual recording is not auto-stopped", state: &state, recording: &recording,
     processes: [], at: t0.addingTimeInterval(60), want: .hold, manual: true, elapsed: 60)
expectEqual("manual still recording", recording, true)
step("manual recording ignores the 4h cap", state: &state, recording: &recording,
     processes: [zoomP], at: t0, want: .hold, manual: true, elapsed: 6 * 3600 + 40 * 60)

state = AutoRecordPolicy.State()
recording = false
step("cap setup start", state: &state, recording: &recording,
     processes: [zoomP], at: t0, want: .start(zoomSnap))
step("auto recording stops at 4 hours", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(4 * 3600), want: .stop(.maxDuration), elapsed: 4 * 3600)
expectEqual("suppressed after the cap", state.suppressUntilRelease, true)
step("does not restart while the same call still holds the mic", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(4 * 3600 + 2), want: .hold)
expectEqual("still suppressed", state.suppressUntilRelease, true)
step("releasing the mic clears the pause", state: &state, recording: &recording,
     processes: [coreSpeech], at: t0.addingTimeInterval(4 * 3600 + 4), want: .hold)
expectEqual("pause cleared", state.suppressUntilRelease, false)
step("a later zoom call can start", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(4 * 3600 + 6), want: .start(zoomSnap))

state = AutoRecordPolicy.State()
recording = false
step("user-stop setup", state: &state, recording: &recording,
     processes: [zoomP], at: t0, want: .start(zoomSnap))
recording = false
AutoRecordPolicy.userDidStop(state: &state, meetingStillLive: true)
expectEqual("user stop pauses until the call ends", state.suppressUntilRelease, true)
step("user stop does not immediately restart", state: &state, recording: &recording,
     processes: [zoomP], at: t0.addingTimeInterval(2), want: .hold)
step("user stop clears once the mic is free", state: &state, recording: &recording,
     processes: [], at: t0.addingTimeInterval(4), want: .hold)
expectEqual("user pause cleared", state.suppressUntilRelease, false)

var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let winter = utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 11, minute: 27, second: 0))!
expectEqual("elapsed whole seconds", TranscriptFormat.elapsed(65.9), "00:01:05")
expectEqual("elapsed 6h40m", TranscriptFormat.elapsed(6 * 3600 + 40 * 60), "06:40:00")
expectEqual("msk on the same second as elapsed",
            TranscriptFormat.bracket(elapsed: 3.9, startedAt: winter),
            "[00:00:03 (14:27:03 MSK)]")
expectEqual("msk adds elapsed minutes",
            TranscriptFormat.bracket(elapsed: 65, startedAt: winter),
            "[00:01:05 (14:28:05 MSK)]")
expectEqual("no start keeps the old stamp",
            TranscriptFormat.bracket(elapsed: 65, startedAt: nil),
            "[00:01:05]")
let late = utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 21, minute: 30, second: 0))!
expectEqual("msk crosses midnight",
            TranscriptFormat.bracket(elapsed: 0, startedAt: late),
            "[00:00:00 (00:30:00 MSK)]")
let summer = utc.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 10, minute: 0, second: 0))!
expectEqual("moscow is utc+3 in summer",
            TranscriptFormat.bracket(elapsed: 0, startedAt: summer),
            "[00:00:00 (13:00:00 MSK)]")

if failures == 0 {
    print("OK all meeting detector checks passed")
    exit(0)
}
print("\(failures) failed")
exit(1)
