import Compression
import Foundation

enum ZipError: LocalizedError {
    case invalid
    case corrupt
    case missing(String)
    case unsupported(UInt16)

    var errorDescription: String? {
        switch self {
        case .invalid: return L("File zip không hợp lệ.")
        case .corrupt: return L("File zip bị hỏng.")
        case let .missing(name): return L("Không thấy %@ trong file zip.", name)
        case let .unsupported(method): return L("File zip dùng kiểu nén chưa hỗ trợ (%@). Hãy nén lại bằng zip thường.", "\(method)")
        }
    }
}

/// Minimal zip reader: lists entries and extracts stored or deflated files (enough for ROM zips).
struct ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localOffset: Int
    }

    let entries: [Entry]
    private let data: Data
    var fileSize: Int { data.count }

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        entries = try Self.readDirectory(data)
    }

    private static func readDirectory(_ d: Data) throws -> [Entry] {
        let count = d.count
        guard count >= 22 else { throw ZipError.invalid }

        // End of central directory record, searched backwards (it may be followed by a comment).
        var eocd = -1
        var i = count - 22
        let lower = max(0, count - 22 - 65_535)
        while i >= lower {
            if d.u32(i) == 0x0605_4B50 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.invalid }

        let total = Int(d.u16(eocd + 10))
        var p = Int(d.u32(eocd + 16))
        var result: [Entry] = []
        result.reserveCapacity(total)
        for _ in 0..<total {
            guard p + 46 <= count, d.u32(p) == 0x0201_4B50 else { throw ZipError.invalid }
            let flags = d.u16(p + 8)
            let nameLength = Int(d.u16(p + 28))
            let extraLength = Int(d.u16(p + 30))
            let commentLength = Int(d.u16(p + 32))
            guard p + 46 + nameLength <= count else { throw ZipError.invalid }
            let nameData = d.subdata(in: (d.startIndex + p + 46)..<(d.startIndex + p + 46 + nameLength))
            let name: String
            if flags & 0x0800 != 0 {
                name = String(decoding: nameData, as: UTF8.self)
            } else {
                name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            }
            result.append(Entry(
                name: name,
                method: d.u16(p + 10),
                compressedSize: Int(d.u32(p + 20)),
                size: Int(d.u32(p + 24)),
                localOffset: Int(d.u32(p + 42))
            ))
            p += 46 + nameLength + extraLength + commentLength
        }
        return result
    }

    func extract(_ name: String, to destination: URL) throws {
        guard let entry = entries.first(where: { $0.name == name }) else { throw ZipError.missing(name) }
        let header = entry.localOffset
        guard header + 30 <= data.count, data.u32(header) == 0x0403_4B50 else { throw ZipError.corrupt }
        let start = header + 30 + Int(data.u16(header + 26)) + Int(data.u16(header + 28))
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupt }
        let compressed = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))

        let output: Data
        switch entry.method {
        case 0: output = compressed
        case 8: output = try Self.inflate(compressed, size: entry.size)
        default: throw ZipError.unsupported(entry.method)
        }
        try output.write(to: destination, options: .atomic)
    }

    /// Raw DEFLATE (Apple's COMPRESSION_ZLIB has no zlib header, which matches zip entries).
    static func inflate(_ input: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        guard !input.isEmpty else { throw ZipError.corrupt }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(dstBase, size, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipError.corrupt }
        return output
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
}
