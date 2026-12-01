import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Pure logic of the System probes, with strings recorded on the target Mac (MacBook Air M4).
struct SystemProbeTests {
    // MARK: Identity

    @Test func osVersionDropsAZeroPatch() {
        #expect(SystemIdentityProbe.osVersionText(major: 26, minor: 5, patch: 2) == "macOS 26.5.2")
        #expect(SystemIdentityProbe.osVersionText(major: 26, minor: 5, patch: 0) == "macOS 26.5")
    }

    @Test func identityLeavesAreAbsentWhenUnreadable() {
        let all = SystemIdentityProbe.build(model: "Mac16,12", chip: "Apple M4", major: 26, minor: 5, patch: 2, build: "25F84")
        #expect(all.map(\.id) == ["system.model", "system.chip", "system.osVersion", "system.build"])
        #expect(all[1].value.text == "Apple M4")
        let partial = SystemIdentityProbe.build(model: nil, chip: "", major: 15, minor: 0, patch: 0, build: nil)
        #expect(partial.map(\.id) == ["system.osVersion"])
    }

    @Test func serialIsMaskedAndIdentifying() {
        let probe = SystemSerialProbe()
        let d = probe.discover()
        #expect(d.count == 1 && d[0].isIdentifying)
        #expect(d[0].source == .undocumentedKey("IOPlatformExpertDevice.IOPlatformSerialNumber"))
        #expect(probe.sample().first?.value.text == "•••••••••• (hidden)")
        #expect(probe.onDemand["system.serial"] == .reveal)
        #expect(!probe.isOnDemandOnly)                  // the mask is still sampled
        #expect(probe.reveal("system.model") == nil)
    }

    // MARK: Uptime

    @Test func uptimeIsWallClockSinceBootAndAwakeIsSeparate() {
        let boot = Date(timeIntervalSince1970: 1_000)
        let now = Date(timeIntervalSince1970: 1_000 + 3_600.4)
        let r = SystemUptimeProbe.read(boot: boot, awake: 3_000.2, now: now)
        #expect(r.first { $0.id == "system.uptime" }?.value.number == 3_600)
        #expect(r.first { $0.id == "system.awakeTime" }?.value.number == 3_000)
        #expect(r.first { $0.id == "system.bootTime" }?.value.text?.contains("19") == true)
        #expect(SystemUptimeProbe.read(boot: nil, awake: 5).map(\.id) == ["system.awakeTime"])
    }

    // MARK: Wake reason

    @Test func decodesTheRecordedWakeReason() {
        let raw = "smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty RTP.multi-touch"
        #expect(SystemWakeInfoProbe.decodeWakeReason(raw) == "lid opened, trackpad touched")
        let text = SystemWakeInfoProbe.wakeReasonText(raw: raw)
        #expect(text == "lid opened, trackpad touched\nRaw: \(raw)")
    }

    @Test func decodesOtherWakeSourcesAndKeepsUnknownRaw() {
        #expect(SystemWakeInfoProbe.decodeWakeReason("RTC (Alarm) ARPT") == "scheduled wake, Wi-Fi activity")
        #expect(SystemWakeInfoProbe.decodeWakeReason("EC.LidOpen EC.LidOpen") == "lid opened")
        #expect(SystemWakeInfoProbe.wakeReasonText(raw: "XYZ.mystery") == "XYZ.mystery")
        #expect(SystemWakeInfoProbe.wakeReasonText(raw: "  \n") == nil)
    }

    @Test func wakeInfoReadings() {
        let r = SystemWakeInfoProbe.read(sleep: Date(timeIntervalSince1970: 1_796_120_315),
                                         wake: Date(timeIntervalSince1970: 1_796_120_369),
                                         wakeReason: "lid", sleepReason: "Clamshell Sleep")
        #expect(r.map(\.id) == ["system.lastSleep", "system.lastWake", "system.wakeReason", "system.sleepReason"])
        #expect(r[3].value.text == "Clamshell Sleep")
        #expect(SystemWakeInfoProbe.read(sleep: nil, wake: nil, wakeReason: nil, sleepReason: "").isEmpty)
    }

    // MARK: pmset log tail

