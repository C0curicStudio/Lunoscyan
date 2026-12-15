// SPDX-License-Identifier: Apache-2.0
// Ported from CyanBridge TuneBudsProtocol.kt / TuneBudsPhotoAssembler.kt (Apache-2.0), rewritten in Swift.
import Foundation

enum TBFrameType: UInt8 { case request = 1, response = 2, notification = 3 }

struct TBFrame {
    let sequence: Int
    let command: Int
    let type: TBFrameType
    let payload: Data
}

struct TBStorage: Equatable { let usedMiB: UInt32; let freeMiB: UInt32 }
struct TBMediaCounts: Equatable {
    let images: UInt32, videos: UInt32, audio: UInt32
    var total: UInt32 { images + videos + audio }
}

/// Bluetrum AB Mate command protocol (TuneBuds / xk one Pro glasses).
enum TB {
    static let defaultPacketSize = 20
    static let headerSize = 5

    // BLE companion service
    static let serviceUUID = "FDB3"
    static let writeUUID = "FF17"
    static let notifyUUID = "FF18"
    static let companyIds: Set<UInt16> = [0x475A, 0x455A, 0x535A, 0x4D5A]

    static let cmdDeviceInfo = 0x27
    static let cmdCameraCoprocessorInfo = 0xE0
    static let cmdCameraOn = 0xE1
    static let cmdCameraClose = 0xE2
    static let cmdAiPicture = 0xE3
    static let cmdStartVideo = 0xE4
    static let cmdStartAudio = 0xE5
    static let cmdConfigureWifi = 0xE6
    static let cmdFileManager = 0xE7
    static let cmdStartRtsp = 0xE8
    static let cmdCoprocessorVersion = 0xE9
    static let cmdStorage = 0xEA
    static let cmdWifiState = 0xEC
    static let cmdMediaCounts = 0xEF
    static let cmdSetTime = 0xF0
    static let cmdP2pAddress = 0xF2
    static let cmdWorkState = 0xF6
    static let cmdAiChatState = 0xB0
    static let cmdAiRecordData = 0xB2

    static let infoBattery = 0x01
    static let infoFirmware = 0x02
    static let infoMaxPacket = 0xFF
    static let infoAiKit = 0xA0
    static let infoSerial = 0x85
    static let infoModel = 0x86
    static let infoVideoLimit = 0x82
    static let infoAudioLimit = 0x83
    static let infoWifiSupport = 0xA3
    static let infoSupportOpus = 0x9F
    static let infoAiChatSupport = 0x8A

    static let workStateConnected = 0x03
    static let workStateDownload = 0x0D

    /// Encodes one command into ≤16 fragments of `maxPacket` bytes.
    static func encode(command: Int, payload: Data = Data(), type: TBFrameType = .request,
                       maxPacket: Int = defaultPacketSize, sequence: Int) throws -> (frames: [Data], next: Int) {
        guard (0...0xFF).contains(command) else { throw GlassesError.protocolError("命令超出一个字节") }
        let maxPayload = max(1, maxPacket - headerSize)
        let count = payload.isEmpty ? 1 : (payload.count + maxPayload - 1) / maxPayload
        guard count <= 16 else { throw GlassesError.protocolError("命令需要超过 16 个分片") }
        var seq = sequence & 0x0F
        var frames: [Data] = []
        let bytes = [UInt8](payload)
        for i in 0..<count {
            let start = i * maxPayload
            let frag = payload.isEmpty ? [] : Array(bytes[start..<min(start + maxPayload, bytes.count)])
            var f = Data([UInt8(seq), UInt8(command), type.rawValue,
                          UInt8((((count - 1) & 0x0F) << 4) | (i & 0x0F)), UInt8(frag.count)])
            f.append(contentsOf: frag)
            frames.append(f)
            seq = (seq + 1) & 0x0F
        }
        return (frames, seq)
    }

    static func deviceInfoQuery(_ types: [Int]) -> Data {
        var d = Data()
        for t in types { d.append(UInt8(t & 0xFF)); d.append(0) }
        return d
    }

