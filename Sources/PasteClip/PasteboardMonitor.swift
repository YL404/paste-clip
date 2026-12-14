import AppKit
import UniformTypeIdentifiers

/// Polls the general pasteboard; macOS has no change notification for it.
final class PasteboardMonitor {
    // Markers used by password managers and similar apps (https://nspasteboard.org).
    private static let ignoredTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
    ]
    /// Image flavors to try in order. A text flavor wins over any of them.
    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff,
        NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType(UTType.webP.identifier), NSPasteboard.PasteboardType("public.webp"),
        NSPasteboard.PasteboardType("com.compuserve.gif"),
    ]

    private static let urlNameType = NSPasteboard.PasteboardType("public.url-name")
    private let pasteboard = NSPasteboard.general
    private let onText: (String, String?, ClipSource?) -> Void
    private let onImage: (Data, ClipSource?) -> Void
    private let onAccessDenied: () -> Void
    private var changeCount: Int
    private var timer: Timer?

    init(onText: @escaping (String, String?, ClipSource?) -> Void, onImage: @escaping (Data, ClipSource?) -> Void,
         onAccessDenied: @escaping () -> Void) {
        self.onText = onText
        self.onImage = onImage
        self.onAccessDenied = onAccessDenied
        changeCount = pasteboard.changeCount
    }

    static var isAccessDenied: Bool {
        NSPasteboard.general.accessBehavior == .alwaysDeny
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(url)
        }
    }

    func start() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop below.
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Skips the current pasteboard change after PasteClip writes to the pasteboard itself.
    func ignoreCurrentChange() {
        changeCount = pasteboard.changeCount
    }

    private func poll() {
        let count = pasteboard.changeCount
        guard count != changeCount else { return }
        changeCount = count

        guard !Self.isAccessDenied else {
            onAccessDenied()
            return
        }
        // Skip items marked as concealed or transient before reading their contents.
        guard let types = pasteboard.types, Self.ignoredTypes.isDisjoint(with: types) else { return }
        let source = Self.frontmostSource()
        // A plain-text flavor takes priority, so copying an image together with its URL
        // still records the text, as before.
        if let text = pasteboard.string(forType: .string) {
            let linkTitle = pasteboard.string(forType: Self.urlNameType)
            onText(text, linkTitle, source)
            return
        }
        for type in Self.imageTypes {
            guard let data = pasteboard.data(forType: type) else { continue }
            onImage(data, source)
            return
        }
        // Some apps declare a single image flavor under a less common UTI.
        for type in types where !Self.imageTypes.contains(type) && UTType(type.rawValue)?.conforms(to: .image) == true {
            guard let data = pasteboard.data(forType: type) else { continue }
            onImage(data, source)
            return
        }
    }

    private static func frontmostSource() -> ClipSource? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier
        else { return nil }
        return ClipSource(bundleID: bundleID, name: app.localizedName ?? bundleID)
    }
}