    static let pmsetFixture = """
    Sleep/Wakes since boot at 2026-11-26 18:19:57:
    2026-12-01 05:18:27 -0500 Sleep               \tEntering DarkWake state due to 'Notification Wake Back to Sleep':TCPKeepAlive=active Using AC (Charge:14%)
    2026-12-01 05:18:33 -0500 Sleep               \tEntering Sleep state due to 'Notification Wake Back to Sleep':TCPKeepAlive=active Using AC (Charge:14%) 56 secs
    2026-12-01 05:18:35 -0500 PM Client Acks      \tDelays to Sleep notifications: [AirPort configd plug-in is slow(1062 ms)]
    2026-12-01 05:19:29 -0500 Wake                \tWake from Deep Idle [CDNVA] : due to smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty RTP.multi-touch/UserActivity Assertion Using AC (Charge:14%)
    2026-12-01 05:19:29 -0500 WakeDetails         \tDriverReason:smc.sysState.Wake(0x70070000) - DriverDetails:
    2026-12-01 05:19:29 -0500 WakeTime            \tWakeTime: 0.180 sec
    2026-12-01 05:20:00 -0500 DarkWake            \tDarkWake from Normal Sleep [CDNVA] : due to EC.LidOpen/Time
    2026-12-01 05:21:00 -0500 Assertions          \tPID 1 Created PreventUserIdleSystemSleep
    """

    @Test func pmsetTailKeepsOnlySleepWakeAndDarkWake() throws {
        let tail = try #require(SystemPowerLogProbe.tail(Self.pmsetFixture))
        let lines = tail.split(separator: "\n")
        #expect(lines.count == 4)
        #expect(lines[0].hasPrefix("2026-12-01 05:18:27 -0500 Sleep Entering DarkWake state"))
        #expect(lines[2].contains("Wake from Deep Idle"))
        #expect(lines[3].contains("DarkWake from Normal Sleep"))
        #expect(!tail.contains("WakeDetails") && !tail.contains("Assertions") && !tail.contains("  "))
    }

    @Test func pmsetTailKeepsTheLastNLinesAndCutsLongOnes() throws {
        let many = (0..<100).map { String(format: "2026-12-01 05:%02d:00 -0500 Wake \tWake number %d", $0 % 60, $0) }.joined(separator: "\n")
        let tail = try #require(SystemPowerLogProbe.tail(many, count: 30))
        let lines = tail.split(separator: "\n")
        #expect(lines.count == 30 && lines.last?.hasSuffix("Wake number 99") == true && lines.first?.hasSuffix("Wake number 70") == true)
        let long = "2026-12-01 05:00:00 -0500 Sleep \t" + String(repeating: "x", count: 400)
        #expect(SystemPowerLogProbe.tail(long)?.count == 180)
        #expect(SystemPowerLogProbe.tail("nothing useful\n") == nil)
    }

