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

if failures == 0 {
    print("OK all meeting detector checks passed")
    exit(0)
}
print("\(failures) failed")
exit(1)
