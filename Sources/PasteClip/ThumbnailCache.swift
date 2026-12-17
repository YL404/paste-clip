import AppKit
import CryptoKit

/// Link thumbnails and page titles. Thumbnails are downscaled to the list row size and cached on disk;
/// only the few images on screen are kept in memory, and only while the panel is open.
final class ThumbnailCache {
    static let size = ThumbnailDownloader.size

    let directory: URL
    private let memory = NSCache<NSURL, NSImage>()
    private var tasks: [URL: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Links without a usable image or title; retried after the next launch.
    private var failedImages: Set<URL> = []
    private var failedTitles: Set<URL> = []
    /// Links whose download hit a network error; retried the next time the panel opens.
    private var networkFailedImages: Set<URL> = []
    private var networkFailedTitles: Set<URL> = []
    var onLoad: ((URL, String?) -> Void)?

    init() throws {
        directory = try FileManager.default
            .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "PasteClip/Thumbnails", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 32
    }

    /// Whether the thumbnail is already cached. Starts no download and decodes nothing.
    func hasImage(for link: URL) -> Bool {
        memory.object(forKey: link as NSURL) != nil || FileManager.default.fileExists(atPath: fileURL(for: link).path)
    }

    /// Returns the cached thumbnail, or nil and starts fetching it. When `needsTitle` is true,
    /// also fetches the page title if not yet attempted. `onLoad` fires when metadata arrives.
    func image(for link: URL, needsTitle: Bool = false) -> NSImage? {
        let file = fileURL(for: link)
        if let image = memory.object(forKey: link as NSURL) {
            if needsTitle {
                fetch(link, to: file, needsImage: false, needsTitle: true)
            }
            return image
        }
        if let image = NSImage(contentsOf: file) {
            image.size = Self.size
            memory.setObject(image, forKey: link as NSURL)
            if needsTitle {
                fetch(link, to: file, needsImage: false, needsTitle: true)
            }
            return image
        }
        fetch(link, to: file, needsImage: true, needsTitle: needsTitle)
        return nil
    }

    /// Cancels in-flight downloads and drops decoded images.
    func reset() {
        for entry in tasks.values {
            entry.task.cancel()
        }
        tasks = [:]
        networkFailedImages = []
        networkFailedTitles = []
        memory.removeAllObjects()
    }

    /// Cancels in-flight downloads, drops decoded images, and deletes cached thumbnail files on disk.
    func clearDiskCache() async throws {
        reset()
        try await StorageUsage.clearDirectory(directory)
    }

    private func fetch(_ link: URL, to file: URL, needsImage: Bool, needsTitle: Bool) {
        let wantImage = needsImage && !failedImages.contains(link) && !networkFailedImages.contains(link)
        let wantTitle = needsTitle && !failedTitles.contains(link) && !networkFailedTitles.contains(link)
        guard (wantImage || wantTitle), tasks[link] == nil else { return }
        let id = UUID()
        let task = Task { @concurrent [weak self] in
            let result = await ThumbnailDownloader.download(link, to: file, needsImage: wantImage, needsTitle: wantTitle)
            await self?.finish(link, id: id, wantedImage: wantImage, wantedTitle: wantTitle, result: result)
        }
        tasks[link] = (id, task)
    }

    private func finish(_ link: URL, id: UUID, wantedImage: Bool, wantedTitle: Bool, result: ThumbnailDownloader.Result) {
        guard tasks[link]?.id == id else { return }
        tasks[link] = nil
        guard !result.cancelled else { return }
        if wantedImage && !result.savedImage {
            if result.imageNetworkError {
                networkFailedImages.insert(link)
            } else {
                failedImages.insert(link)
            }
        }
        if wantedTitle && result.title == nil {
            if result.titleNetworkError {
                networkFailedTitles.insert(link)
            } else {
                failedTitles.insert(link)
            }
        }
        if result.savedImage || result.title != nil {
            onLoad?(link, result.title)
        }
    }

    private func fileURL(for link: URL) -> URL {
        let digest = SHA256.hash(data: Data(link.absoluteString.utf8))
        // The size is part of the name, so images cropped for an older layout are never shown.
        let name = digest.map { String(format: "%02x", $0) }.joined() + "-\(Int(Self.size.width))x\(Int(Self.size.height))"
        return directory.appending(path: name + ".png")
    }
}

/// Network and image work for link thumbnails and titles. Runs off the main actor.
nonisolated enum ThumbnailDownloader {
    static let size = CGSize(width: 96, height: 54)

    struct Result: Sendable {
        var savedImage = false
        var title: String?
        var imageNetworkError = false
        var titleNetworkError = false
        var cancelled = false
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) PasteClip/0.1",
        ]
        return URLSession(configuration: configuration)
    }()

    private static let maxPageBytes = 512 * 1024
    private static let maxOEmbedBytes = 64 * 1024
    private static let maxImageBytes = 10 * 1024 * 1024

    @concurrent
    static func download(_ link: URL, to file: URL, needsImage: Bool, needsTitle: Bool) async -> Result {
        if let videoID = Link.youTubeVideoID(link) {
            return await downloadYouTube(videoID: videoID, to: file, needsImage: needsImage, needsTitle: needsTitle)
        }
        var result = Result()
        do {
            // Meta tags and <title> live in <head>, so stop reading once it ends.
            guard let (page, pageURL) = try await fetch(link, limit: maxPageBytes, stopAfter: Array("</head>".utf8)) else {
                return result
            }
            let metadata = Link.metadata(inHTML: String(decoding: page, as: UTF8.self), baseURL: pageURL)
            if needsTitle {
                result.title = metadata.title
            }
            if needsImage, let imageURL = metadata.imageURL {
                do {
                    if let (image, _) = try await fetch(imageURL, limit: maxImageBytes),
                       let png = ClipImage.thumbnailPNG(from: image, size: size) {
                        try png.write(to: file, options: .atomic)
                        result.savedImage = true
                    }
                } catch {
                    if Task.isCancelled {
                        result.cancelled = true
                        return result
                    }
                    result.imageNetworkError = error is URLError
                }
            }
            return result
        } catch {
            if Task.isCancelled {
                result.cancelled = true
                return result
            }
            // Timeouts, TLS and connection errors are usually transient; worth another try later.
            let isNetworkError = error is URLError
            result.imageNetworkError = needsImage && isNetworkError
            result.titleNetworkError = needsTitle && isNetworkError
            return result
        }
    }

    @concurrent
    private static func downloadYouTube(videoID: String, to file: URL, needsImage: Bool, needsTitle: Bool) async -> Result {
        async let imageOutcome: (saved: Bool, networkError: Bool, cancelled: Bool) = {
            guard needsImage, let imageURL = Link.youTubeThumbnailURL(videoID: videoID) else {
                return (false, false, false)
            }
            do {
                guard let (image, _) = try await fetch(imageURL, limit: maxImageBytes),
                      let png = ClipImage.thumbnailPNG(from: image, size: size)
                else { return (false, false, false) }
                try png.write(to: file, options: .atomic)
                return (true, false, false)
            } catch {
                if Task.isCancelled { return (false, false, true) }
                return (false, error is URLError, false)
            }
        }()

        async let titleOutcome: (title: String?, networkError: Bool, cancelled: Bool) = {
            guard needsTitle, let oEmbedURL = Link.youTubeOEmbedURL(videoID: videoID) else {
                return (nil, false, false)
            }
            do {
                guard let (data, _) = try await fetch(oEmbedURL, limit: maxOEmbedBytes) else {
                    return (nil, false, false)
                }
                return (Link.youTubeOEmbedTitle(inJSON: data), false, false)
            } catch {
                if Task.isCancelled { return (nil, false, true) }
                return (nil, error is URLError, false)
            }
        }()

        let image = await imageOutcome
        let title = await titleOutcome
        return Result(
            savedImage: image.saved,
            title: title.title,
            imageNetworkError: image.networkError,
            titleNetworkError: title.networkError,
            cancelled: image.cancelled || title.cancelled
        )
    }

    /// Downloads a 2xx response body and returns it with the final URL after redirects.
    /// Without `marker`, bodies over `limit` are rejected. With a lowercase ASCII `marker`,
    /// reading stops after the marker (matched case-insensitively) or at `limit`.
    private static func fetch(_ url: URL, limit: Int, stopAfter marker: [UInt8]? = nil) async throws -> (Data, URL)? {
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let finalURL = response.url ?? url
        if marker == nil, http.expectedContentLength > limit { return nil }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            // `| 0x20` lowercases ASCII letters and leaves "<", "/" and ">" unchanged.
            if let marker, byte == marker.last, data.count >= marker.count,
               zip(data.suffix(marker.count), marker).allSatisfy({ $0 | 0x20 == $1 }) {
                break
            }
            if data.count >= limit {
                return marker == nil ? nil : (data, finalURL)
            }
        }
        return (data, finalURL)
    }
}
