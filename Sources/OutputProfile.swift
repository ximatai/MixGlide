import CoreAudio
import Foundation

/// Read-only eligibility for an app route, never evidence of audible playback.
/// Native system output selection is independent of this check.
enum OutputProfile: String, Sendable {
    case stereo, splitStereo, duplexCandidate, inputStreams, unverified, channelLayout, sampleFormat, mixedRates

    var allowsRouting: Bool { self == .stereo || self == .splitStereo || self == .duplexCandidate }

    var reason: String? {
        switch self {
        case .stereo, .splitStereo, .duplexCandidate: nil
        case .inputStreams: L10n.text("Input streams present")
        case .unverified: L10n.text("Stream layout unknown")
        case .channelLayout: L10n.text("Stereo output required")
        case .sampleFormat: L10n.text("Packed Float32 required")
        case .mixedRates: L10n.text("Sample rates differ")
        }
    }

    static func classify(inputCount: Int?, configuredChannels: UInt32?,
                         streams: [(start: UInt32, format: AudioStreamBasicDescription)]) -> Self {
        guard let inputCount else { return .unverified }
        guard inputCount == 0 else { return .inputStreams }
        guard let configuredChannels, let first = streams.first else { return .unverified }
        guard configuredChannels == 2 else { return .channelLayout }
        var next: UInt32 = 1
        for (start, format) in streams {
            guard start == next, (1...2).contains(format.mChannelsPerFrame) else { return .channelLayout }
            guard isFloat(format) else { return .sampleFormat }
            guard abs(format.mSampleRate - first.format.mSampleRate) < 1 else { return .mixedRates }
            next += format.mChannelsPerFrame
        }
        guard next == 3 else { return .channelLayout }
        return streams.count == 1 ? .stereo : .splitStereo
    }

    // Preflight only. The aggregate and disabled microphone slot must still
    // be verified before activation. Never use this for software master gain.
    static func canIsolateMonoInput(transport: UInt32, physical: AudioStreamBasicDescription,
                                    output: AudioStreamBasicDescription) -> Bool {
        [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
         kAudioDeviceTransportTypeUSB].contains(transport)
            && isFloat(physical) && physical.mChannelsPerFrame == 1
            && isFloat(output) && output.mChannelsPerFrame == 2
    }

    static func isFloat(_ f: AudioStreamBasicDescription) -> Bool {
        f.mFormatID == kAudioFormatLinearPCM && (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
        (f.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0 && (f.mFormatFlags & kAudioFormatFlagIsPacked) != 0 &&
        f.mBitsPerChannel == 32 && f.mSampleRate.isFinite && f.mSampleRate > 0 &&
        f.mChannelsPerFrame > 0 && f.mFramesPerPacket == 1 &&
        UInt64(f.mBytesPerFrame) == 4 * UInt64((f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0 ? 1 : f.mChannelsPerFrame) &&
        f.mBytesPerPacket == f.mBytesPerFrame
    }
}

struct OutputDevice: Identifiable, Equatable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    var profile: OutputProfile = .stereo
    var transport: UInt32 = 0
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var hasPhysicalInput: Bool { profile == .inputStreams || profile == .duplexCandidate }
    func menuName(in devices: [OutputDevice]) -> String {
        devices.contains { $0.name == name && $0.uid != uid }
            ? L10n.text("%1$@ (%2$@)", name, uid) : name
    }

    var menuTitle: String { profile.reason.map { L10n.text("%1$@ · %2$@", name, $0) } ?? name }
}
