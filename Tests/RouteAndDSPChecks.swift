import CoreAudio
import Foundation

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: @autoclosure () -> Bool, _ description: String) throws {
    guard condition() else { throw CheckFailure(description: description) }
}

@main
enum RouteAndDSPChecks {
    static func main() throws {
        try checkExplicitOutput()
        try checkSupersededPreparation()
        try checkExplicitTapRetention()
        try checkHoldCleanupAfterMuteFailure()
        try checkDisconnectionPreference()
        try checkOutputFence()
        try checkSystemOutput()
        try checkMuteAndReset()
        try checkFloatFormatContract()
        try checkFirstBufferAndSingleChannelInput()
        print("PASS: superseded B preparation cleanup, sticky scan/retry, explicit source tap retention, hard output fence")
        print("PASS: explicit UID disconnect/reconnect, system default changes, persisted mute/gain, customization release predicate, Float32 format, first-buffer gain, single-channel signal and IO counters")
    }

    private static let speaker = OutputDevice(id: 10, uid: "speaker", name: "Built-in Output")
    private static let headset = OutputDevice(id: 20, uid: "headset", name: "Headphones")

    private static func checkSupersededPreparation() throws {
        let intent = RouteRevision()
        let a = intent.advance()
        var events: [String] = []
        try require(intent.finishPreparation(a, activate: { events.append("activate A") },
                                             discard: { events.append("discard A") }), "A starts")
        let b = intent.advance()
        var pending = PendingRouteWork()
        pending.enqueue(scan: true, retry: true)
        let c = intent.advance()  // Arrives while fake B is still inside HAL start.
        pending.enqueue(scan: false, retry: false)
        let work = pending.take()
        try require(work?.scan == true && work?.retry == true && pending.take() == nil, "coalescing keeps scan and retry")
        let acceptedB = intent.finishPreparation(b, activate: { events.append("activate B") },
                                                   discard: { events.append("discard B output") })
        do {
            _ = try intent.finishPreparation(b, activate: { events.append("activate failed B") },
                                             discard: { throw CheckFailure(description: "simulated unregister failure") })
            throw CheckFailure(description: "discard must surface a cleanup failure")
        } catch let error as CheckFailure {
            try require(error.description == "simulated unregister failure", "superseded cleanup errors reach the owner")
        }
        try require(!acceptedB, "B cannot open gain or report completion")
        try require(!intent.commit(b, { events.append("restart B") }), "stale recovery cannot reopen B")
        try require(intent.finishPreparation(c, activate: { events.append("activate C") },
                                             discard: { events.append("discard C") }), "C starts")
        try require(events == ["activate A", "discard B output", "activate C"], "only current preparations activate")
    }

    private static func checkExplicitTapRetention() throws {
        let preset = Preference(outputUID: headset.uid, name: "Test Source")
        try require(decideRoute(preset, devices: [speaker], defaultID: speaker.id) == .wait, "missing output waits")
        try require(retainExplicitTap(enabled: true, preference: preset, tracked: [7], live: nil), "failed inventory retains source")
        try require(retainExplicitTap(enabled: true, preference: preset, tracked: [7], live: [7]), "unclassified live process retains source")
        try require(!retainExplicitTap(enabled: true, preference: preset, tracked: [7], live: [8]), "confirmed exit releases source")
        try require(!retainExplicitTap(enabled: false, preference: preset, tracked: [7], live: [7]), "user pause releases source")
    }

