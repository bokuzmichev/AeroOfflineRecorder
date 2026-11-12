// Test-only stand-in for AudioProcesses in CoreAudioUtil.swift.
// Not part of the app target. The offline swiftc command compiles this instead of Core Audio.
enum AudioProcesses {
    static func runningInput() -> [AudioInputProcess] { [] }
}
