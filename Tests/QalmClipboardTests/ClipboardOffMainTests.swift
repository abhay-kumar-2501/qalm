import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmClipboard

private func tiffData(width: Int = 4, height: Int = 3) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.tiffRepresentation!
}

/// Waits (suspending, so the main queue keeps running) until `done` holds or ~5 s pass.
@MainActor private func eventually(_ done: () -> Bool) async {
    for _ in 0..<500 where !done() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: Idle back-off

@MainActor struct IdleBackoffTests {
    @Test func intervalTableWithIdle() {
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: false, idleSeconds: 0) == 0.5)
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: false, idleSeconds: nil) == 0.5)
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: false, idleSeconds: 29.9) == 0.5)
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: false, idleSeconds: 30) == ClipboardMonitor.idleInterval)
        #expect(ClipboardMonitor.interval(source: .battery, lowPower: false, idleSeconds: 600) == ClipboardMonitor.idleInterval)
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: true, idleSeconds: 600) == ClipboardMonitor.idleInterval)
    }

    /// Budget: idle polling costs at most one wakeup every 3 s (was 2 /s on AC); active
    /// polling keeps its old rate so copy latency is unchanged while the user works.
    @Test func idleWakeupBudget() {
        for source in [PowerSource.ac, .battery] {
            for lowPower in [false, true] {
                let idle = ClipboardMonitor.interval(source: source, lowPower: lowPower, idleSeconds: 3_600)
                #expect(1 / idle <= 1.0 / 3.0)
                #expect(ClipboardMonitor.interval(source: source, lowPower: lowPower, idleSeconds: 0)
                        == ClipboardMonitor.interval(source: source, lowPower: lowPower))
            }
        }
    }

    @Test func slowsWhileIdleAndRecoversOnInput() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.monitor.scheduledInterval == 0.5)
        rig.idleSeconds.value = 45
        rig.monitor.tick()
        #expect(rig.monitor.scheduledInterval == ClipboardMonitor.idleInterval)
        #expect(rig.monitor.hasTimer)
        rig.idleSeconds.value = 0.2
        rig.monitor.tick()
        #expect(rig.monitor.scheduledInterval == 0.5)
    }

    @Test func copiesAreStillRecordedWhileIdle() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.idleSeconds.value = 120
        rig.pasteboard.copyText("scripted copy")
        rig.monitor.tick()
        #expect(rig.store.items.map(\.preview) == ["scripted copy"])
    }

    @Test func lockStillStopsTheTimerWhenIdle() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.idleSeconds.value = 120
        rig.monitor.tick()
        rig.power.change { $0.isScreenAsleepOrLocked = true }
        #expect(!rig.monitor.hasTimer)
        rig.monitor.tick()   // a stray tick while locked does not re-arm
        #expect(!rig.monitor.hasTimer)
    }
}

// MARK: Capture preparation (off the main actor in the app)

struct CapturePreparationTests {
    @Test func tiffBecomesPNGWithHeaderSize() throws {
        let prepared = try #require(RawCapture.tiff(tiffData(), fallback: nil).prepare())
        #expect(prepared.content.kind == .image)
        #expect(prepared.content.detail == "4×3")
        #expect(NSBitmapImageRep(data: prepared.content.data)?.pixelsWide == 4)
        #expect(prepared.hash == ClipboardStore.hash(of: prepared.content))
    }

    @Test func unreadableTIFFFallsBackToText() throws {
        let fallback = CapturedContent(kind: .text, data: Data("caption".utf8), plain: nil, preview: "caption", detail: nil)
        let prepared = try #require(RawCapture.tiff(Data("not an image".utf8), fallback: fallback).prepare())
        #expect(prepared.content == fallback)
        #expect(RawCapture.tiff(Data("not an image".utf8), fallback: nil).prepare() == nil)
    }

    @Test func oversizePNGIsDropped() {
        #expect(RawCapture.png(Data(count: ClipboardLimits.maxImageBytes + 1)).prepare() == nil)
    }

