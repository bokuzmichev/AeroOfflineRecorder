import Foundation

/// Elapsed stamps and Europe/Moscow clock times for transcript lines.
enum TranscriptFormat {
    /// Hours:minutes:seconds from the start of the recording, matching the existing transcript stamp.
    static func elapsed(_ t: Double) -> String {
        let seconds = max(0, Int(t.rounded(.down)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }

    static func mskClock(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow") ?? TimeZone(secondsFromGMT: 3 * 3600)!
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// `[HH:MM:SS]` or `[HH:MM:SS (HH:MM:SS MSK)]` when the recording start is known.
    /// The Moscow clock is the same whole second as the elapsed stamp.
    static func bracket(elapsed t: Double, startedAt: Date?) -> String {
        let clock = elapsed(t)
        guard let startedAt else { return "[\(clock)]" }
        let whole = TimeInterval(max(0, Int(t.rounded(.down))))
        let absolute = startedAt.addingTimeInterval(whole)
        return "[\(clock) (\(mskClock(absolute)) MSK)]"
    }
}
