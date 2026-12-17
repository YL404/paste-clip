import Foundation

/// On-disk byte sizes for PasteClip's data and caches.
nonisolated struct DiskUsage: Equatable, Sendable {
    let databaseBytes: Int64
    let imagesBytes: Int64
    let imageCount: Int
    let thumbnailCacheBytes: Int64

    var totalBytes: Int64 {
        databaseBytes + imagesBytes + thumbnailCacheBytes
    }
}

/// Measures and clears PasteClip's on-disk storage off the main actor.
nonisolated enum StorageUsage {
    @concurrent
    static func measure(
        databaseURL: URL,
        imagesDirectory: URL,
        thumbnailCacheDirectory: URL
    ) async -> DiskUsage {
        let databaseBytes = sqliteByteCount(at: databaseURL)
        if Task.isCancelled {
            return DiskUsage(databaseBytes: 0, imagesBytes: 0, imageCount: 0, thumbnailCacheBytes: 0)
        }
        let images = directoryStats(at: imagesDirectory, countOriginalPNGs: true)
        if Task.isCancelled {
            return DiskUsage(databaseBytes: 0, imagesBytes: 0, imageCount: 0, thumbnailCacheBytes: 0)
        }
        let thumbnails = directoryStats(at: thumbnailCacheDirectory, countOriginalPNGs: false)
        return DiskUsage(
            databaseBytes: databaseBytes,
            imagesBytes: images.bytes,
            imageCount: images.originalPNGCount,
            thumbnailCacheBytes: thumbnails.bytes
        )
    }

    /// Removes all files inside `directory` while leaving the directory itself intact.
    @concurrent
    static func clearDirectory(_ directory: URL) async throws {
        let fm = FileManager.default
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        }
        for item in items {
            do {
                try fm.removeItem(at: item)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            }
        }
    }

    private static func sqliteByteCount(at databaseURL: URL) -> Int64 {
        let paths = [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
        ]
        var total: Int64 = 0
        for url in paths {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func directoryStats(at directory: URL, countOriginalPNGs: Bool) -> (bytes: Int64, originalPNGCount: Int) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var bytes: Int64 = 0
        var originalPNGCount = 0
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { return (0, 0) }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            bytes += Int64(size)
            if countOriginalPNGs, isOriginalImageFile(fileURL) {
                originalPNGCount += 1
            }
        }
        return (bytes, originalPNGCount)
    }

    /// Original clip PNGs are named `<64-char SHA256 hex>.png`; row thumbnails append `-thumb-<w>x<h>`.
    private static func isOriginalImageFile(_ url: URL) -> Bool {
        guard url.pathExtension == "png" else { return false }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.count == 64 && stem.utf8.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
                || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }
}
