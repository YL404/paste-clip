import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var store: ClipStore?
    private var monitor: PasteboardMonitor?
    private var panel: PanelController?
    private var hotKey: HotKey?
    private var settings: SettingsWindowController?
    private var imageRecordTask: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // NSApplication holds its delegate weakly.
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store: ClipStore
        let images: ImageStorage
        let thumbnails: ThumbnailCache
        do {
            images = try ImageStorage()
            store = try ClipStore(url: Self.databaseURL(), images: images)
            thumbnails = try ThumbnailCache()
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        self.store = store
        logged("Purge trash") { try store.purgeExpiredTrash() }
        let monitor = PasteboardMonitor(
            onText: { text, linkTitle, source in logged("Record clip") { try store.record(text, linkTitle: linkTitle, source: source) } },
            onImage: { [weak self] data, source in self?.recordImage(data, source: source) },
            onAccessDenied: { [weak self] in self?.updateStatusIcon() }
        )
        monitor.start()
        self.monitor = monitor

        panel = PanelController(
            store: store,
            thumbnails: thumbnails,
            onPaste: { [weak self] content in
                Paster.paste(content)
                self?.monitor?.ignoreCurrentChange()
                self?.updateStatusIcon()
            },
            onOpenSettings: { [weak self] in
                self?.showSettings()
            },
            onEmptyTrash: { [weak self] in
                self?.emptyTrash()
            }
        )

        let hotKey = HotKey { [weak self] in self?.togglePanel() }
        if !hotKey.register(.load()) {
            log.error("Failed to register the global shortcut")
        }
        self.hotKey = hotKey
        settings = SettingsWindowController(hotKey: hotKey, store: store, thumbnails: thumbnails)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusIcon()
    }

    private func recordImage(_ data: Data, source: ClipSource?) {
        let copiedAt = Date()
        let thumbSize = ThumbnailCache.size
        let previous = imageRecordTask
        imageRecordTask = Task { @concurrent [weak self] in
            _ = await previous?.value
            guard let image = ClipImage(data: data) else { return }
            let thumbnail = ClipImage.thumbnailPNG(from: image.png, size: thumbSize)
            await MainActor.run { [weak self] in
                guard let self, let store = self.store else { return }
                logged("Record image") {
                    try store.record(image, thumbnail: thumbnail, thumbnailSize: thumbSize,
                                     source: source, usedAt: copiedAt)
                }
                self.panel?.reloadIfVisible()
            }
        }
    }

    @objc private func togglePanel() {
        guard let panel else { return }
        panel.isVisible ? panel.hide() : panel.show()
    }

    // MARK: - Status menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateStatusIcon()
        menu.removeAllItems()
        if PasteboardMonitor.isAccessDenied {
            menu.addItem(withTitle: "无法读取剪贴板：请在“隐私与安全性”中允许 PasteClip 访问…",
                         action: #selector(openPrivacySettings), keyEquivalent: "")
        }
        if !Paster.isTrusted {
            menu.addItem(withTitle: "自动粘贴需要辅助功能权限，前往开启…",
                         action: #selector(openAccessibilitySettings), keyEquivalent: "")
        }
        if menu.numberOfItems > 0 {
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "打开剪贴板历史（\(Shortcut.load().displayString)）",
                     action: #selector(togglePanel), keyEquivalent: "")
        menu.addItem(withTitle: "清空回收站…", action: #selector(emptyTrash), keyEquivalent: "")
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 PasteClip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func updateStatusIcon() {
        let warning = PasteboardMonitor.isAccessDenied || !Paster.isTrusted
        let symbol = warning ? "exclamationmark.triangle" : "doc.on.clipboard"
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PasteClip")
    }

    @objc private func openPrivacySettings() {
        PasteboardMonitor.openPrivacySettings()
    }

    @objc private func openAccessibilitySettings() {
        Paster.openAccessibilitySettings()
    }

    @objc private func showSettings() {
        settings?.show()
    }

    @objc private func emptyTrash() {
        let alert = SettingsWindowController.makeEmptyTrashAlert()
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn, let store else { return }
        logged("Empty trash") { try store.emptyTrash() }
        settings?.refreshStorageIfVisible()
    }

    // MARK: - Helpers

    private static func databaseURL() throws -> URL {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "PasteClip", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "clips.sqlite")
    }
}
