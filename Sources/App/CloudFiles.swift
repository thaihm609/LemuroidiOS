import Foundation

/// Files in a cloud provider's folder (OneDrive, iCloud Drive, Google Drive… in the Files app) are often
/// only placeholders until something asks for them. A coordinated read makes the provider download the
/// file; plain reads (what a libretro core does with a path) just fail.
enum CloudFiles {
    /// Blocks until `url` is downloaded. Returns the URL to read, normally `url` itself.
    nonisolated static func download(_ url: URL) throws -> URL {
        if isLocal(url) { return url }
        var coordinatorError: NSError?
        var readable: URL?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinatorError
        ) { readURL in
            readable = readURL
            // Touch the data so providers that download lazily finish before the block returns.
            if let handle = try? FileHandle(forReadingFrom: readURL) {
                _ = try? handle.read(upToCount: 1)
                try? handle.close()
            }
        }
        if let coordinatorError { throw coordinatorError }
        guard let readable, FileManager.default.isReadableFile(atPath: readable.path) else {
            throw CloudError.notDownloaded(url.lastPathComponent)
        }
        if readable.standardizedFileURL == url.standardizedFileURL { return url }
        // The provider handed out a temporary copy: keep our own copy for the core to open.
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.cloudCache, withIntermediateDirectories: true)
        let copy = Paths.cloudCache.appendingPathComponent(url.lastPathComponent)
        try? fm.removeItem(at: copy)
        try fm.copyItem(at: readable, to: copy)
        return copy
    }

    /// True for iCloud files already downloaded. Other providers are always asked (cheap when the
    /// file is already there).
    nonisolated static func isLocal(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true else { return false }
        return values.ubiquitousItemDownloadingStatus == .current
    }
}

enum CloudError: LocalizedError {
    case notDownloaded(String)

    var errorDescription: String? {
        switch self {
        case let .notDownloaded(name):
            return "Không tải được \(name) từ dịch vụ đám mây. Kiểm tra mạng, hoặc mở file một lần trong app Tệp rồi thử lại."
        }
    }
}
