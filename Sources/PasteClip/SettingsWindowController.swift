import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// Settings window with shortcut recorder, launch-at-login switch, and storage usage controls.
/// Created on demand and released when closed, so it costs no memory while unused.
final class SettingsWindowController: NSObject {
    private struct StorageSnapshot {
        let usage: DiskUsage
        let historyCount: Int
        let trashCount: Int
    }

    private enum PendingCleanup {
        case cache(beforeBytes: Int64)
        case trash(beforeBytes: Int64?, removedCount: Int)
    }

    private enum StorageFeedback: Equatable {
        case clearedCache(freedBytes: Int64)
        case emptiedTrash(removedCount: Int, freedBytes: Int64)

        var message: String {
            switch self {
            case .clearedCache(let freedBytes):
                if freedBytes > 0 {
                    return "已清理链接缓存，释放 \(SettingsWindowController.formatBytes(freedBytes))"
                }
                return "已清理链接缓存"
            case .emptiedTrash(let removedCount, let freedBytes):
                switch (removedCount > 0, freedBytes > 0) {
                case (true, true):
                    return "已清空回收站（\(removedCount.formatted()) 条，释放 \(SettingsWindowController.formatBytes(freedBytes))）"
                case (true, false):
                    return "已清空回收站（\(removedCount.formatted()) 条）"
                case (false, true):
                    return "已清空回收站，释放 \(SettingsWindowController.formatBytes(freedBytes))"
                case (false, false):
                    return "已清空回收站"
                }
            }
        }

        func isStale(for usage: DiskUsage, trashCount: Int) -> Bool {
            switch self {
            case .clearedCache:
                return usage.thumbnailCacheBytes > 0
            case .emptiedTrash:
                return trashCount > 0
            }
        }
    }

    private let hotKey: HotKey
    private let store: ClipStore
    private let thumbnails: ThumbnailCache
    private var window: NSWindow?
    private var recordButton: NSButton?
    private var messageLabel: NSTextField?
    private var launchAtLoginCheckbox: NSButton?
    private var storageTotalLabel: NSTextField?
    private var databaseDetailLabel: NSTextField?
    private var imagesDetailLabel: NSTextField?
    private var cacheDetailLabel: NSTextField?
    private var clearCacheButton: NSButton?
    private var emptyTrashButton: NSButton?
    private var storageFeedbackRow: NSStackView?
    private var storageFeedbackLabel: NSTextField?
    private var keyMonitor: Any?
    private var storageTask: Task<Void, Never>?
    private var cacheClearTask: Task<Void, Never>?
    private var currentStorage: StorageSnapshot?
    private var pendingCleanup: PendingCleanup?
    private var storageFeedback: StorageFeedback?

    init(hotKey: HotKey, store: ClipStore, thumbnails: ThumbnailCache) {
        self.hotKey = hotKey
        self.store = store
        self.thumbnails = thumbnails
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        // The user may have changed login items in System Settings meanwhile.
        launchAtLoginCheckbox?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        refreshStorage(showLoading: storageTotalLabel?.stringValue.isEmpty != false)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func refreshStorageIfVisible() {
        guard window?.isVisible == true else { return }
        refreshStorage(showLoading: false)
    }

    static func makeEmptyTrashAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "清空回收站？"
        alert.informativeText = "回收站中的记录将被永久删除，无法恢复。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        return alert
    }

