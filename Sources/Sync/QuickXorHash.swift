import Foundation

/// QuickXorHash, the content hash OneDrive returns for every file (file.hashes.quickXorHash).
/// Port of Microsoft's reference implementation (same as the Android QuickXorHash.kt).
struct QuickXorHash {
    private static let bitsInLastCell = 32
    private static let shift = 11
    private static let widthInBits = 160

    private var data = [UInt64](repeating: 0, count: (widthInBits - 1) / 64 + 1)
    private var lengthSoFar: Int64 = 0
    private var shiftSoFar = 0

    mutating func update(_ bytes: [UInt8]) {
        let size = bytes.count
        guard size > 0 else { return }
        let width = Self.widthInBits
        var vectorArrayIndex = shiftSoFar / 64
        var vectorOffset = shiftSoFar % 64
        let iterations = min(size, width)

        for i in 0..<iterations {
            let isLastCell = vectorArrayIndex == data.count - 1
            let bitsInVectorCell = isLastCell ? Self.bitsInLastCell : 64

            if vectorOffset <= bitsInVectorCell - 8 {
                var j = i
                while j < size {
                    data[vectorArrayIndex] ^= UInt64(bytes[j]) << UInt64(vectorOffset)
                    j += width
                }
            } else {
                let index1 = vectorArrayIndex
                let index2 = isLastCell ? 0 : vectorArrayIndex + 1
                let low = bitsInVectorCell - vectorOffset
                var xoredByte: UInt64 = 0
                var j = i
                while j < size {
                    xoredByte ^= UInt64(bytes[j])
                    j += width
                }
                data[index1] ^= xoredByte << UInt64(vectorOffset)
                data[index2] ^= xoredByte >> UInt64(low)
            }

            vectorOffset += Self.shift
            while vectorOffset >= bitsInVectorCell {
                vectorArrayIndex = isLastCell ? 0 : vectorArrayIndex + 1
                vectorOffset -= bitsInVectorCell
            }
        }

        shiftSoFar = Int((Int64(shiftSoFar) + Int64(Self.shift) * Int64(size % width)) % Int64(width))
        lengthSoFar += Int64(size)
    }

    func digest() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: (Self.widthInBits - 1) / 8 + 1)
        for cell in data.indices {
            let bytesInCell = cell == data.count - 1 ? result.count - cell * 8 : 8
            for b in 0..<bytesInCell {
                result[cell * 8 + b] = UInt8(truncatingIfNeeded: data[cell] >> UInt64(8 * b))
            }
        }
        for b in 0..<8 {
            let index = Self.widthInBits / 8 - 8 + b
            result[index] ^= UInt8(truncatingIfNeeded: UInt64(bitPattern: lengthSoFar) >> UInt64(8 * b))
        }
        return result
    }

    /// Base64 QuickXorHash of a file, comparable with OneDrive's quickXorHash.
    static func of(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = QuickXorHash()
        while true {
            let chunk = handle.readData(ofLength: 64 * 1024)
            if chunk.isEmpty { break }
            hash.update([UInt8](chunk))
        }
        return Data(hash.digest()).base64EncodedString()
    }
}
