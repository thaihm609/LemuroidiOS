import Compression
import Foundation
import UIKit

/// Save state files in the same format as Lemuroid Android:
/// - the state itself, gzip-compressed (raw states from earlier versions are still read);
/// - "<state>.metadata": JSON {diskIndex, version}; Android refuses a state whose version differs
///   from its core's (melonDS: 2, the others: 0, written as "{}");
/// - a JPEG screenshot per slot in state-previews.
enum SaveStates {
    /// The uncompressed state, or nil when the file is missing, empty or not readable.
    static func read(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return isGzip(data) ? gunzip(data) : data
    }

    static func exists(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0) > 0
    }

    static func prepareFolder(for url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }

    /// Rewrites the raw state the core just wrote as gzip, like Android. States shrink a lot (often
    /// 3–10×), so syncs are faster. Left raw if compression fails; both forms are read.
    static func compress(_ url: URL) {
        guard let raw = try? Data(contentsOf: url), !raw.isEmpty, !isGzip(raw),
              let packed = gzip(raw), packed.count < raw.count
        else { return }
        try? packed.write(to: url, options: .atomic)
    }

    static func writeMetadata(for stateURL: URL, version: Int) {
        let url = URL(fileURLWithPath: stateURL.path + ".metadata")
        let json = version == 0 ? "{}" : "{\"version\":\(version)}"
        try? Data(json.utf8).write(to: url, options: .atomic)
    }

    static func writePreview(_ png: Data, to url: URL) {
        guard let jpeg = UIImage(data: png)?.jpegData(compressionQuality: 0.9) else { return }
        prepareFolder(for: url)
        try? jpeg.write(to: url, options: .atomic)
    }

    /// Moves slot states written by earlier versions ("states/<title>.slotN.state" + ".png")
    /// to the Lemuroid layout. A slot that already exists in the new place is left alone.
    static func migrateLegacy(_ game: Game) {
        let fm = FileManager.default
        for slot in Game.stateSlots {
            let oldState = game.legacyStateURL(slot: slot)
            let oldPreview = game.legacyStatePreviewURL(slot: slot)
            guard fm.fileExists(atPath: oldState.path) else { continue }
            let newState = game.stateURL(slot: slot)
            guard !fm.fileExists(atPath: newState.path) else { continue }
            prepareFolder(for: newState)
            guard (try? fm.moveItem(at: oldState, to: newState)) != nil else { continue }
            writeMetadata(for: newState, version: game.system.statesVersion)
            if let png = try? Data(contentsOf: oldPreview) {
                writePreview(png, to: game.statePreviewURL(slot: slot))
                try? fm.removeItem(at: oldPreview)
            }
        }
    }

    // MARK: gzip

    private static func isGzip(_ data: Data) -> Bool {
        data.count >= 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// Single-member gzip with no name and no extra fields, as GZIPOutputStream writes it.
    private static func gzip(_ data: Data) -> Data? {
        let capacity = data.count + data.count / 10 + 1024
        var deflated = Data(count: capacity)
        let written = deflated.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                // COMPRESSION_ZLIB writes raw deflate (RFC 1951), which is what gzip wraps.
                return compression_encode_buffer(dstBase, capacity, srcBase, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff])  // deflate, no flags, no time, unknown OS
        out.append(deflated.prefix(written))
        let crc = CRC32.of(data)
        let size = UInt32(truncatingIfNeeded: data.count)
        for value in [crc, size] {
            out.append(contentsOf: [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) })
        }
        return out
    }

    /// Single-member gzip (what java.util.zip.GZIPOutputStream writes).
    private static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[2] == 8 else { return nil }  // 8 = deflate
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard offset + 2 <= bytes.count else { return nil }
            offset += 2 + (Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8))
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {  // FNAME, FCOMMENT: zero-terminated
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }  // FHCRC

        let trailer = bytes.count - 8
        guard offset < trailer else { return nil }
        let size = Int(
            UInt32(bytes[trailer + 4])
                | (UInt32(bytes[trailer + 5]) << 8)
                | (UInt32(bytes[trailer + 6]) << 16)
                | (UInt32(bytes[trailer + 7]) << 24)
        )
        return try? ZipArchive.inflate(Data(bytes[offset..<trailer]), size: size)
    }
}
