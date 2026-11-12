import Foundation
import CoreAudio
import AudioToolbox

struct CAError: Error, CustomStringConvertible {
    let status: OSStatus; let what: String
    var description: String { "\(what) failed: OSStatus \(status)" }
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objectIDs(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var a = addr(sel); var size: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size)
        guard err == noErr else { throw CAError(status: err, what: "GetPropertyDataSize") }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if ids.isEmpty { return [] }
        err = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids)
        guard err == noErr else { throw CAError(status: err, what: "GetPropertyData") }
        return ids
    }

    static func value<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T) -> T? {
        var a = addr(sel); var v = initial; var size = UInt32(MemoryLayout<T>.size)
        let err = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v)
        return err == noErr ? v : nil
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel); var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var s: Unmanaged<CFString>? = nil
        let err = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &s)
        guard err == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid; var obj = AudioObjectID(kAudioObjectUnknown); var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return (err == noErr && obj != kAudioObjectUnknown) ? obj : nil
    }

    static func defaultOutputDevice() throws -> AudioDeviceID {
        guard let id = value(system, kAudioHardwarePropertyDefaultSystemOutputDevice, AudioDeviceID(0)), id != 0 else {
            throw CAError(status: -1, what: "DefaultSystemOutputDevice")
        }
        return id
    }
}

/// Lists processes that are capturing audio input right now (macOS 14.4+ Core Audio process objects).
enum AudioProcesses {
    static func runningInput() -> [AudioInputProcess] {
        guard let objs = try? CA.objectIDs(CA.system, kAudioHardwarePropertyProcessObjectList) else { return [] }
        let me = getpid()
        var out: [AudioInputProcess] = []
        for o in objs {
            guard let running = CA.value(o, kAudioProcessPropertyIsRunningInput, UInt32(0)), running != 0 else { continue }
            guard let pid = CA.value(o, kAudioProcessPropertyPID, pid_t(0)), pid != me else { continue }
            let raw = CA.string(o, kAudioProcessPropertyBundleID) ?? ""
            let path = processPath(pid)
            let owner = owningAppBundleId(path: path) ?? raw
            out.append(AudioInputProcess(pid: pid, bundleId: owner.isEmpty ? raw : owner, rawBundleId: raw, path: path))
        }
        return out
    }

    static func all() -> [(pid: pid_t, bundleId: String, input: Bool, output: Bool)] {
        guard let objs = try? CA.objectIDs(CA.system, kAudioHardwarePropertyProcessObjectList) else { return [] }
        return objs.map { o in
            (CA.value(o, kAudioProcessPropertyPID, pid_t(0)) ?? 0,
             CA.string(o, kAudioProcessPropertyBundleID) ?? "",
             (CA.value(o, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0) != 0,
             (CA.value(o, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0)
        }
    }

    static func processPath(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : ""
    }

    /// "/Applications/Google Chrome.app/Contents/Frameworks/…/Helper.app/…" -> bundle id of "Google Chrome.app".
    static func owningAppBundleId(path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        let appPath = String(path[..<r.lowerBound]) + ".app"
        return Bundle(path: appPath)?.bundleIdentifier
    }
}
