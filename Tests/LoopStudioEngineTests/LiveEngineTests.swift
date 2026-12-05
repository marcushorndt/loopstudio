import AVFoundation
import Foundation
import Testing
import LoopStudioCore
@testable import LoopStudioEngine

private let rate = 48_000.0

/// A live engine fed by hand: the tests call the audio callback themselves, no sound card involved.
private final class Harness {
    let engine = LiveEngine(sampleRate: rate)
    let frames: Int
    let list: UnsafeMutableAudioBufferListPointer
    let channels: [UnsafeMutablePointer<Float>]
    var left: UnsafeMutablePointer<Float> { channels[0] }

    init(frames: Int = 512, channels count: Int = 2) {
        self.frames = frames
        list = AudioBufferList.allocate(maximumBuffers: count)
        channels = (0..<count).map { _ in .allocate(capacity: frames) }
        for (i, c) in channels.enumerated() { list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: c) }
    }

    deinit { channels.forEach { $0.deallocate() }; list.unsafeMutablePointer.deallocate() }

    func peak(_ channel: Int) -> Float { (0..<frames).reduce(0) { max($0, abs(channels[channel][$1])) } }

    /// One callback. Returns the peak of the left channel.
    @discardableResult
    func callback() -> Float {
        engine.render(frameCount: frames, bufferList: list.unsafeMutablePointer, host: 0)
        return (0..<frames).reduce(0) { max($0, abs(left[$1])) }
    }
}

/// A project with one audio track that plays a steady 0.5 for four seconds, optionally to a direct port.
private func plan(direct: Bool = false) -> RenderPlan {
    var project = Project(name: "L", sampleRate: rate)
    let bank = AudioBank()
    let n = Int(4 * rate)
    let asset = Asset(sha256: "live", name: "dc", frames: Int64(n), sampleRate: rate, channels: 2)
    try! Command.addAsset(asset: asset).apply(to: &project)
    bank.insert(PCMBuffer(samples: [Array(repeating: 0.5, count: n), Array(repeating: 0.5, count: n)], sampleRate: rate), for: asset.id)
    let t = Track(name: "A", kind: .audio)
    try! Command.insertTrack(track: t, index: 0).apply(to: &project)
    var c = project.makeAudioClip(asset: asset.id, start: 0, length: 7680)
    c.fadeInMs = 0; c.fadeOutMs = 0
    try! Command.insertClip(track: t.id, clip: .audio(c)).apply(to: &project)
    if direct { try! Command.setHardwareOutput(id: t.id, port: project.ports[1].id).apply(to: &project) }
    return RenderPlan.compile(project, bank: bank)
}

@Test func livePlaybackAdvancesTheClocksAndSounds() {
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: plan()))
    #expect(h.callback() == 0, "stopped: no clip plays")
    #expect(h.engine.positionFrame == 0)
    h.engine.play()
    let peak = h.callback()
    #expect(abs(peak - 0.5) < 0.01)
    #expect(h.engine.positionFrame == 512 && h.engine.sessionFrame == 512)
    h.engine.pause()
    h.callback()
    #expect(h.engine.positionFrame == 512, "paused: the clock stands")
}

@Test func aTimedStartWaitsInSilenceUntilItsHostTimeThenPlays() {
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: plan()))
    // The callback's `host` is when its buffer sounds: start three blocks and a half after the first one.
    let t0 = mach_absolute_time()
    func host(_ block: Int) -> UInt64 { t0 &+ HostClock.ticks(fromSeconds: Double(block * 512) / rate) }
    h.engine.play(atHost: t0 &+ HostClock.ticks(fromSeconds: 3.5 * 512 / rate))
    #expect(h.engine.isCountingIn && !h.engine.isPlaying)
    for block in 0..<3 {
        h.engine.render(frameCount: 512, bufferList: h.list.unsafeMutablePointer, host: host(block))
        #expect(h.peak(0) == 0, "block \(block) waits in silence, with no click")
    }
    h.engine.render(frameCount: 512, bufferList: h.list.unsafeMutablePointer, host: host(3))
    #expect(h.left[255] == 0 && abs(h.left[256] - 0.5) < 0.01, "the sound begins at the frame of the host time")
    #expect(h.engine.isPlaying && h.engine.positionFrame == 256)
    // A time already past starts at once.
    h.engine.pause()
    h.engine.play(atHost: t0)
    h.engine.render(frameCount: 512, bufferList: h.list.unsafeMutablePointer, host: host(10))
    #expect(abs(h.left[0] - 0.5) < 0.01)
}