    private func makeWindow() -> NSWindow {
        let label = NSTextField(labelWithString: "唤出快捷键：")
        let button = NSButton(title: Shortcut.load().displayString, target: self, action: #selector(startRecording))
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        let message = NSTextField(labelWithString: "")
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let checkbox = NSButton(checkboxWithTitle: "开机时自动启动", target: self, action: #selector(toggleLaunchAtLogin))

        let separator = NSBox()
        separator.boxType = .separator

        let totalLabel = NSTextField(labelWithString: "")
        totalLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)

        let dbDetail = Self.makeDetailValueLabel()
        let imgDetail = Self.makeDetailValueLabel()
        let cacheDetail = Self.makeDetailValueLabel()
        let detailGrid = NSGridView(views: [
            [Self.makeDetailTitleLabel("文本与索引"), dbDetail],
            [Self.makeDetailTitleLabel("图片"), imgDetail],
            [Self.makeDetailTitleLabel("链接缓存"), cacheDetail],
        ])
        detailGrid.rowSpacing = 4
        detailGrid.columnSpacing = 12
        detailGrid.column(at: 0).xPlacement = .leading
        detailGrid.column(at: 1).xPlacement = .leading

        let clearCache = NSButton(title: "清理链接缓存", target: self, action: #selector(clearThumbnailCache))
        clearCache.isEnabled = false
        let emptyTrash = NSButton(title: "清空回收站…", target: self, action: #selector(confirmEmptyTrash))
        emptyTrash.isEnabled = false
        let actionRow = NSStackView(views: [clearCache, emptyTrash])
        actionRow.spacing = 8

        let feedbackIcon = NSImageView()
        feedbackIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize, weight: .medium))
        feedbackIcon.contentTintColor = .systemGreen
        feedbackIcon.setContentHuggingPriority(.required, for: .horizontal)
        feedbackIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let feedbackLabel = NSTextField(labelWithString: "")
        feedbackLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        feedbackLabel.textColor = .secondaryLabelColor
        feedbackLabel.lineBreakMode = .byTruncatingTail

        let feedbackRow = NSStackView(views: [feedbackIcon, feedbackLabel])
        feedbackRow.spacing = 5
        feedbackRow.alignment = .centerY
        feedbackRow.alphaValue = 0
        feedbackRow.setAccessibilityHidden(true)

        let row = NSStackView(views: [label, button])
        let stack = NSStackView(views: [row, message, checkbox, separator, totalLabel, detailGrid, actionRow, feedbackRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 14, right: 20)
        stack.setCustomSpacing(14, after: checkbox)
        stack.setCustomSpacing(14, after: separator)
        stack.setCustomSpacing(12, after: detailGrid)
        stack.setCustomSpacing(6, after: actionRow)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 380),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.title = "PasteClip 设置"
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.layoutIfNeeded()
        window.center()

        recordButton = button
        messageLabel = message
        launchAtLoginCheckbox = checkbox
        storageTotalLabel = totalLabel
        databaseDetailLabel = dbDetail
        imagesDetailLabel = imgDetail
        cacheDetailLabel = cacheDetail
        clearCacheButton = clearCache
        emptyTrashButton = emptyTrash
        storageFeedbackRow = feedbackRow
        storageFeedbackLabel = feedbackLabel
        return window
    }

    private static func makeDetailTitleLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeDetailValueLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "—")
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    // MARK: - Storage

    private func refreshStorage(showLoading: Bool) {
        storageTask?.cancel()
        if showLoading {
            storageTotalLabel?.stringValue = "数据占用：计算中…"
            databaseDetailLabel?.stringValue = "—"
            imagesDetailLabel?.stringValue = "—"
            cacheDetailLabel?.stringValue = "—"
        }
        let databaseURL = store.url
        let imagesDirectory = store.imagesDirectory
        let thumbnailCacheDirectory = thumbnails.directory
        storageTask = Task { [weak self] in
            let usage = await StorageUsage.measure(
                databaseURL: databaseURL,
                imagesDirectory: imagesDirectory,
                thumbnailCacheDirectory: thumbnailCacheDirectory
            )
            guard let self, !Task.isCancelled, self.window != nil else { return }
            let historyCount = logged("Count history") { try self.store.count(in: .history, matching: "") } ?? 0
            let trashCount = logged("Count trash") { try self.store.count(in: .trash, matching: "") } ?? 0
            self.applyStorage(usage, historyCount: historyCount, trashCount: trashCount)
            self.storageTask = nil
        }
    }

    private func applyStorage(_ usage: DiskUsage, historyCount: Int, trashCount: Int) {
        currentStorage = StorageSnapshot(usage: usage, historyCount: historyCount, trashCount: trashCount)
        storageTotalLabel?.stringValue = "数据占用：\(Self.formatBytes(usage.totalBytes))"
        databaseDetailLabel?.stringValue = "\(Self.formatBytes(usage.databaseBytes))（历史 \(historyCount.formatted()) 条 · 回收站 \(trashCount.formatted()) 条）"
        imagesDetailLabel?.stringValue = "\(Self.formatBytes(usage.imagesBytes))（\(usage.imageCount.formatted()) 张）"
        cacheDetailLabel?.stringValue = Self.formatBytes(usage.thumbnailCacheBytes)
        if cacheClearTask == nil {
            clearCacheButton?.isEnabled = usage.thumbnailCacheBytes > 0
        }
        emptyTrashButton?.isEnabled = trashCount > 0

        if let completed = pendingCleanup {
            pendingCleanup = nil
            switch completed {
            case .cache(let beforeBytes):
                storageFeedback = .clearedCache(freedBytes: max(0, beforeBytes - usage.thumbnailCacheBytes))
            case .trash(let beforeBytes, let removedCount):
                let afterBytes = usage.databaseBytes + usage.imagesBytes
                let freedBytes = beforeBytes.map { max(0, $0 - afterBytes) } ?? 0
                storageFeedback = .emptiedTrash(removedCount: removedCount, freedBytes: freedBytes)
            }
            applyStorageFeedback(animated: true)
        } else if let feedback = storageFeedback, feedback.isStale(for: usage, trashCount: trashCount) {
            storageFeedback = nil
            applyStorageFeedback(animated: false)
        }
    }