    @Test func powerLogIsReadOnlyOnDemand() {
        let probe = SystemPowerLogProbe()
        #expect(probe.isOnDemandOnly)
        #expect(probe.onDemand["system.powerLog"] == .load)
        #expect(probe.sample().isEmpty)                  // never on a schedule
        if let d = probe.discover().first { #expect(d.maxDemand == .event) }
    }

    // MARK: Sleep log and state

    @Test func sleepLogKeepsTheLast50() {
        var log = SleepLog()
        for i in 0..<60 { log.append("event \(i)", at: Date(timeIntervalSince1970: Double(i))) }
        #expect(log.entries.count == 50)
        #expect(log.entries.first?.event == "event 10" && log.entries.last?.event == "event 59")
        let utc = TimeZone(identifier: "UTC")!
        #expect(log.text(timeZone: utc).split(separator: "\n").first == "01-01 00:00:10 event 10")
        #expect(SleepLog().text() == "No sleep or wake events since launch")
    }

    @Test func sleepSessionStateMachine() {
        var s = SystemSleepSessionProbe.State()
        let t = Date(timeIntervalSince1970: 0)
        #expect(s.stateText == "Awake" && !s.locked)
        SystemSleepSessionProbe.apply(.screensSleep, to: &s, at: t)
        #expect(s.stateText == "Display off")
        SystemSleepSessionProbe.apply(.willSleep, to: &s, at: t)
        #expect(s.stateText == "Asleep")
        SystemSleepSessionProbe.apply(.screensWake, to: &s, at: t)
        #expect(s.stateText == "Asleep")
        SystemSleepSessionProbe.apply(.didWake, to: &s, at: t)
        #expect(s.stateText == "Awake")
        SystemSleepSessionProbe.apply(.locked, to: &s, at: t)
        #expect(s.locked)
        SystemSleepSessionProbe.apply(.unlocked, to: &s, at: t)
        SystemSleepSessionProbe.apply(.sessionResign, to: &s, at: t)
        #expect(s.locked)
        SystemSleepSessionProbe.apply(.sessionBecome, to: &s, at: t)
        #expect(!s.locked && s.log.entries.count == 8)
        let r = SystemSleepSessionProbe.readings(s)
        #expect(r.map(\.id) == ["system.sleepState", "system.sessionLocked", "system.sleepLog"])
    }

    // MARK: Clock

    @Test func clockFormatsLocalTimeWithZone() {
        let date = Date(timeIntervalSince1970: 1_796_120_369)
        #expect(SystemClockProbe.format(date, timeZone: TimeZone(identifier: "America/Toronto")!)
                == "Tue 1 Dec 2026, 05:19:29 (UTC-5, America/Toronto)")
        #expect(SystemClockProbe.format(date, timeZone: TimeZone(identifier: "Asia/Kolkata")!)
                == "Tue 1 Dec 2026, 15:49:29 (UTC+5:30, Asia/Kolkata)")
    }

    // MARK: Apps

    @Test func appTexts() {
        #expect(SystemAppsProbe.frontmostText(name: "Safari", bundleID: "com.apple.Safari") == "Safari (com.apple.Safari)")
        #expect(SystemAppsProbe.frontmostText(name: nil, bundleID: nil) == "Unknown")
        #expect(SystemAppsProbe.frontmostText(name: "Tool", bundleID: "") == "Tool")
        #expect(SystemAppsProbe.runningText(names: ["Mail", "finder", "Safari"]) == "3 apps: finder, Mail, Safari")
        #expect(SystemAppsProbe.runningText(names: ["Only"]) == "1 app: Only")
        #expect(SystemAppsProbe.runningText(names: []) == "0 apps")
        #expect(SystemAppsProbe.runningText(names: ["a", "b", "c"], limit: 2) == "3 apps: a, b, +1 more")
    }

    // MARK: Idle and footprint

    @Test func idleSanitizing() {
        #expect(SystemIdleProbe.sanitize(12.4) == 12)
        #expect(SystemIdleProbe.sanitize(-1) == nil)
        #expect(SystemIdleProbe.sanitize(.nan) == nil)
        #expect(SystemIdleProbe.sanitize(1e12) == nil)
    }

    @Test func footprintFormatting() {
        #expect(SystemAppFootprintProbe.format(footprintBytes: 41_200_000, cpuSeconds: 1.84, threads: 12)
                == "Memory 41.2 MB · CPU 1.84 s · 12 threads")
        #expect(SystemAppFootprintProbe.format(footprintBytes: 1_520_000_000, cpuSeconds: 185, threads: 1)
                == "Memory 1.52 GB · CPU 3 min 05 s · 1 thread")
        #expect(SystemAppFootprintProbe.cpu(7_620) == "2 h 07 min")
        #expect(SystemAppFootprintProbe.format(footprintBytes: 1, cpuSeconds: 0, threads: nil) == "Memory 0.0 MB · CPU 0.00 s")
    }

    @Test func footprintReadsThisProcess() {
        let probe = SystemAppFootprintProbe()
        #expect(probe.discover().count == 1)
        #expect((SystemAppFootprintProbe.threadCount() ?? 0) >= 1)
        #expect(probe.sample().first?.value.text?.hasPrefix("Memory ") == true)
    }

    // MARK: Next event

    @Test func nextEventFormatting() {
        let tz = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_120_369) // Tue 1 Dec 2026 10:19:29 UTC
        let hour: TimeInterval = 3_600
        #expect(SystemNextEventProbe.format(start: now + hour, title: "Standup", now: now, timeZone: tz) == "Today 11:19 · Standup")
        #expect(SystemNextEventProbe.format(start: now + 24 * hour, title: nil, now: now, timeZone: tz) == "Tomorrow 10:19 · Untitled")
        #expect(SystemNextEventProbe.format(start: now + 72 * hour, title: "Review", now: now, timeZone: tz) == "Fri 10:19 · Review")
        #expect(SystemNextEventProbe.format(start: now - 60, title: "Call", now: now, timeZone: tz) == "Now · Call")
    }

    @Test func nextEventValueIsEpochTitleCalendar() {
        let start = Date(timeIntervalSince1970: 1_796_124_000.7)
        #expect(SystemNextEventProbe.machineText(start: start, title: "Stand\tup", calendar: "Work") == "1796124000\tStand up\tWork")
        #expect(SystemNextEventProbe.machineText(start: start, title: "", calendar: nil) == "1796124000\tUntitled\t")
    }
}