@Test func aSeekBetweenCallbacksWinsAndMetersReachTheControlThread() {
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: plan()))
    h.engine.play()
    h.callback()
    h.engine.seek(to: 48_000)
    h.callback()
    #expect(h.engine.positionFrame == 48_512)
    #expect(h.engine.takePeak(node: 0) > 0.4 || h.engine.takePeak(node: 1) > 0.4, "a meter got the peak")
}

@Test func controlThreadsNeverWaitForARender() async {
    // A render runs while other threads seek, swap renderers and send notes. Nothing crashes, and the
    // clocks stay inside the song.
    let h = Harness(frames: 256)
    let p = plan()
    h.engine.setRenderer(Renderer(plan: p))
    h.engine.play()
    let engine = h.engine
    let control = Task.detached {
        for i in 0..<300 {
            if i % 3 == 0 { engine.seek(to: Int64(i * 100)) }
            if i % 7 == 0 { engine.setRenderer(Renderer(plan: p)) }
            engine.sendLiveMIDI(track: TrackID(), 0x90, 60, 100)
            _ = engine.takePeak(node: 0)
        }
    }
    for _ in 0..<600 { h.callback() }
    await control.value
    #expect(h.engine.positionFrame >= 0 && h.engine.positionFrame < 600 * 256 + 30_000)
}

@Test func onAStereoOutputADirectPortPlaysOnTheMasterPair() {
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: plan(direct: true)))
    h.engine.play()
    #expect(abs(h.callback() - 0.5) < 0.01, "two channels only: the port folds onto the master pair")
}

@Test func onAFourChannelCardADirectPortPlaysOnItsOwnPair() {
    let h = Harness(channels: 4)
    let p = plan(direct: true)
    h.engine.setRenderer(Renderer(plan: p))
    h.engine.setRoutes(channels: 4, left: 0, right: 1, ports: [p.outputPorts[0]: (2, 3)])
    h.engine.play()
    h.callback()
    #expect(h.peak(0) == 0 && h.peak(1) == 0, "the master pair is silent")
    #expect(abs(h.peak(2) - 0.5) < 0.01 && abs(h.peak(3) - 0.5) < 0.01, "the port plays on channels 3 and 4")
}

@Test func metersKeepLeftAndRightApart() {
    // A clip panned hard left: the left meter gets the signal, the right one stays near silent.
    var project = Project(name: "M", sampleRate: rate)
    let bank = AudioBank()
    let n = Int(rate)
    let asset = Asset(sha256: "pan", name: "dc", frames: Int64(n), sampleRate: rate, channels: 2)
    try! Command.addAsset(asset: asset).apply(to: &project)
    bank.insert(PCMBuffer(samples: [Array(repeating: 0.5, count: n), Array(repeating: 0.5, count: n)], sampleRate: rate), for: asset.id)
    let t = Track(name: "A", kind: .audio, pan: -1)
    try! Command.insertTrack(track: t, index: 0).apply(to: &project)
    var c = project.makeAudioClip(asset: asset.id, start: 0, length: 3840)
    c.fadeInMs = 0; c.fadeOutMs = 0
    try! Command.insertClip(track: t.id, clip: .audio(c)).apply(to: &project)
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: RenderPlan.compile(project, bank: bank)))
    h.engine.play()
    h.callback()
    let track = h.engine.takePeaks(node: 0), master = h.engine.takePeaks(node: 1)
    #expect(track.left > 0.4 && track.right < 0.05)
    #expect(master.left > 0.4 && master.right < 0.05)
}

@Test func theLoopJumpsBackOnlyWhenThePlayheadReachesItsEndFromInside() {
    let h = Harness()
    h.engine.setRenderer(Renderer(plan: plan()))
    h.engine.setLoop(0..<4_800)
    // Started after the loop: the song plays straight on.
    h.engine.seek(to: 10_000)
    h.engine.play()
    for _ in 0..<4 { h.callback() }
    #expect(h.engine.positionFrame == 10_000 + 4 * 512)
    // Started inside: at the loop end it jumps back to the loop start.
    h.engine.seek(to: 4_000)
    for _ in 0..<4 { h.callback() }
    #expect(h.engine.positionFrame == 4 * 512 - 800)
}
