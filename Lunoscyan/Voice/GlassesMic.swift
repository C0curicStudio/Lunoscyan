// SPDX-License-Identifier: Apache-2.0
import Foundation
import AVFoundation
import AudioToolbox

/// Decodes the glasses' microphone (raw Opus, 16 kHz mono, 20 ms / 80-byte packets over BLE 0xB2)
/// into PCM buffers. This works with the phone locked, because the audio arrives as BLE data
/// rather than through the iPhone microphone (which iOS will not start from the background).
final class OpusStreamDecoder {
    static let sampleRate: Double = 16_000
    static let packetBytes = 80
    static let framesPerPacket: AVAudioFrameCount = 320 // 20 ms

    let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private let opusFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private var pending = Data()
    private(set) var decodedPackets = 0
    private(set) var failedPackets = 0

    init() {
        var asbd = AudioStreamBasicDescription(mSampleRate: Self.sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: UInt32(Self.framesPerPacket),
                                               mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        opusFormat = AVAudioFormat(streamDescription: &asbd)!
        converter = AVAudioConverter(from: opusFormat, to: pcmFormat)
        if converter == nil { Log.e("Mic", "系统不支持 Opus 解码") }
    }

    var isAvailable: Bool { converter != nil }

    /// Feeds raw 0xB2 bytes; returns decoded PCM buffers.
    func append(_ chunk: Data) -> [AVAudioPCMBuffer] {
        pending.append(chunk)
        var out: [AVAudioPCMBuffer] = []
        while pending.count >= Self.packetBytes {
            let packet = pending.prefix(Self.packetBytes)
            pending.removeFirst(Self.packetBytes)
            if let pcm = decode(Data(packet)) { out.append(pcm); decodedPackets += 1 } else { failedPackets += 1 }
        }
        return out
    }

    private func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let compressed = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { raw in
            compressed.data.copyMemory(from: raw.baseAddress!, byteCount: packet.count)
        }
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                               mDataByteSize: UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: Self.framesPerPacket * 2) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, outStatus in
            if supplied { outStatus.pointee = .noDataNow; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return compressed
        }
        if status == .error || pcm.frameLength == 0 { return nil }
        return pcm
    }
}