    static func parseDeviceInfo(_ payload: Data) -> [Int: Data] {
        var out: [Int: Data] = [:]
        let b = [UInt8](payload)
        var i = 0
        while i + 2 <= b.count {
            let type = Int(b[i]), len = Int(b[i + 1])
            i += 2
            guard i + len <= b.count else { break }
            out[type] = Data(b[i..<i + len])
            i += len
        }
        return out
    }

    static func status(_ p: Data) -> Int? { p.first.map(Int.init) }

    static func unsigned(_ p: Data) -> Int? {
        let b = [UInt8](p)
        switch b.count {
        case 1: return Int(b[0])
        case 2: return Int(b[0]) | (Int(b[1]) << 8)
        default: return nil
        }
    }

    static func battery(_ p: Data) -> (percent: Int, charging: Bool)? {
        guard let v = p.first else { return nil }
        return (min(100, Int(v & 0x7F)), v & 0x80 != 0)
    }

    static func firmware(_ p: Data) -> String? {
        guard p.count == 4 else { return nil }
        return p.reversed().map { String($0) }.joined(separator: ".")
    }

    static func string(_ p: Data) -> String? {
        let s = String(decoding: p, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        return s.isEmpty ? nil : s
    }

    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    static func storage(_ p: Data) -> TBStorage? {
        let b = [UInt8](p); guard b.count == 8 else { return nil }
        return TBStorage(usedMiB: u32(b, 0), freeMiB: u32(b, 4))
    }

    static func mediaCounts(_ p: Data) -> TBMediaCounts? {
        let b = [UInt8](p); guard b.count == 12 else { return nil }
        return TBMediaCounts(images: u32(b, 0), videos: u32(b, 4), audio: u32(b, 8))
    }

    static func setTimePayload(date: Date = Date()) -> Data {
        let secs = UInt32(clamping: Int64(date.timeIntervalSince1970))
        let offset = Int16(clamping: TimeZone.current.secondsFromGMT(for: date) / 60)
        let o = UInt16(bitPattern: offset)
        return Data([UInt8(secs & 0xFF), UInt8((secs >> 8) & 0xFF), UInt8((secs >> 16) & 0xFF), UInt8((secs >> 24) & 0xFF),
                     UInt8(o & 0xFF), UInt8(o >> 8)])
    }

    /// E6 payload. mode 0 = glasses join a hotspot (STA), 1 = glasses AP, 2 = Wi-Fi Direct (Android only).
    static func wifiPayload(mode: Int, ssid: String, password: String, channel: Int = 0) -> Data {
        let s = Array(ssid.utf8.prefix(255)), p = Array(password.utf8.prefix(255))
        var d = Data([0x01, 0x01, UInt8(mode & 0xFF), 0x02, UInt8(s.count)])
        d.append(contentsOf: s)
        d.append(contentsOf: [0x03, UInt8(p.count)])
        d.append(contentsOf: p)
        d.append(contentsOf: [0x04, 0x01, UInt8(channel & 0xFF)])
        return d
    }
}

/// Splits a BLE byte stream into frames and reassembles fragments.
final class TBFrameDecoder {
    private struct Assembly { let command: Int; let type: TBFrameType; let total: Int; var next: Int; var payload: Data; let seq: Int }
    private var buffer = [UInt8]()
    private var expectedSeq: Int?
    private var assembly: Assembly?
    private(set) var malformed = 0

    func reset() { buffer.removeAll(); expectedSeq = nil; assembly = nil; malformed = 0 }

    func append(_ chunk: Data) -> [TBFrame] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(contentsOf: chunk)
        var out: [TBFrame] = []
        var c = 0
        while buffer.count - c >= TB.headerSize {
            // AI envelopes (55 AA ... A5 5A) share the stream; skip them.
            if buffer[c] == 0x55 && buffer[c + 1] == 0xAA {
                var end = -1
                var j = c + 2
                while j < buffer.count - 1 { if buffer[j] == 0xA5 && buffer[j + 1] == 0x5A { end = j; break }; j += 1 }
                if end < 0 { break }
                c = end + 2
                continue
            }
            guard let type = TBFrameType(rawValue: buffer[c + 2]) else { malformed += 1; c += 1; continue }
            let len = Int(buffer[c + 4])
            let size = TB.headerSize + len
            if buffer.count - c < size { break }
            let frame = Array(buffer[c..<c + size])
            c += size
            if let f = accept(frame, type) { out.append(f) }
        }
        if c > 0 { buffer.removeFirst(c) }
        return out
    }

