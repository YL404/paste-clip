import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// macOS inset grouped container matching System Settings section cards.
private final class InsetGroupView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let fill: NSColor = isDark
                ? NSColor.white.withAlphaComponent(0.06)
                : .white
            let border: NSColor = isDark
                ? NSColor.white.withAlphaComponent(highContrast ? 0.24 : 0.10)
                : NSColor.black.withAlphaComponent(highContrast ? 0.22 : 0.08)
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = fill.cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = border.cgColor
        }
    }
}

/// Small circular legend dot paired with storage category labels.
private final class ColorDotView: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: 7, height: 7) }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// Horizontal segmented bar visualizing database, image, and link cache disk usage.
private final class StorageBarView: NSView {
    struct Segment {
        let bytes: Int64
        let color: NSColor
    }

    var segments: [Segment] = [] {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 7)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let track = isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)
        track.setFill()
        bounds.fill()

        let active = segments.filter { $0.bytes > 0 }
        let total = active.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0, bounds.width > 0 else {
            NSGraphicsContext.restoreGraphicsState()
            return
        }

        let gap: CGFloat = 1.5
        let minSegmentWidth: CGFloat = 4
        let totalGaps = CGFloat(max(active.count - 1, 0)) * gap
        let usableWidth = max(bounds.width - totalGaps, 0)

        var widths = active.map { segment -> CGFloat in
            max(minSegmentWidth, usableWidth * CGFloat(segment.bytes) / CGFloat(total))
        }
        let sumWidths = widths.reduce(0, +)
        if sumWidths > usableWidth, sumWidths > 0 {
            let scale = usableWidth / sumWidths
            widths = widths.map { $0 * scale }
        }

        var x: CGFloat = 0
        for (index, segment) in active.enumerated() {
            let w = index == active.count - 1 ? max(0, bounds.width - x) : widths[index]
            segment.color.setFill()
            NSRect(x: x, y: 0, width: w, height: bounds.height).fill()
            x += w + gap
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Subtle green confirmation pill shown after storage cleanup completes.
private final class FeedbackBannerView: NSView {
    private let cornerRadius: CGFloat = 7

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = NSColor.systemGreen.withAlphaComponent(isDark ? 0.16 : 0.12)
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        fill.setFill()
        path.fill()
    }
}