    @Test func readyContentOnlyGainsItsHash() throws {
        let content = CapturedContent(kind: .text, data: Data("hi".utf8), plain: nil, preview: "hi", detail: nil)
        let prepared = try #require(RawCapture.content(content).prepare())
        #expect(prepared.content == content)
        #expect(prepared.hash == ClipboardStore.hash(of: content))
    }
}

@MainActor struct MonitorImageTests {
    @Test func tiffOnlyCopyIsRecordedAsPNG() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText("ignored")   // bump the change count, then replace with a TIFF
        rig.pasteboard.text = nil
        rig.pasteboard.datas[PasteboardTypes.tiff] = tiffData(width: 5, height: 2)
        rig.pasteboard.declared = [PasteboardTypes.tiff]
        rig.monitor.tick()
        let item = rig.store.items.first
        #expect(item?.kind == .image)
        #expect(item?.detail == "5×2")
        #expect(item?.pixelWidth == 5)
    }
}

@MainActor struct BackgroundPipelineTests {
    /// A slow image followed by quick text copies lands in copy order, applied on main.
    @Test func resultsApplyInSubmissionOrder() async {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.load()
        let pipeline = BackgroundCapturePipeline()
        let big = tiffData(width: 1_600, height: 1_200)
        pipeline.submit(.tiff(big, fallback: nil)) { store.add($0.content, source: nil, hash: $0.hash) }
        for word in ["one", "two", "three"] {
            pipeline.submit(.content(text(word))) { store.add($0.content, source: nil, hash: $0.hash) }
        }
        #expect(store.items.isEmpty)   // latency budget: no conversion or hashing ran on the caller
        await eventually { store.items.count == 4 }
        #expect(store.items.map(\.preview) == ["three", "two", "one", "Image"])
        #expect(store.items.last?.detail == "1600×1200")
    }
}

// MARK: Debounced index

@MainActor struct DebouncedIndexTests {
    private func indexItemCount(_ directory: URL) -> Int? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("index.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [Any] else { return nil }
        return items.count
    }

    @Test func burstOfAddsIsOneWriteAfterTheDelay() async {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory, indexWriteDelay: 0.05)
        store.load()
        for word in ["a", "b", "c"] { store.add(text(word), source: nil) }
        #expect(store.hasPendingIndexWrite)
        #expect(indexItemCount(directory) == nil)   // nothing written yet
        await eventually { !store.hasPendingIndexWrite }
        #expect(indexItemCount(directory) == 3)
    }

    /// Budget: a burst of 50 copies, pins and touches costs one index rewrite, not 150.
    @Test func burstDiskBudget() async {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory, indexWriteDelay: 0.05)
        store.load()
        let before = store.indexWriteCount
        for i in 0..<50 {
            let item = store.add(text("copy \(i)"), source: nil)
            if let id = item?.id { store.setPinned(id: id, i % 10 == 0); store.touch(id: id) }
        }
        await eventually { !store.hasPendingIndexWrite }
        #expect(store.indexWriteCount - before == 1)
        #expect(indexItemCount(directory) == 50)
    }

    @Test func flushWritesImmediatelyAndReloads() {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory, indexWriteDelay: 60)
        store.load()
        store.add(text("kept"), source: nil)
        let id = store.items[0].id
        store.setPinned(id: id, true)
        store.flushPendingIndexWrite()
        #expect(!store.hasPendingIndexWrite)
        let reopened = ClipboardStore(directory: directory)
        reopened.load()
        #expect(reopened.items.map(\.preview) == ["kept"])
        #expect(reopened.items.first?.isPinned == true)
    }

    @Test func zeroDelayWritesOnEveryChange() {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.load()
        store.add(text("now"), source: nil)
        #expect(!store.hasPendingIndexWrite)
        #expect(indexItemCount(directory) == 1)
    }
}