    private func applyStorageFeedback(animated: Bool) {
        guard let row = storageFeedbackRow, let label = storageFeedbackLabel else { return }
        if let feedback = storageFeedback {
            label.stringValue = feedback.message
            row.setAccessibilityHidden(false)
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    row.animator().alphaValue = 1
                }
            } else {
                row.alphaValue = 1
            }
        } else {
            row.alphaValue = 0
            label.stringValue = ""
            row.setAccessibilityHidden(true)
        }
    }

    @objc private func clearThumbnailCache() {
        guard cacheClearTask == nil else { return }
        let beforeBytes = currentStorage?.usage.thumbnailCacheBytes ?? 0
        storageTask?.cancel()
        storageTask = nil
        pendingCleanup = nil
        storageFeedback = nil
        applyStorageFeedback(animated: false)
        clearCacheButton?.isEnabled = false
        clearCacheButton?.title = "清理中…"
        let thumbnails = self.thumbnails
        cacheClearTask = Task { [weak self] in
            var failure: Error?
            do {
                try await thumbnails.clearDiskCache()
            } catch {
                log.error("Clear thumbnail cache failed: \(String(describing: error), privacy: .public)")
                failure = error
            }
            guard let self else { return }
            self.cacheClearTask = nil
            guard let window = self.window else { return }
            self.clearCacheButton?.title = "清理链接缓存"
            if failure == nil {
                self.pendingCleanup = .cache(beforeBytes: beforeBytes)
            }
            self.refreshStorage(showLoading: false)
            if let failure {
                let alert = NSAlert(error: failure)
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }

    @objc private func confirmEmptyTrash() {
        guard let window else { return }
        let alert = Self.makeEmptyTrashAlert()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let beforeBytes = self.currentStorage.map { $0.usage.databaseBytes + $0.usage.imagesBytes }
            let beforeCount = (try? self.store.count(in: .trash, matching: "")) ?? self.currentStorage?.trashCount ?? 0
            self.pendingCleanup = nil
            self.storageFeedback = nil
            self.applyStorageFeedback(animated: false)
            do {
                try self.store.emptyTrash()
                self.pendingCleanup = .trash(beforeBytes: beforeBytes, removedCount: beforeCount)
                self.refreshStorage(showLoading: false)
            } catch {
                log.error("Empty trash failed: \(String(describing: error), privacy: .public)")
                self.refreshStorage(showLoading: false)
                Task { [weak self] in
                    guard let window = self?.window else { return }
                    let errorAlert = NSAlert(error: error)
                    _ = await errorAlert.beginSheetModal(for: window)
                }
            }
        }
    }

    // MARK: - Launch at login & Shortcut

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if launchAtLoginCheckbox?.state == .on {
                try service.register()
            } else {
                try service.unregister()
            }
            messageLabel?.stringValue = ""
        } catch {
            messageLabel?.stringValue = "无法修改开机启动：\(error.localizedDescription)"
        }
        if service.status == .requiresApproval {
            messageLabel?.stringValue = "请在系统设置的“登录项”中允许 PasteClip"
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLoginCheckbox?.state = service.status == .enabled ? .on : .off
    }

    @objc private func startRecording() {
        guard keyMonitor == nil else { return }
        // Release the current shortcut so pressing it again can be recorded.
        hotKey.unregister()
        recordButton?.title = "请按下快捷键…"
        messageLabel?.stringValue = "需包含 ⌘、⌃ 或 ⌥；按 Esc 取消"
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.record(event) ? nil : event
        }
    }

    /// Returns true when the event was consumed by the recorder.
    private func record(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.isEmpty, Int(event.keyCode) == kVK_Escape {
            finishRecording(message: "")
            return true
        }
        guard !flags.isDisjoint(with: [.command, .control, .option]) else {
            NSSound.beep()
            return true
        }
        let shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: Self.carbonModifiers(flags), key: Self.keyName(event))
        if hotKey.register(shortcut) {
            shortcut.save()
            finishRecording(message: "")
        } else {
            finishRecording(message: "\(shortcut.displayString) 无法注册，可能已被其他 app 占用")
        }
        return true
    }

    private func finishRecording(message: String) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        let current = Shortcut.load()
        // Restores the saved shortcut after a cancel or failure, or re-registers the new one.
        if !hotKey.register(current) {
            log.error("Failed to register the global shortcut")
        }
        recordButton?.title = current.displayString
        messageLabel?.stringValue = message
    }

    private static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        return UInt32(modifiers)
    }

    private static let specialKeyNames: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    private static func keyName(_ event: NSEvent) -> String {
        if let name = specialKeyNames[Int(event.keyCode)] { return name }
        // Without modifiers applied, ⇧⌘1 shows as "1" instead of "!".
        return event.characters(byApplyingModifiers: [])?.uppercased() ?? "?"
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if keyMonitor != nil {
            finishRecording(message: "")
        }
        storageTask?.cancel()
        storageTask = nil
        window = nil
        recordButton = nil
        messageLabel = nil
        launchAtLoginCheckbox = nil
        storageTotalLabel = nil
        databaseDetailLabel = nil
        imagesDetailLabel = nil
        cacheDetailLabel = nil
        clearCacheButton = nil
        emptyTrashButton = nil
        storageFeedbackRow = nil
        storageFeedbackLabel = nil
        currentStorage = nil
        pendingCleanup = nil
        storageFeedback = nil
    }
}
