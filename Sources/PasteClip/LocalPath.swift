import Foundation

/// A verified local file or folder referenced by a text clip.
nonisolated struct ResolvedLocalPath: Equatable, Sendable {
    let url: URL
    let isDirectory: Bool
    let isPackage: Bool
    let displayName: String
    let kindDescription: String?
    let fileSize: Int64?

    /// Plain folders open directly into the folder; files and bundles (e.g. `.app`) reveal
    /// inside their parent folder so opening never launches or plays the file.
    var opensDirectly: Bool { isDirectory && !isPackage }

    var actionTitle: String { opensDirectly ? "在访达中打开" : "在访达中显示" }

    var shortActionTitle: String { opensDirectly ? "打开文件夹" : "访达显示" }

    /// Full filesystem path without a trailing slash (except root).
    var fullPath: String {
        let path = url.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }
}

/// Pure parsing and filesystem resolution for local file and directory path text.
nonisolated enum LocalPath {
    static let maxLength = 2048

    /// Fast syntactic pre-check so non-path rows never touch SQLite or the filesystem.
    static func hasPathPrefix(_ text: String) -> Bool {
        let stripped = stripOuterQuotes(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !stripped.isEmpty, !stripped.contains("\0") else { return false }
        if stripped.hasPrefix("//") { return false }
        if stripped.hasPrefix("/") { return stripped.count > 1 }
        if stripped == "~" || stripped.hasPrefix("~/") { return true }
        return stripped.lowercased().hasPrefix("file://")
    }

    /// Extracts ordered filesystem path candidates from a single-line text clip.
    static func candidates(in text: String, homeDirectory: String = NSHomeDirectory()) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxLength,
              !trimmed.contains(where: \.isNewline),
              !trimmed.contains("\0")
        else { return [] }

        let unquoted = stripOuterQuotes(trimmed)
        guard !unquoted.isEmpty else { return [] }

        if unquoted.lowercased().hasPrefix("file://") {
            guard let url = URL(string: unquoted), url.isFileURL else { return [] }
            if let host = url.host(), !host.isEmpty, host.lowercased() != "localhost" {
                return []
            }
            let path = url.absoluteURL.path(percentEncoded: false)
            guard path.count > 1, path.hasPrefix("/") else { return [] }
            return [normalizeTrailingSlash(path)]
        }

        guard !unquoted.hasPrefix("//") else { return [] }
        let expanded: String
        if unquoted == "~" {
            expanded = homeDirectory
        } else if unquoted.hasPrefix("~/") {
            expanded = homeDirectory + String(unquoted.dropFirst())
        } else if unquoted.hasPrefix("/"), unquoted.count > 1 {
            expanded = unquoted
        } else {
            return []
        }

        var results: [String] = []
        func appendUnique(_ path: String) {
            let normalized = normalizeTrailingSlash(path)
            guard normalized.count > 1, normalized.hasPrefix("/"), !results.contains(normalized) else { return }
            results.append(normalized)
        }

        appendUnique(expanded)
        let unescaped = expanded.contains("\\") ? shellUnescape(expanded) : nil
        if let unescaped {
            appendUnique(unescaped)
        }
        if let stripped = stripLineColumnSuffix(expanded) {
            appendUnique(stripped)
        }
        if let unescaped, let stripped = stripLineColumnSuffix(unescaped) {
            appendUnique(stripped)
        }
        return results
    }

    /// Paths under `/Volumes/` or `/Network/` may sit on disconnected SMB/NFS mounts,
    /// so callers should resolve them off the main actor.
    static func mayBlockOnNetworkVolume(_ candidates: [String]) -> Bool {
        candidates.contains { path in
            path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") || path.hasPrefix("/net/")
        }
    }

    /// Returns metadata for the first candidate path that exists on disk.
    static func resolve(candidates: [String]) -> ResolvedLocalPath? {
        let fm = FileManager.default
        for rawPath in candidates {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rawPath, isDirectory: &isDir) else { continue }
            let url = URL(filePath: rawPath, directoryHint: isDir.boolValue ? .isDirectory : .notDirectory)
                .standardizedFileURL
            let target = url.resolvingSymlinksInPath()
            let targetValues = try? target.resourceValues(forKeys: [
                .isPackageKey,
                .localizedNameKey,
                .localizedTypeDescriptionKey,
                .fileSizeKey,
            ])
            let urlValues = try? url.resourceValues(forKeys: [
                .localizedNameKey,
                .localizedTypeDescriptionKey,
            ])
            let isDirectory = isDir.boolValue
            let isPackage = targetValues?.isPackage == true
            let displayName = urlValues?.localizedName ?? url.lastPathComponent
            let kindDescription = targetValues?.localizedTypeDescription ?? urlValues?.localizedTypeDescription
            let fileSize: Int64? = (!isDirectory && !isPackage) ? targetValues?.fileSize.map(Int64.init) : nil
            return ResolvedLocalPath(
                url: url,
                isDirectory: isDirectory,
                isPackage: isPackage,
                displayName: displayName.isEmpty ? url.path(percentEncoded: false) : displayName,
                kindDescription: kindDescription,
                fileSize: fileSize
            )
        }
        return nil
    }

    private static func stripOuterQuotes(_ text: String) -> String {
        guard text.count >= 2 else { return text }
        if (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            return String(text.dropFirst().dropLast())
        }
        return text
    }

    private static func normalizeTrailingSlash(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// Unescapes POSIX backslash-escaped characters commonly pasted from shells (e.g. `My\ File.txt`).
    private static func shellUnescape(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.count)
        var escaped = false
        for char in path {
            if escaped {
                result.append(char)
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else {
                result.append(char)
            }
        }
        if escaped {
            result.append("\\")
        }
        return result
    }

    /// Strips trailing `:line` or `:line:column` suffixes from compiler/editor paths.
    private static func stripLineColumnSuffix(_ path: String) -> String? {
        guard let match = path.firstMatch(of: /^(.+?):\d+(?::\d+)?$/) else { return nil }
        return String(match.output.1)
    }
}
