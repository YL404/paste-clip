import AppKit

/// Per-panel-session cache for resolving local file path clips and opening them in Finder.
/// Cleared when the panel closes so nothing stays resident and paths re-check on next open.
final class LocalPathCache {
    private enum Resolution {
        case resolved(ResolvedLocalPath)
        case missing
    }

    private var cache: [Int64: Resolution] = [:]
    private var tasks: [Int64: (id: UUID, task: Task<Void, Never>)] = [:]
    var onResolve: ((Int64) -> Void)?

    /// Returns the resolved path for `clipID`, or nil if it is not an existing local path
    /// (or is still being checked off the main actor for a mounted volume).
    func resolvedPath(for clipID: Int64, text: () -> String?) -> ResolvedLocalPath? {
        if let cached = cache[clipID] {
            return switch cached {
            case .resolved(let path): path
            case .missing: nil
            }
        }
        if tasks[clipID] != nil {
            return nil
        }
        guard let raw = text() else {
            cache[clipID] = .missing
            return nil
        }
        let candidates = LocalPath.candidates(in: raw)
        guard !candidates.isEmpty else {
            cache[clipID] = .missing
            return nil
        }
        if LocalPath.mayBlockOnNetworkVolume(candidates) {
            resolveInBackground(clipID, candidates: candidates)
            return nil
        }
        let resolved = LocalPath.resolve(candidates: candidates)
        cache[clipID] = resolved.map(Resolution.resolved) ?? .missing
        return resolved
    }

    /// Cancels in-flight volume checks and drops all cached entries.
    func reset() {
        for entry in tasks.values {
            entry.task.cancel()
        }
        tasks = [:]
        cache = [:]
    }

    /// Rasterized Finder icon for `resolved` at `size`, avoiding retaining full multi-resolution icon sets.
    static func icon(for resolved: ResolvedLocalPath, size: CGSize) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: resolved.fullPath)
        return AppIconCache.rasterize(source, size: size)
    }

    /// Opens plain folders directly in Finder; reveals files and packages inside their parent folder.
    static func open(_ resolved: ResolvedLocalPath) {
        if resolved.opensDirectly {
            NSWorkspace.shared.open(resolved.url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([resolved.url])
        }
    }

    private func resolveInBackground(_ clipID: Int64, candidates: [String]) {
        let id = UUID()
        let task = Task { @concurrent [weak self] in
            let resolved = LocalPath.resolve(candidates: candidates)
            guard !Task.isCancelled else { return }
            await self?.finish(clipID, id: id, resolved: resolved)
        }
        tasks[clipID] = (id, task)
    }

    private func finish(_ clipID: Int64, id: UUID, resolved: ResolvedLocalPath?) {
        guard tasks[clipID]?.id == id else { return }
        tasks[clipID] = nil
        cache[clipID] = resolved.map(Resolution.resolved) ?? .missing
        if resolved != nil {
            onResolve?(clipID)
        }
    }
}