    private static func checkOutputFence() throws {
        let state = AMCreate(48000, 0)!
        defer { AMDestroy(state) }
        var input = [Float](repeating: 1, count: 1024)
        var output = [Float](repeating: 0, count: 1024)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var source = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: inBytes.baseAddress))
                var target = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: outBytes.baseAddress))
                AMSetGain(state, 1)
                _ = AMIOProc(0,nil,&source,nil,&target,nil,UnsafeMutableRawPointer(state))
                AMFenceOutput(state)
                AMSetGain(state, 1) // Even a late gain update cannot revive a fenced callback.
                _ = AMIOProc(0,nil,&source,nil,&target,nil,UnsafeMutableRawPointer(state))
            }
        }
        try require(output.allSatisfy { $0 == 0 } && AMRenderedFrames(state) == 512, "fenced callbacks write only zero; they cannot report new rendered frames")
    }

    private enum HoldFailure: Error, Equatable { case mute, stop }

    private static func checkHoldCleanupAfterMuteFailure() throws {
        for stopFails in [false, true] {
            var events: [String] = []
            do {
                try holdRoute(fence: { events.append("fence") }, muteSource: {
                    events.append("mute")
                    throw HoldFailure.mute
                }, stopOutput: {
                    events.append("stop")
                    if stopFails { throw HoldFailure.stop }
                })
                throw CheckFailure(description: "hold must report failure")
            } catch let error as HoldFailure {
                try require(error == (stopFails ? .stop : .mute), "cleanup failure must take priority")
            }
            try require(events == ["fence", "mute", "stop"], "stop even when source mute failed")
        }
        print("PASS: output teardown attempted after source mute failure; cleanup error retains priority")
    }

    private static func checkDisconnectionPreference() throws {
        let old = Data(#"{"name":"Probe","volume":41,"muted":true,"outputUID":"headset"}"#.utf8)
        var choice = try JSONDecoder().decode(Preference.self, from: old)
        try require(choice.outputName == nil && choice.volume == 41 && choice.muted, "old preferences still decode")
        choice.outputName = "A long remembered headset name"
        let saved = try JSONDecoder().decode(Preference.self, from: JSONEncoder().encode(choice))
        try require(saved.outputName == choice.outputName && saved.outputUID == headset.uid, "remember label and UID")
        let duplex = OutputDevice(id: headset.id, uid: headset.uid, name: headset.name, hasPhysicalInput: true)
        try require(decideRoute(saved, devices: [speaker, duplex], defaultID: speaker.id) == .wait, "changed profile cannot fall back")
        try require(decideRoute(Preference(name: "Probe"), devices: [speaker, duplex], defaultID: duplex.id) == .wait, "unsupported system device waits")
        let reconnected = OutputDevice(id: 30, uid: headset.uid, name: "New headset label")
        try require(decideRoute(saved, devices: [speaker, reconnected], defaultID: speaker.id) == .explicit(30), "reconnect resolves UID, never label")
        print("PASS: legacy preference, remembered output name, no duplex fallback, reconnect by UID")
    }

    private static func checkExplicitOutput() throws {
        let preset = Preference(outputUID: headset.uid, name: "Test Source")
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: speaker.id) == .explicit(headset.id),
            "A configured UID must override the default even when the default is available."
        )
        try require(
            decideRoute(preset, devices: [speaker], defaultID: speaker.id) == .wait,
            "A missing explicit headset must never select the default speaker."
        )
        let misleadingName = OutputDevice(id: 21, uid: "replacement", name: headset.name)
        try require(
            decideRoute(preset, devices: [speaker, headset, misleadingName], defaultID: misleadingName.id) == .explicit(headset.id),
            "An available explicit output must stay selected when the system default changes."
        )
        try require(
            decideRoute(preset, devices: [speaker, misleadingName], defaultID: speaker.id) == .wait,
            "A duplicate display name must never match the saved UID."
        )
        let reconnected = OutputDevice(id: 22, uid: headset.uid, name: "Renamed Headphones")
        try require(
            decideRoute(preset, devices: [speaker, reconnected], defaultID: speaker.id) == .explicit(reconnected.id),
            "A reconnected headset must resolve by UID even when its object ID and name change."
        )
    }

    private static func checkSystemOutput() throws {
        let preset = Preference(volume: 40, name: "Test Source")
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: speaker.id) == .follow(speaker.id),
            "An app that follows the system must use the available default."
        )
        try require(
            decideRoute(preset, devices: [speaker, headset], defaultID: headset.id) == .follow(headset.id),
            "An app that follows the system must change target when the default changes."
        )
        try require(
            decideRoute(preset, devices: [headset], defaultID: speaker.id) == .wait,
            "A missing or unsupported default must not select a different device."
        )

        var manualFallback = Preference(volume: 40, outputUID: headset.uid, name: "Test Source")
        manualFallback.outputUID = nil
        try require(
            decideRoute(manualFallback, devices: [speaker], defaultID: speaker.id) == .follow(speaker.id),
            "An explicit user change back to system output must allow the current default."
        )
    }

    private static func checkMuteAndReset() throws {
        let muted = Preference(volume: 37, muted: true, outputUID: headset.uid, name: "Test Source")
        let stored = try JSONEncoder().encode(muted)
        var restored = try JSONDecoder().decode(Preference.self, from: stored)
        try require(restored == muted, "A persisted preference must retain volume, mute and output UID.")
        try require(restored.gain == 0, "Mute must apply zero gain from the persisted preference.")
        restored.muted = false
        try require(restored.volume == 37 && abs(restored.gain - 0.37) < 0.000_001, "Unmute must restore the pre-mute gain.")

        restored.volume = 100
        try require(restored.customized, "An explicit output at full volume still requires routing.")
        restored.outputUID = nil
        try require(!restored.customized, "Full volume, unmuted, system output must clear the customization predicate.")
        restored.muted = true
        try require(restored.customized, "Mute alone must still require routing.")
        restored.muted = false
        restored.volume = 0
        try require(restored.customized && restored.gain == 0, "A zero-volume slider value must remain a customization.")
    }

    private static func checkFloatFormatContract() throws {
        var stereo = AudioStreamBasicDescription()
        stereo.mSampleRate = 48_000
        stereo.mFormatID = kAudioFormatLinearPCM
        stereo.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        stereo.mBytesPerPacket = 8
        stereo.mFramesPerPacket = 1
        stereo.mBytesPerFrame = 8
        stereo.mChannelsPerFrame = 2
        stereo.mBitsPerChannel = 32
        try require(HAL.isFloat(stereo), "Packed native Float32 interleaved stereo must be accepted.")

        var planar = stereo
        planar.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        planar.mBytesPerPacket = 4
        planar.mBytesPerFrame = 4
        try require(HAL.isFloat(planar), "Packed native Float32 planar stereo must be accepted.")

        var invalid = stereo
        invalid.mFormatFlags |= kAudioFormatFlagIsBigEndian
        try require(!HAL.isFloat(invalid), "Non-native byte order must be rejected before raw Float32 rendering.")
        invalid = stereo
        invalid.mBytesPerFrame = 4
        invalid.mBytesPerPacket = 4
        try require(!HAL.isFloat(invalid), "An inconsistent interleaved stride must be rejected.")
    }

    private static func checkFirstBufferAndSingleChannelInput() throws {
        guard let render = AMCreate(48_000, 0) else {
            throw CheckFailure(description: "Render state could not be created with lock-free atomics.")
        }
        defer { AMDestroy(render) }

        let frameCount = 1_024
        var input = (0..<(frameCount * 2)).map { $0.isMultiple(of: 2) ? Float(1) : Float(0) }
        var output = [Float](repeating: -1, count: input.count)
        func renderBuffer(withInput: Bool = true) -> OSStatus {
            input.withUnsafeMutableBytes { samples in
                output.withUnsafeMutableBytes { rendered in
                    var inList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(samples.count), mData: withInput ? samples.baseAddress : nil)
                    )
                    var outList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(rendered.count), mData: rendered.baseAddress)
                    )
                    return AMIOProc(0, nil, &inList, nil, &outList, nil, UnsafeMutableRawPointer(render))
                }
            }
        }

        AMSetGain(render, 0)
        try require(renderBuffer() == noErr, "The first synthetic callback failed.")
        try require(output.allSatisfy { $0 == 0 }, "An initially muted route must render silence from its first frame.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount), "Signal on one input channel must count even when output is muted.")

        AMSetGain(render, 0.37)
        try require(renderBuffer() == noErr, "The synthetic unmute callback failed.")
        try require(output.allSatisfy { $0 >= 0 && $0 <= 0.37 }, "Unmute must not exceed the configured gain.")
        try require(output.indices.filter { !$0.isMultiple(of: 2) }.allSatisfy { output[$0] == 0 }, "The silent channel must stay silent.")
        try require(abs(output[output.count - 2] - 0.37) < 0.000_001, "The sounding channel must reach the restored gain.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 2), "Single-channel signal must be counted through unmute.")

        input = input.indices.map { $0.isMultiple(of: 2) ? Float(0) : Float(-1) }
        try require(renderBuffer() == noErr, "The right-only synthetic callback failed.")
        try require(output[output.count - 2] == 0, "A right-only input must leave the left channel silent.")
        try require(abs(output[output.count - 1] + 0.37) < 0.000_001, "A right-only input must keep its channel and polarity.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 3), "Right-only signal must also be counted.")

        try require(renderBuffer(withInput: false) == noErr, "The null-input callback failed.")
        try require(output.allSatisfy { $0 == 0 }, "A missing input buffer must clear output.")
        try require(AMCallbacks(render) == 4, "A no-input callback must still count as an IO callback.")
        try require(AMRenderedFrames(render) == UInt64(frameCount * 3), "A no-input callback must not count as rendered frames.")
        try require(AMNonzeroFrames(render) == UInt64(frameCount * 3), "A no-input callback must not count as source signal.")
    }
}
