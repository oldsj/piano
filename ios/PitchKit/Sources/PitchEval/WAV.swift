import Foundation

public enum WAVError: Error, CustomStringConvertible {
    case notWAV
    case unsupported(String)
    case truncated

    public var description: String {
        switch self {
        case .notWAV: return "not a RIFF/WAVE file"
        case .unsupported(let s): return "unsupported WAV: \(s)"
        case .truncated: return "WAV file is cut short"
        }
    }
}

/// A minimal WAV reader and writer: enough for what the iPad app saves (and for tests).
public enum WAV {
    public struct Audio: Sendable {
        public var sampleRate: Double
        /// Mono: the channels averaged.
        public var samples: [Float]
    }

    public static func read(_ url: URL) throws -> Audio {
        try parse(try Data(contentsOf: url))
    }

    public static func parse(_ data: Data) throws -> Audio {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46],
            bytes[8..<12] == [0x57, 0x41, 0x56, 0x45]
        else { throw WAVError.notWAV }
        var pos = 12
        var format = 0, channels = 0, rate = 0, bits = 0
        var dataRange: Range<Int>?
        while pos + 8 <= bytes.count {
            let id = String(decoding: bytes[pos..<pos + 4], as: UTF8.self)
            let size = u32(pos + 4)
            let body = pos + 8
            if id == "fmt " {
                guard body + 16 <= bytes.count else { throw WAVError.truncated }
                format = u16(body)
                channels = u16(body + 2)
                rate = u32(body + 4)
                bits = u16(body + 14)
                if format == 0xFFFE, size >= 26 { format = u16(body + 24) }
            } else if id == "data" {
                // A writer that was cut off can leave the size too big: take what is there.
                dataRange = body..<min(bytes.count, body + size)
                break
            }
            pos = body + size + (size & 1)
        }
        guard let range = dataRange, channels > 0, rate > 0 else { throw WAVError.truncated }
        let bytesPer = bits / 8
        guard (format == 1 && [16, 24, 32].contains(bits)) || (format == 3 && bits == 32) else {
            throw WAVError.unsupported("format \(format), \(bits) bit")
        }
        let frames = range.count / (bytesPer * channels)
        var out = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels {
                let i = range.lowerBound + (f * channels + c) * bytesPer
                switch (format, bits) {
                case (1, 16):
                    sum += Float(Int16(truncatingIfNeeded: u16(i))) / 32_768
                case (1, 24):
                    var v = Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16
                    if v & 0x80_0000 != 0 { v -= 0x100_0000 }
                    sum += Float(v) / 8_388_608
                case (1, 32):
                    sum += Float(Int32(truncatingIfNeeded: u32(i))) / 2_147_483_648
                default:
                    sum += Float(bitPattern: UInt32(truncatingIfNeeded: u32(i)))
                }
            }
            out[f] = sum / Float(channels)
        }
        return Audio(sampleRate: Double(rate), samples: out)
    }

    /// 16-bit mono.
    public static func write(samples: [Float], sampleRate: Int, to url: URL) throws {
        var data = Data()
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }
        let dataSize = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8))
        put32(36 + dataSize)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        put32(16); put16(1); put16(1); put32(sampleRate); put32(sampleRate * 2); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8))
        put32(dataSize)
        for s in samples {
            let v = Int16(max(-32_768, min(32_767, (s * 32_768).rounded())))
            put16(Int(UInt16(bitPattern: v)))
        }
        try data.write(to: url)
    }
}
