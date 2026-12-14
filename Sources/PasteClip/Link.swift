import Foundation

nonisolated enum Link {
    /// Returns a URL when the whole text is a single http(s) link.
    static func webURL(in text: String) -> URL? {
        guard text.utf8.count <= 2048,
              !text.contains(where: \.isWhitespace),
              let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { return nil }
        return components.url
    }

    /// Extracts the video ID from youtube.com and youtu.be links.
    static func youTubeVideoID(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        let candidate: String?
        if host == "youtu.be" {
            candidate = path.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if path.first == "watch" {
                candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
            } else if path.count >= 2, ["shorts", "embed", "live", "v"].contains(path[0]) {
                candidate = path[1]
            } else {
                candidate = nil
            }
        } else {
            candidate = nil
        }
        guard let candidate, candidate.count == 11,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return candidate
    }

    struct Metadata: Equatable, Sendable {
        var title: String?
        var imageURL: URL?
    }

    static func youTubeThumbnailURL(videoID: String) -> URL? {
        // mqdefault is 320×180 (16:9) and exists for every video.
        URL(string: "https://i.ytimg.com/vi/\(videoID)/mqdefault.jpg")
    }

    static func youTubeOEmbedURL(videoID: String) -> URL? {
        URL(string: "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=\(videoID)&format=json")
    }

    /// Extracts the video title from a YouTube oEmbed JSON payload.
    static func youTubeOEmbedTitle(inJSON data: Data) -> String? {
        struct Payload: Decodable {
            let title: String?
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let title = payload.title
        else { return nil }
        return cleanTitle(title)
    }

    /// Extracts the page title and Open Graph / Twitter card image from HTML `<head>`.
    static func metadata(inHTML html: String, baseURL: URL) -> Metadata {
        let imagePriority = ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"]
        let titlePriority = ["og:title", "twitter:title"]
        var found: [String: String] = [:]
        for tag in html.matches(of: /<meta\b[^>]*>/.ignoresCase()) {
            var attributes: [String: String] = [:]
            for match in tag.output.matches(of: /([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/) {
                let value = match.output.2 ?? match.output.3 ?? match.output.4 ?? ""
                attributes[match.output.1.lowercased()] = String(value)
            }
            guard let key = (attributes["property"] ?? attributes["name"])?.lowercased(),
                  (imagePriority.contains(key) || titlePriority.contains(key)),
                  found[key] == nil,
                  let content = attributes["content"], !content.isEmpty
            else { continue }
            found[key] = content
        }

        var imageURL: URL?
        for key in imagePriority {
            guard let content = found[key],
                  let url = URL(string: decodeEntities(content).trimmingCharacters(in: .whitespaces), relativeTo: baseURL)?
                      .absoluteURL,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
            else { continue }
            imageURL = url
            break
        }

        var title: String?
        for key in titlePriority {
            if let content = found[key], let cleaned = cleanTitle(decodeEntities(content)) {
                title = cleaned
                break
            }
        }
        if title == nil, let match = html.firstMatch(of: /<title\b[^>]*>([\s\S]*?)<\/title>/.ignoresCase()) {
            title = cleanTitle(decodeEntities(String(match.output.1)))
        }

        return Metadata(title: title, imageURL: imageURL)
    }

    /// Finds the Open Graph or Twitter card image declared in the page's `<meta>` tags.
    static func previewImageURL(inHTML html: String, baseURL: URL) -> URL? {
        metadata(inHTML: html, baseURL: baseURL).imageURL
    }

    /// Collapses whitespace and caps length for display and storage.
    static func cleanTitle(_ raw: String) -> String? {
        let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(200))
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text.replacing(/&#(?:[xX]([0-9a-fA-F]+)|(\d+));/) { match in
            let codePoint: UInt32? = if let hex = match.output.1 {
                UInt32(hex, radix: 16)
            } else if let dec = match.output.2 {
                UInt32(dec, radix: 10)
            } else {
                nil
            }
            guard let codePoint, let scalar = UnicodeScalar(codePoint) else {
                return String(match.output.0)
            }
            return String(scalar)
        }
        result = result
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        return result
    }
}
