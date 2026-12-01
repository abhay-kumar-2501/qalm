// Probe: CoreAudio devices, formats, volume, mute, latency, IsRunningSomewhere (all P). Read-only. Run: swift audio.swift
import CoreAudio
import AudioToolbox  // VirtualMainVolume lives in AudioHardwareService
import Foundation

func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ el: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
}
func get<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) -> T? {
    var a = a, v = initial, size = UInt32(MemoryLayout<T>.size)
    guard AudioObjectHasProperty(obj, &a) else { return nil }
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
}
func str(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
    var a = addr(sel); var s: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &s) == noErr ? (s?.takeRetainedValue() as String? ?? "") : ""
}
func fourcc(_ v: UInt32) -> String { String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xff) }, encoding: .ascii) ?? "\(v)" }
let sys = AudioObjectID(kAudioObjectSystemObject)
let outID = get(sys, addr(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0
let inID = get(sys, addr(kAudioHardwarePropertyDefaultInputDevice), AudioObjectID(0)) ?? 0

func describe(_ id: AudioObjectID, scope: AudioObjectPropertyScope, label: String) {
    let name = str(id, kAudioObjectPropertyName)
    let transport = get(id, addr(kAudioDevicePropertyTransportType), UInt32(0)).map(fourcc) ?? "?"
    let sr = get(id, addr(kAudioDevicePropertyNominalSampleRate), Float64(0)) ?? 0
    let buf = get(id, addr(kAudioDevicePropertyBufferFrameSize), UInt32(0)) ?? 0
    let lat = get(id, addr(kAudioDevicePropertyLatency, scope), UInt32(0)) ?? 0
    let safety = get(id, addr(kAudioDevicePropertySafetyOffset, scope), UInt32(0)) ?? 0
    let running = get(id, addr(kAudioDevicePropertyDeviceIsRunningSomewhere), UInt32(0)) ?? 0
    var fmt = "?"
    // first stream's physical format gives bit depth
    var sa = addr(kAudioDevicePropertyStreams, scope); var sz: UInt32 = 0
    if AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &sz) == noErr, sz > 0 {
        var streams = [AudioStreamID](repeating: 0, count: Int(sz) / 4); AudioObjectGetPropertyData(id, &sa, 0, nil, &sz, &streams)
        if let f = get(streams[0], addr(kAudioStreamPropertyPhysicalFormat), AudioStreamBasicDescription()) {
            fmt = "\(fourcc(f.mFormatID)) \(f.mBitsPerChannel)-bit \(f.mChannelsPerFrame)ch \(f.mSampleRate) Hz"
        }
    }
    print("\(label): \"\(name)\" transport=\(transport) nominalRate=\(sr) buffer=\(buf) frames latency=\(lat)+safety \(safety) frames runningSomewhere=\(running) physFormat=\(fmt)")
    var vol: Float32? = get(id, addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope), Float32(0))
    if vol == nil { vol = get(id, addr(kAudioDevicePropertyVolumeScalar, scope, 1), Float32(0)) }
    let db = get(id, addr(kAudioDevicePropertyVolumeDecibels, scope, kAudioObjectPropertyElementMain), Float32(0)) ?? get(id, addr(kAudioDevicePropertyVolumeDecibels, scope, 1), Float32(0))
    let mute = get(id, addr(kAudioDevicePropertyMute, scope), UInt32(0))
    print("   volumeScalar=\(vol.map { String($0) } ?? "n/a") volumeDB=\(db.map { String($0) } ?? "n/a") mute=\(mute.map { String($0) } ?? "n/a")")
    if let src = get(id, addr(kAudioDevicePropertyDataSource, scope), UInt32(0)) { print("   dataSource=\(fourcc(src)) (ispk=internal speaker, hdpn=headphones, imic=internal mic)") }
}
describe(outID, scope: kAudioObjectPropertyScopeOutput, label: "Default output")
describe(inID, scope: kAudioObjectPropertyScopeInput, label: "Default input")
print("All devices:")
var da = addr(kAudioHardwarePropertyDevices); var sz: UInt32 = 0
AudioObjectGetPropertyDataSize(sys, &da, 0, nil, &sz)
var ids = [AudioObjectID](repeating: 0, count: Int(sz) / 4); AudioObjectGetPropertyData(sys, &da, 0, nil, &sz, &ids)
for id in ids {
    let t = get(id, addr(kAudioDevicePropertyTransportType), UInt32(0)).map(fourcc) ?? "?"
    let run = get(id, addr(kAudioDevicePropertyDeviceIsRunningSomewhere), UInt32(0)) ?? 0
    func chans(_ sc: AudioObjectPropertyScope) -> Int { var a = addr(kAudioDevicePropertyStreams, sc); var s: UInt32 = 0; AudioObjectGetPropertyDataSize(id, &a, 0, nil, &s); return Int(s) / 4 }
    print("  [\(id)] \(str(id, kAudioObjectPropertyName)) transport=\(t) inStreams=\(chans(kAudioObjectPropertyScopeInput)) outStreams=\(chans(kAudioObjectPropertyScopeOutput)) running=\(run)")
}
// macOS 14+: process objects tell which processes use audio input/output (P).
var pa = addr(kAudioHardwarePropertyProcessObjectList); var psz: UInt32 = 0
if AudioObjectGetPropertyDataSize(sys, &pa, 0, nil, &psz) == noErr {
    var procs = [AudioObjectID](repeating: 0, count: Int(psz) / 4); AudioObjectGetPropertyData(sys, &pa, 0, nil, &psz, &procs)
    var users: [String] = []
    for p in procs {
        let pid = get(p, addr(kAudioProcessPropertyPID), pid_t(0)) ?? 0
        let inRun = get(p, addr(kAudioProcessPropertyIsRunningInput), UInt32(0)) ?? 0
        let outRun = get(p, addr(kAudioProcessPropertyIsRunningOutput), UInt32(0)) ?? 0
        if inRun != 0 || outRun != 0 { users.append("pid \(pid) in=\(inRun) out=\(outRun) \(str(p, kAudioProcessPropertyBundleID))") }
    }
    print("Audio process objects: \(procs.count); currently using audio: \(users.isEmpty ? "none" : users.joined(separator: "; "))")
}