    private func accept(_ f: [UInt8], _ type: TBFrameType) -> TBFrame? {
        let seq = Int(f[0] & 0x0F)
        if let e = expectedSeq, e != seq { malformed += 1 }
        expectedSeq = (seq + 1) & 0x0F
        let command = Int(f[1])
        let total = Int((f[3] >> 4) & 0x0F) + 1
        let index = Int(f[3] & 0x0F)
        let payload = Data(f[TB.headerSize...])
        guard index < total else { malformed += 1; assembly = nil; return nil }
        if var a = assembly {
            if a.command == command, a.type == type, a.total == total, index == a.next {
                a.payload.append(payload); a.next += 1
                if index == total - 1 { assembly = nil; return TBFrame(sequence: a.seq, command: command, type: type, payload: a.payload) }
                assembly = a
                return nil
            }
            // A fragment was lost: drop the half-built frame, but keep this one (it may be a fresh reply).
            malformed += 1; assembly = nil
        }
        guard index == 0 else { malformed += 1; return nil }
        if total == 1 { return TBFrame(sequence: seq, command: command, type: type, payload: payload) }
        assembly = Assembly(command: command, type: type, total: total, next: 1, payload: payload, seq: seq)
        return nil
    }
}

/// Reassembles E3 AI-photo chunks (status 1 = more, 0 = final) into a JPEG.
final class TBPhotoAssembler {
    private var bytes = [UInt8]()
    private let maxBytes: Int
    private(set) var lastError: String?

    init(maxBytes: Int = 8 * 1024 * 1024) { self.maxBytes = maxBytes }

    var isAtStart: Bool { bytes.isEmpty }
    var received: Int { bytes.count }
    func reset() { bytes.removeAll(keepingCapacity: true) }

    func append(_ payload: Data, strictEnd: Bool) -> Data? {
        lastError = nil
        let p = [UInt8](payload)
        guard let status = p.first else { return nil }
        guard status <= 1 else { reset(); return nil }
        let size = p.count - 1
        if !strictEnd && status == 0 && size == 4 && endsWithEOI(bytes) {
            let total = Int(TB.u32(p, 1))
            let current = bytes
            reset()
            if total == current.count { return Data(current) }
            lastError = "末帧长度 \(total) ≠ 已收 \(current.count)"
            return nil
        }
        if bytes.isEmpty && (size == 0 || p[1] != 0xFF) { return nil }
        if (bytes.isEmpty && size >= 2 && p[2] != 0xD8) || (bytes.count == 1 && size >= 1 && p[1] != 0xD8) { reset(); return nil }
        if bytes.count + size > maxBytes { reset(); return nil }
        bytes.append(contentsOf: p[1...])
        if status == 1 { return nil }
        let current = bytes
        reset()
        if endsWithEOI(current) { return Data(current) }
        if !strictEnd { lastError = "末帧没有 JPEG 结束标记，已收 \(current.count)" }
        return nil
    }

    private func endsWithEOI(_ d: [UInt8]) -> Bool { d.count >= 4 && d[d.count - 2] == 0xFF && d[d.count - 1] == 0xD9 }
}

enum GlassesError: LocalizedError {
    case notConnected, timeout(String), protocolError(String), status(String, Int), busy(String), network(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "眼镜未连接"
        case .timeout(let s): return "超时：\(s)"
        case .protocolError(let s): return "协议错误：\(s)"
        case .status(let s, let c): return "\(s) 失败（状态 \(c)）"
        case .busy(let s): return "眼镜忙：\(s)"
        case .network(let s): return "网络：\(s)"
        }
    }
}