/// Settings window with shortcut recorder, launch-at-login switch, and storage usage controls.
/// Created on demand and released when closed, so it costs no memory while unused.
final class SettingsWindowController: NSObject {
    private static let windowWidth: CGFloat = 420
    private static let windowBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.133, green: 0.133, blue: 0.145, alpha: 1)
            : NSColor(srgbRed: 0.953, green: 0.953, blue: 0.961, alpha: 1)
    }
    private static let databaseColor = NSColor.systemBlue
    private static let imagesColor = NSColor.systemGreen
    private static let cacheColor = NSColor.systemOrange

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
    private var rootStack: NSStackView?
    private var recordButton: NSButton?
    private var messageLabel: NSTextField?
    private var launchAtLoginSwitch: NSSwitch?
    private var storageTotalLabel: NSTextField?
    private var storageBarView: StorageBarView?
    private var databaseCountLabel: NSTextField?
    private var databaseSizeLabel: NSTextField?
    private var imagesCountLabel: NSTextField?
    private var imagesSizeLabel: NSTextField?
    private var cacheSizeLabel: NSTextField?
    private var clearCacheButton: NSButton?
    private var emptyTrashButton: NSButton?
    private var storageFeedbackBanner: FeedbackBannerView?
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
        launchAtLoginSwitch?.state = SMAppService.mainApp.status == .enabled ? .on : .off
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
        // MARK: General Section
        let generalHeading = Self.makeSectionHeading("通用")
        let generalGroup = InsetGroupView()
        generalGroup.translatesAutoresizingMaskIntoConstraints = false

        let shortcutLabel = NSTextField(labelWithString: "唤出快捷键")
        shortcutLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        shortcutLabel.textColor = .labelColor

        let button = NSButton(title: Shortcut.load().displayString, target: self, action: #selector(startRecording))
        button.setAccessibilityLabel("录制唤出快捷键")
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 128).isActive = true

        let shortcutRow = Self.makeFormRow(leading: shortcutLabel, trailing: button)

        let message = NSTextField(wrappingLabelWithString: "")
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.preferredMaxLayoutWidth = Self.windowWidth - 56
        message.isHidden = true

        let shortcutBlock = NSStackView(views: [shortcutRow, message])
        shortcutBlock.orientation = .vertical
        shortcutBlock.alignment = .leading
        shortcutBlock.spacing = 6
        shortcutBlock.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        shortcutBlock.translatesAutoresizingMaskIntoConstraints = false

        let generalDivider = HairlineView()
        generalDivider.translatesAutoresizingMaskIntoConstraints = false
        let generalDividerRow = NSStackView(views: [generalDivider])
        generalDividerRow.orientation = .horizontal
        generalDividerRow.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        generalDividerRow.translatesAutoresizingMaskIntoConstraints = false

        let loginLabel = NSTextField(labelWithString: "开机时自动启动")
        loginLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        loginLabel.textColor = .labelColor

        let loginSwitch = NSSwitch()
        loginSwitch.controlSize = .small
        loginSwitch.target = self
        loginSwitch.action = #selector(toggleLaunchAtLogin)
        loginSwitch.setAccessibilityLabel("开机时自动启动")

        let loginRow = Self.makeFormRow(leading: loginLabel, trailing: loginSwitch)
        let loginContainer = NSStackView(views: [loginRow])
        loginContainer.orientation = .vertical
        loginContainer.alignment = .leading
        loginContainer.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        loginContainer.translatesAutoresizingMaskIntoConstraints = false

        let generalStack = NSStackView(views: [shortcutBlock, generalDividerRow, loginContainer])
        generalStack.orientation = .vertical
        generalStack.alignment = .leading
        generalStack.spacing = 0
        generalStack.translatesAutoresizingMaskIntoConstraints = false
        generalGroup.addSubview(generalStack)

        // MARK: Storage Section
        let storageHeading = Self.makeSectionHeading("存储空间")
        let storageGroup = InsetGroupView()
        storageGroup.translatesAutoresizingMaskIntoConstraints = false

        let totalTitle = NSTextField(labelWithString: "数据总占用")
        totalTitle.font = .systemFont(ofSize: NSFont.systemFontSize)
        totalTitle.textColor = .labelColor

        let totalValue = NSTextField(labelWithString: "")
        totalValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        totalValue.textColor = .labelColor
        totalValue.alignment = .right

        let totalRow = Self.makeFormRow(leading: totalTitle, trailing: totalValue)

        let bar = StorageBarView()
        bar.translatesAutoresizingMaskIntoConstraints = false

        let dbCount = Self.makeCountLabel()
        let dbSize = Self.makeSizeLabel()
        let dbRow = Self.makeStorageRow(color: Self.databaseColor, title: "文本与索引", countLabel: dbCount, sizeLabel: dbSize)

        let imgCount = Self.makeCountLabel()
        let imgSize = Self.makeSizeLabel()
        let imgRow = Self.makeStorageRow(color: Self.imagesColor, title: "图片", countLabel: imgCount, sizeLabel: imgSize)

        let cacheSize = Self.makeSizeLabel()
        let cacheRow = Self.makeStorageRow(color: Self.cacheColor, title: "链接缓存", countLabel: nil, sizeLabel: cacheSize)

        let breakdownStack = NSStackView(views: [dbRow, imgRow, cacheRow])
        breakdownStack.orientation = .vertical
        breakdownStack.alignment = .leading
        breakdownStack.spacing = 6

        let actionsDivider = HairlineView()
        actionsDivider.translatesAutoresizingMaskIntoConstraints = false

        let clearCache = NSButton(title: "清理链接缓存", target: self, action: #selector(clearThumbnailCache))
        clearCache.isEnabled = false
        let emptyTrash = NSButton(title: "清空回收站…", target: self, action: #selector(confirmEmptyTrash))
        emptyTrash.isEnabled = false

        let actionSpacer = NSView()
        actionSpacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let actionRow = NSStackView(views: [actionSpacer, clearCache, emptyTrash])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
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
        feedbackLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let feedbackStack = NSStackView(views: [feedbackIcon, feedbackLabel])
        feedbackStack.orientation = .horizontal
        feedbackStack.alignment = .centerY
        feedbackStack.spacing = 6
        feedbackStack.translatesAutoresizingMaskIntoConstraints = false

        let feedbackBanner = FeedbackBannerView()
        feedbackBanner.translatesAutoresizingMaskIntoConstraints = false
        feedbackBanner.addSubview(feedbackStack)
        feedbackBanner.isHidden = true

        let storageStack = NSStackView(views: [totalRow, bar, breakdownStack, actionsDivider, actionRow, feedbackBanner])
        storageStack.orientation = .vertical
        storageStack.alignment = .leading
        storageStack.spacing = 10
        storageStack.edgeInsets = NSEdgeInsets(top: 11, left: 12, bottom: 12, right: 12)
        storageStack.setCustomSpacing(8, after: totalRow)
        storageStack.setCustomSpacing(10, after: breakdownStack)
        storageStack.setCustomSpacing(10, after: actionsDivider)
        storageStack.setCustomSpacing(8, after: actionRow)
        storageStack.translatesAutoresizingMaskIntoConstraints = false
        storageGroup.addSubview(storageStack)

        // MARK: Root Layout
        let generalSection = NSStackView(views: [generalHeading, generalGroup])
        generalSection.orientation = .vertical
        generalSection.alignment = .leading
        generalSection.spacing = 6

        let storageSection = NSStackView(views: [storageHeading, storageGroup])
        storageSection.orientation = .vertical
        storageSection.alignment = .leading
        storageSection.spacing = 6

        let root = NSStackView(views: [generalSection, storageSection])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(root)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 320),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = "PasteClip 设置"
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.backgroundColor = Self.windowBackground
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.delegate = self

        let groupWidth = Self.windowWidth - 32
        let innerWidth = groupWidth - 24
        let topAnchor = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? container.topAnchor
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.widthAnchor.constraint(equalToConstant: Self.windowWidth),

            generalGroup.widthAnchor.constraint(equalToConstant: groupWidth),
            generalStack.topAnchor.constraint(equalTo: generalGroup.topAnchor),
            generalStack.leadingAnchor.constraint(equalTo: generalGroup.leadingAnchor),
            generalStack.trailingAnchor.constraint(equalTo: generalGroup.trailingAnchor),
            generalStack.bottomAnchor.constraint(equalTo: generalGroup.bottomAnchor),
            shortcutBlock.widthAnchor.constraint(equalToConstant: groupWidth),
            shortcutRow.widthAnchor.constraint(equalToConstant: innerWidth),
            generalDividerRow.widthAnchor.constraint(equalToConstant: groupWidth),
            generalDivider.widthAnchor.constraint(equalToConstant: innerWidth),
            generalDivider.heightAnchor.constraint(equalToConstant: 0.5),
            loginContainer.widthAnchor.constraint(equalToConstant: groupWidth),
            loginRow.widthAnchor.constraint(equalToConstant: innerWidth),

            storageGroup.widthAnchor.constraint(equalToConstant: groupWidth),
            storageStack.topAnchor.constraint(equalTo: storageGroup.topAnchor),
            storageStack.leadingAnchor.constraint(equalTo: storageGroup.leadingAnchor),
            storageStack.trailingAnchor.constraint(equalTo: storageGroup.trailingAnchor),
            storageStack.bottomAnchor.constraint(equalTo: storageGroup.bottomAnchor),
            totalRow.widthAnchor.constraint(equalToConstant: innerWidth),
            bar.widthAnchor.constraint(equalToConstant: innerWidth),
            bar.heightAnchor.constraint(equalToConstant: 7),
            dbRow.widthAnchor.constraint(equalToConstant: innerWidth),
            imgRow.widthAnchor.constraint(equalToConstant: innerWidth),
            cacheRow.widthAnchor.constraint(equalToConstant: innerWidth),
            actionsDivider.widthAnchor.constraint(equalToConstant: innerWidth),
            actionsDivider.heightAnchor.constraint(equalToConstant: 0.5),
            actionRow.widthAnchor.constraint(equalToConstant: innerWidth),
            feedbackBanner.widthAnchor.constraint(equalToConstant: innerWidth),
            feedbackStack.topAnchor.constraint(equalTo: feedbackBanner.topAnchor, constant: 6),
            feedbackStack.bottomAnchor.constraint(equalTo: feedbackBanner.bottomAnchor, constant: -6),
            feedbackStack.leadingAnchor.constraint(equalTo: feedbackBanner.leadingAnchor, constant: 10),
            feedbackStack.trailingAnchor.constraint(lessThanOrEqualTo: feedbackBanner.trailingAnchor, constant: -10),
        ])

        rootStack = root
        recordButton = button
        messageLabel = message
        launchAtLoginSwitch = loginSwitch
        storageTotalLabel = totalValue
        storageBarView = bar
        databaseCountLabel = dbCount
        databaseSizeLabel = dbSize
        imagesCountLabel = imgCount
        imagesSizeLabel = imgSize
        cacheSizeLabel = cacheSize
        clearCacheButton = clearCache
        emptyTrashButton = emptyTrash
        storageFeedbackBanner = feedbackBanner
        storageFeedbackLabel = feedbackLabel

        self.window = window
        resizeWindowKeepingTop()
        window.center()
        return window
    }

    private static func makeSectionHeading(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: "  \(title)")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeFormRow(leading: NSView, trailing: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [leading, spacer, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private static func makeCountLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private static func makeSizeLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "—")
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    private static func makeStorageRow(
        color: NSColor,
        title: String,
        countLabel: NSTextField?,
        sizeLabel: NSTextField
    ) -> NSStackView {
        let dot = ColorDotView(color: color)
        dot.setContentHuggingPriority(.required, for: .horizontal)
        dot.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var views: [NSView] = [dot, titleLabel]
        if let countLabel {
            views.append(countLabel)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        views.append(spacer)
        views.append(sizeLabel)

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        return row
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    /// Resizes the window to its updated Auto Layout height while keeping the top edge anchored.
    private func resizeWindowKeepingTop() {
        guard let window, let rootStack else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let titlebarHeight = window.frame.height - window.contentLayoutRect.height
        let targetHeight = titlebarHeight + rootStack.fittingSize.height
        let currentFrame = window.frame
        guard abs(targetHeight - currentFrame.height) > 0.5 else { return }
        let newOrigin = NSPoint(x: currentFrame.minX, y: currentFrame.maxY - targetHeight)
        window.setFrame(NSRect(origin: newOrigin, size: NSSize(width: Self.windowWidth, height: targetHeight)), display: true, animate: false)
    }

    // MARK: - Storage

    private func refreshStorage(showLoading: Bool) {
        storageTask?.cancel()
        if showLoading {
            storageTotalLabel?.stringValue = "计算中…"
            storageBarView?.segments = []
            databaseCountLabel?.stringValue = ""
            databaseSizeLabel?.stringValue = "—"
            imagesCountLabel?.stringValue = ""
            imagesSizeLabel?.stringValue = "—"
            cacheSizeLabel?.stringValue = "—"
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
        storageTotalLabel?.stringValue = Self.formatBytes(usage.totalBytes)
        storageBarView?.segments = [
            .init(bytes: usage.databaseBytes, color: Self.databaseColor),
            .init(bytes: usage.imagesBytes, color: Self.imagesColor),
            .init(bytes: usage.thumbnailCacheBytes, color: Self.cacheColor),
        ]
        databaseCountLabel?.stringValue = "历史 \(historyCount.formatted()) 条 · 回收站 \(trashCount.formatted()) 条"
        databaseSizeLabel?.stringValue = Self.formatBytes(usage.databaseBytes)
        imagesCountLabel?.stringValue = "\(usage.imageCount.formatted()) 张"
        imagesSizeLabel?.stringValue = Self.formatBytes(usage.imagesBytes)
        cacheSizeLabel?.stringValue = Self.formatBytes(usage.thumbnailCacheBytes)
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
        guard let banner = storageFeedbackBanner, let label = storageFeedbackLabel else { return }
        if let feedback = storageFeedback {
            label.stringValue = feedback.message
            let wasHidden = banner.isHidden
            banner.isHidden = false
            if wasHidden {
                resizeWindowKeepingTop()
            }
            if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                banner.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    banner.animator().alphaValue = 1
                }
            } else {
                banner.alphaValue = 1
            }
        } else {
            let wasVisible = !banner.isHidden
            banner.isHidden = true
            banner.alphaValue = 1
            label.stringValue = ""
            if wasVisible {
                resizeWindowKeepingTop()
            }
        }
    }

    private func setGeneralMessage(_ text: String) {
        guard let messageLabel else { return }
        let shouldHide = text.isEmpty
        let changed = messageLabel.isHidden != shouldHide
        messageLabel.stringValue = text
        messageLabel.isHidden = shouldHide
        if changed {
            resizeWindowKeepingTop()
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
            if launchAtLoginSwitch?.state == .on {
                try service.register()
            } else {
                try service.unregister()
            }
            setGeneralMessage("")
        } catch {
            setGeneralMessage("无法修改开机启动：\(error.localizedDescription)")
        }
        if service.status == .requiresApproval {
            setGeneralMessage("请在系统设置的“登录项”中允许 PasteClip")
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLoginSwitch?.state = service.status == .enabled ? .on : .off
    }

    @objc private func startRecording() {
        guard keyMonitor == nil else { return }
        // Release the current shortcut so pressing it again can be recorded.
        hotKey.unregister()
        recordButton?.title = "请按下快捷键…"
        recordButton?.bezelColor = .controlAccentColor
        setGeneralMessage("需包含 ⌘、⌃ 或 ⌥；按 Esc 取消")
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
        recordButton?.bezelColor = nil
        recordButton?.title = current.displayString
        setGeneralMessage(message)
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
        rootStack = nil
        recordButton = nil
        messageLabel = nil
        launchAtLoginSwitch = nil
        storageTotalLabel = nil
        storageBarView = nil
        databaseCountLabel = nil
        databaseSizeLabel = nil
        imagesCountLabel = nil
        imagesSizeLabel = nil
        cacheSizeLabel = nil
        clearCacheButton = nil
        emptyTrashButton = nil
        storageFeedbackBanner = nil
        storageFeedbackLabel = nil
        currentStorage = nil
        pendingCleanup = nil
        storageFeedback = nil
    }
}
