import AppKit

/// Borderless panel that takes keyboard focus without activating the app,
/// so the previously active app stays frontmost and receives the paste.
private final class ClipPanel: NSPanel {
    private enum DragState {
        case idle
        case pending(startWindow: NSPoint, startScreen: NSPoint, onClick: () -> Void)
        case dragging
    }

    private static let dragThreshold: CGFloat = 4

    var keyEquivalentHandler: ((NSEvent) -> Bool)?
    var onModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?
    /// Returns a click action if a single left-press may drag the panel on movement;
    /// nil lets AppKit deliver the event to the underlying control directly.
    var panelDragClickHandler: ((NSPoint) -> (() -> Void)?)?
    /// Handles a multi-click (e.g. double-click on a list row) without entering NSTableView's tracking loop.
    var multiClickHandler: ((NSPoint) -> Bool)?
    var onDragBegin: ((NSPoint) -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onDragEnd: (() -> Void)?

    private var dragState = DragState.idle

    override var canBecomeKey: Bool { true }

    func cancelDrag() {
        if case .dragging = dragState {
            onDragEnd?()
            NSCursor.pop()
        }
        dragState = .idle
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        keyEquivalentHandler?(event) == true || super.performKeyEquivalent(with: event)
    }

    // Caught here because the search field's editor, not the panel, is first responder.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            onModifiersChanged?(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
            super.sendEvent(event)
        case .leftMouseDown:
            cancelDrag()
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                if event.clickCount == 1, let onClick = panelDragClickHandler?(event.locationInWindow) {
                    dragState = .pending(
                        startWindow: event.locationInWindow,
                        startScreen: NSEvent.mouseLocation,
                        onClick: onClick
                    )
                    return
                }
                if event.clickCount >= 2, multiClickHandler?(event.locationInWindow) == true {
                    return
                }
            }
            super.sendEvent(event)
        case .leftMouseDragged:
            switch dragState {
            case .idle:
                super.sendEvent(event)
            case .pending(let startWindow, let startScreen, _):
                let dx = event.locationInWindow.x - startWindow.x
                let dy = event.locationInWindow.y - startWindow.y
                guard hypot(dx, dy) >= Self.dragThreshold else { return }
                dragState = .dragging
                NSCursor.arrow.push()
                onDragBegin?(startScreen)
                onDrag?(NSEvent.mouseLocation)
            case .dragging:
                NSCursor.arrow.set()
                onDrag?(NSEvent.mouseLocation)
            }
        case .leftMouseUp:
            switch dragState {
            case .idle:
                super.sendEvent(event)
            case .pending(_, _, let onClick):
                dragState = .idle
                onClick()
            case .dragging:
                cancelDrag()
            }
        case .rightMouseDown:
            cancelDrag()
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }
}

/// Transparent area around the glass card. A click there counts as a click outside the panel.
private final class MarginView: NSView {
    var onMouseDown: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
    }
}

/// Rounded translucent strip for mode bars and permission warnings, adapting to Light/Dark appearance.
private final class TintedStripView: NSView {
    private let tint: NSColor
    private let cornerRadius: CGFloat = 9

    init(tint: NSColor) {
        self.tint = tint
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let fillAlpha: CGFloat = isDark ? (highContrast ? 0.24 : 0.16) : (highContrast ? 0.20 : 0.13)
        let strokeAlpha: CGFloat = isDark ? (highContrast ? 0.44 : 0.28) : (highContrast ? 0.38 : 0.24)

        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        tint.withAlphaComponent(fillAlpha).setFill()
        path.fill()

        let strokeRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let strokePath = NSBezierPath(
            roundedRect: strokeRect,
            xRadius: max(cornerRadius - 0.5, 0),
            yRadius: max(cornerRadius - 0.5, 0)
        )
        strokePath.lineWidth = 1
        tint.withAlphaComponent(strokeAlpha).setStroke()
        strokePath.stroke()
    }
}

/// Compact keycap badge drawn behind shortcut symbols in the panel footer.
private final class KeycapBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    init(_ text: String) {
        super.init(frame: .zero)
        label.stringValue = text
        label.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.065)
        let path = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        fill.setFill()
        path.fill()
    }
}

/// Keycap + verb hint pair shown in the panel footer.
private final class FooterHintItem: NSStackView {
    private let keycap: KeycapBadgeView
    private let verbLabel = NSTextField(labelWithString: "")

    init(key: String, verb: String) {
        keycap = KeycapBadgeView(key)
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 4

        verbLabel.stringValue = verb
        verbLabel.font = .systemFont(ofSize: 10.5)
        verbLabel.textColor = .secondaryLabelColor

        addArrangedSubview(keycap)
        addArrangedSubview(verbLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(key: String, verb: String) {
        keycap.text = key
        verbLabel.stringValue = verb
    }
}

/// Subtle pill grip indicating the bottom strip can be dragged to resize the panel height.
private final class ResizeGripView: NSView {
    var isHovered = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
            }
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 28, height: 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let alpha: CGFloat = isHovered ? 0.42 : (isDark ? 0.24 : 0.20)
        let base: NSColor = isDark ? .white : .black
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        base.withAlphaComponent(alpha).setFill()
        path.fill()
    }
}

/// Bottom strip of the list card. Dragging it sets the list height.
private final class ResizeHandle: NSView {
    /// Called with the mouse position in screen coordinates while dragging.
    var onDrag: ((NSPoint) -> Void)?
    var onDragEnd: (() -> Void)?
    let gripView = ResizeGripView()

    /// Hint labels inside the strip must not take the drag.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        // The app is never active, so the area must track in inactive windows too.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.frameResize(position: .bottom, directions: .all).set()
    }

    override func mouseEntered(with event: NSEvent) {
        gripView.isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        gripView.isHovered = false
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        onDrag?(NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnd?()
    }
}

/// Header icon button with subtle hover fill in non-activating panels.
private final class HeaderIconButton: NSButton {
    var baseTintColor: NSColor = .secondaryLabelColor {
        didSet { updateAppearance() }
    }
    var hoverTintColor: NSColor = .labelColor {
        didSet { updateAppearance() }
    }
    private var isHovered = false {
        didSet { updateAppearance() }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        refusesFirstResponder = true
        wantsLayer = true
        layer?.cornerRadius = 6
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func resetHover() {
        isHovered = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        contentTintColor = isHovered ? hoverTintColor : baseTintColor
        layer?.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.07).cgColor : nil
    }
}

/// Compact icon button inside a list row for opening a link or revealing a local path.
private final class RowActionButton: NSButton {
    var onAction: (() -> Void)?
    var isEmphasized = false {
        didSet { updateAppearance() }
    }
    private var isHovered = false {
        didSet { updateAppearance() }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        refusesFirstResponder = true
        wantsLayer = true
        layer?.cornerRadius = 4
        target = self
        action = #selector(clicked)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func resetHover() {
        isHovered = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        // The panel is non-activating, so hover tracking must stay active in inactive windows.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    @objc private func clicked() {
        onAction?()
    }

    private func updateAppearance() {
        if isEmphasized {
            contentTintColor = isHovered
                ? .alternateSelectedControlTextColor
                : NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.8)
            layer?.backgroundColor = isHovered ? NSColor.white.withAlphaComponent(0.18).cgColor : nil
        } else {
            contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
            layer?.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : nil
        }
    }
}

private enum RowOpenAction {
    case finder(ResolvedLocalPath)
    case webLink(URL)

    var toolTip: String {
        switch self {
        case .finder(let path): "\(path.actionTitle)（⌘↩）"
        case .webLink: "在浏览器中打开（⌘↩）"
        }
    }

    var shortHint: String {
        switch self {
        case .finder(let path): path.shortActionTitle
        case .webLink: "打开链接"
        }
    }
}

/// Keeps the selection in accent color although the search field, not the table, has focus.
private final class ClipRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}

private final class ClipCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ClipCell")
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static let emphasizedMatchFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    static let linkTitleFont = NSFont.systemFont(ofSize: 12)
    static let emphasizedLinkTitleMatchFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let subtitleFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    /// Non-vibrant dynamic colors keep unselected rows off Liquid Glass's vibrant compositor,
    /// matching how the dimmed link suffix renders across every row rather than only the selection.
    private static let subtitleColor = NSColor(name: nil) { appearance in
        let base: NSColor = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return base.withAlphaComponent(highContrast ? 0.68 : 0.50)
    }
    private static let emphasizedSubtitleColor = NSColor(name: nil) { _ in
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return NSColor.alternateSelectedControlTextColor.withAlphaComponent(highContrast ? 0.90 : 0.76)
    }
    /// Warm yellow highlighter on unselected rows; crisp translucent white + semibold on accent selection.
    static let matchColor = NSColor.systemYellow.withAlphaComponent(0.38)
    static let emphasizedMatchColor = NSColor.white.withAlphaComponent(0.26)
    /// Space between the cell edge and the label's drawn text, measured from the laid-out cell.
    static let textPadding: CGFloat = 4
    static let spacing: CGFloat = 8
    static let subtitleSpacing: CGFloat = 2
    static let accessoryFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    static let sourceIconSize = AppIconCache.size
    static let openButtonSize = CGSize(width: 22, height: 18)
    static let colorSwatchSize: CGFloat = 20
    /// Gap between the row edge and the thumbnail.
    static let imageInset: CGFloat = 4
    /// Height of a row whose thumbnail sits right of the text.
    static let imageRowHeight = imageInset + ThumbnailCache.size.height + imageInset
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    private static let actionSymbolConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
    private static let fallbackIcon: NSImage? = {
        NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
    }()
    private static let finderIcon: NSImage? = {
        NSImage(systemSymbolName: "folder", accessibilityDescription: "在访达中打开")?
            .withSymbolConfiguration(actionSymbolConfig)
    }()
    private static let linkIcon: NSImage? = {
        NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: "在浏览器中打开")?
            .withSymbolConfiguration(actionSymbolConfig)
    }()

    private let sourceIconView = NSImageView()
    private let linkTitleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let openButton = RowActionButton()
    private let metaRow: NSStackView
    private let accessoryLabel = NSTextField(labelWithString: "")
    private let colorSwatchView = ColorSwatchView()
    private let thumbnailView = BorderedImageView()
    private var isFallbackIcon = false

    init() {
        metaRow = NSStackView(views: [subtitleLabel, openButton])
        super.init(frame: .zero)
        identifier = Self.identifier
        sourceIconView.imageScaling = .scaleProportionallyDown
        sourceIconView.setContentHuggingPriority(.required, for: .horizontal)
        sourceIconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        accessoryLabel.font = Self.accessoryFont
        accessoryLabel.textColor = .secondaryLabelColor
        accessoryLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        accessoryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let label = NSTextField(labelWithString: "")
        label.font = Self.font
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        linkTitleLabel.font = Self.linkTitleFont
        linkTitleLabel.lineBreakMode = .byTruncatingTail
        linkTitleLabel.cell?.truncatesLastVisibleLine = true
        linkTitleLabel.maximumNumberOfLines = 1
        linkTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        linkTitleLabel.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        linkTitleLabel.isHidden = true

        subtitleLabel.font = Self.subtitleFont
        updateSubtitleColor()
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        subtitleLabel.isHidden = true

        openButton.setContentHuggingPriority(.required, for: .horizontal)
        openButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        openButton.isHidden = true

        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 4
        metaRow.setHuggingPriority(.defaultHigh, for: .horizontal)
        metaRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaRow.isHidden = true

        let textStack = NSStackView(views: [label, linkTitleLabel, metaRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = Self.subtitleSpacing
        textStack.setHuggingPriority(.defaultLow - 1, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The text column stretches, so the accessory sits at the trailing edge.
        textStack.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        colorSwatchView.cornerRadius = 5
        colorSwatchView.tileSize = 4
        colorSwatchView.isHidden = true

        thumbnailView.cornerRadius = 6
        thumbnailView.imageScaling = .scaleAxesIndependently

        // Hidden views are detached from the stack, so rows without a swatch or thumbnail end with the text.
        let stack = NSStackView(views: [sourceIconView, textStack, accessoryLabel, colorSwatchView, thumbnailView])
        stack.spacing = Self.spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        textField = label
        NSLayoutConstraint.activate([
            sourceIconView.widthAnchor.constraint(equalToConstant: Self.sourceIconSize.width),
            sourceIconView.heightAnchor.constraint(equalToConstant: Self.sourceIconSize.height),
            openButton.widthAnchor.constraint(equalToConstant: Self.openButtonSize.width),
            openButton.heightAnchor.constraint(equalToConstant: Self.openButtonSize.height),
            colorSwatchView.widthAnchor.constraint(equalToConstant: Self.colorSwatchSize),
            colorSwatchView.heightAnchor.constraint(equalToConstant: Self.colorSwatchSize),
            thumbnailView.widthAnchor.constraint(equalToConstant: ThumbnailCache.size.width),
            thumbnailView.heightAnchor.constraint(equalToConstant: ThumbnailCache.size.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.imageInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.imageInset),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// Width the accessory takes from the text, including the spacing before it.
    static func accessoryWidth(_ accessory: String) -> CGFloat {
        (accessory as NSString).size(withAttributes: [.font: accessoryFont]).width.rounded(.up) + spacing
    }

    static func attributedText(_ text: RowText, emphasized: Bool) -> NSAttributedString {
        let primary: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        let highlight = emphasized ? emphasizedMatchColor : matchColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString(string: text.string, attributes: [
            .font: font, .foregroundColor: primary, .paragraphStyle: paragraph,
        ])
        if let dimmedFrom = text.dimmedFrom {
            let secondary = emphasized ? primary.withAlphaComponent(0.7) : .secondaryLabelColor
            result.addAttribute(.foregroundColor, value: secondary, range: NSRange(location: dimmedFrom, length: result.length - dimmedFrom))
        }
        for match in text.matches {
            result.addAttribute(.backgroundColor, value: highlight, range: match)
            if emphasized {
                result.addAttribute(.font, value: emphasizedMatchFont, range: match)
            }
        }
        return result
    }

    static func attributedLinkTitle(_ text: RowText, emphasized: Bool) -> NSAttributedString {
        let color: NSColor = emphasized
            ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.78)
            : .secondaryLabelColor
        let highlight = emphasized ? emphasizedMatchColor : matchColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString(string: text.string, attributes: [
            .font: linkTitleFont, .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        for match in text.matches {
            result.addAttribute(.backgroundColor, value: highlight, range: match)
            if emphasized {
                result.addAttribute(.font, value: emphasizedLinkTitleMatchFont, range: match)
            }
        }
        return result
    }

    private var text = RowText(string: "")
    private var linkTitle: RowText?

    /// `linkTitle` sits below a link's URL; `subtitle` sits at the bottom (e.g. relative copy time).
    func configure(text: RowText, linkTitle: RowText?, subtitle: String?, sourceIcon: NSImage?,
                   color: HexColor?, thumbnail: NSImage?, accessory: String?,
                   openAction: RowOpenAction?, onOpen: (() -> Void)?) {
        self.text = text
        self.linkTitle = linkTitle
        let emphasized = backgroundStyle == .emphasized
        textField?.attributedStringValue = Self.attributedText(text, emphasized: emphasized)
        if let linkTitle {
            linkTitleLabel.attributedStringValue = Self.attributedLinkTitle(linkTitle, emphasized: emphasized)
            linkTitleLabel.isHidden = false
        } else {
            linkTitleLabel.attributedStringValue = NSAttributedString()
            linkTitleLabel.isHidden = true
        }
        if let sourceIcon {
            isFallbackIcon = false
            sourceIconView.image = sourceIcon
            sourceIconView.contentTintColor = nil
        } else {
            isFallbackIcon = true
            sourceIconView.image = Self.fallbackIcon
            updateSourceIconTint()
        }
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = subtitle == nil
        updateSubtitleColor()
        if let openAction {
            openButton.image = switch openAction {
            case .finder: Self.finderIcon
            case .webLink: Self.linkIcon
            }
            openButton.toolTip = openAction.toolTip
            openButton.onAction = onOpen
            openButton.isEmphasized = emphasized
            openButton.isHidden = false
        } else {
            openButton.image = nil
            openButton.toolTip = nil
            openButton.onAction = nil
            openButton.resetHover()
            openButton.isHidden = true
        }
        metaRow.isHidden = subtitle == nil && openAction == nil
        colorSwatchView.color = color
        colorSwatchView.isEmphasized = emphasized
        colorSwatchView.isHidden = color == nil
        thumbnailView.image = thumbnail
        thumbnailView.isEmphasized = emphasized
        thumbnailView.isHidden = thumbnail == nil
        accessoryLabel.stringValue = accessory ?? ""
        accessoryLabel.isHidden = accessory == nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        text = RowText(string: "")
        linkTitle = nil
        textField?.attributedStringValue = NSAttributedString()
        linkTitleLabel.attributedStringValue = NSAttributedString()
        linkTitleLabel.isHidden = true
        isFallbackIcon = false
        sourceIconView.image = nil
        sourceIconView.contentTintColor = nil
        subtitleLabel.stringValue = ""
        subtitleLabel.isHidden = true
        openButton.image = nil
        openButton.toolTip = nil
        openButton.onAction = nil
        openButton.isEmphasized = false
        openButton.resetHover()
        openButton.isHidden = true
        metaRow.isHidden = true
        colorSwatchView.color = nil
        colorSwatchView.isEmphasized = false
        colorSwatchView.isHidden = true
        thumbnailView.image = nil
        thumbnailView.isEmphasized = false
        thumbnailView.isHidden = true
        accessoryLabel.stringValue = ""
        accessoryLabel.isHidden = true
    }

    /// The attributed text, link title, subtitle, fallback icon, action button, swatch, and thumbnail border carry their own colors,
    /// and accessory sits inside a stack view where labels do not update automatically.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let emphasized = backgroundStyle == .emphasized
            updateSubtitleColor()
            updateSourceIconTint()
            openButton.isEmphasized = emphasized
            colorSwatchView.isEmphasized = emphasized
            thumbnailView.isEmphasized = emphasized
            accessoryLabel.cell?.backgroundStyle = backgroundStyle
            textField?.attributedStringValue = Self.attributedText(text, emphasized: emphasized)
            if let linkTitle {
                linkTitleLabel.attributedStringValue = Self.attributedLinkTitle(linkTitle, emphasized: emphasized)
            }
        }
    }

    private func updateSubtitleColor() {
        subtitleLabel.textColor = backgroundStyle == .emphasized ? Self.emphasizedSubtitleColor : Self.subtitleColor
    }

    private func updateSourceIconTint() {
        guard isFallbackIcon else { return }
        sourceIconView.contentTintColor = backgroundStyle == .emphasized ? Self.emphasizedSubtitleColor : Self.subtitleColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class PanelController: NSObject {
    private static let width: CGFloat = 400
    /// Transparent space around the glass cards. Liquid Glass draws its shadow beyond its own
    /// frame, and a window edge right at a card would cut that shadow off as a visible ring.
    private static let margin: CGFloat = 32
    private static let previewGap: CGFloat = 8
    private static let maxPreviewHeight: CGFloat = 420
    private static let historyRowHeight: CGFloat = 44
    private static let trashRowHeight: CGFloat = 32
    private static let defaultVisibleRows = 10
    private static let minVisibleRows = 3
    private static let listHeightKey = "PanelListHeight"
    private static let searchHeight: CGFloat = 44
    private static let footerHeight: CGFloat = 34
    private static let bannerStripHeight: CGFloat = 32
    private static let trashBarHeight: CGFloat = 32
    private static let emptyListHeight: CGFloat = 152
    /// Space the inset table style adds above and below the rows.
    private static let tableInsets: CGFloat = 20
    private static let pageSize = 50
    private static let maxCachedPages = 6

    private let store: ClipStore
    private let thumbnails: ThumbnailCache
    private let appIcons = AppIconCache()
    private let localPaths = LocalPathCache()
    private let onPaste: (ClipContent) -> Void
    private let onOpenSettings: () -> Void
    private let onEmptyTrash: () -> Void
    private let panel: ClipPanel
    private let listCard = NSGlassEffectView()
    private let previewCard = PreviewCard()
    private let searchIconView = NSImageView()
    private let searchField = NSTextField()
    private let clearSearchButton = HeaderIconButton()
    private let trashButton = HeaderIconButton()
    private let headerDivider = HairlineView()
    private let topStripsStack = NSStackView()
    private let trashBar = TintedStripView(tint: .controlAccentColor)
    private let trashEmptyButton = NSButton()
    private let tableView = NSTableView()
    private let emptyStateView = NSStackView()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyClearButton = NSButton()
    private let footerDivider = HairlineView()
    private let primaryHint = FooterHintItem(key: "↩", verb: "粘贴")
    private let openHint = FooterHintItem(key: "⌘↩", verb: "打开链接")
    private let deleteHint = FooterHintItem(key: "⌘⌫", verb: "删除")
    private let listToggleHint = FooterHintItem(key: "⌘T", verb: "回收站")
    private let resizeHandle = ResizeHandle()
    /// Missing permission notice under the search field, created the first time it is needed.
    private var banner: (view: NSView, label: NSTextField)?
    private var bannerAction: (() -> Void)?
    private var listTopConstraint: NSLayoutConstraint?

    private var list = ClipList.history
    private var query = ""
    private var rowCount = 0
    /// Rows are read from SQLite one page at a time; only a few pages stay in memory.
    private var pages: [Int: [Clip]] = [:]
    private var isReloading = false
    /// Height of the row area set by dragging the bottom strip; nil until the user drags it.
    /// The card shrinks below it when there are fewer rows.
    private var draggedListHeight: CGFloat?
    /// ⌘1–⌘9 hints show while ⌘ is held, but not while it is still held from the global shortcut.
    private var showsShortcutHints = false
    private var commandWasDown = false

    /// Card frames in screen coordinates. The window is sized around them.
    private var cardFrame = NSRect.zero
    private var previewFrame: NSRect?
    private var isPreviewSuppressedByScroll = false
    private var visibleFrame = NSRect.zero
    private var dragStartMouse: NSPoint?
    private var dragStartCardOrigin: NSPoint?
    private var lastClickedRow: Int?

    init(
        store: ClipStore,
        thumbnails: ThumbnailCache,
        onPaste: @escaping (ClipContent) -> Void,
        onOpenSettings: @escaping () -> Void,
        onEmptyTrash: @escaping () -> Void
    ) {
        self.store = store
        self.thumbnails = thumbnails
        self.onPaste = onPaste
        self.onOpenSettings = onOpenSettings
        self.onEmptyTrash = onEmptyTrash
        panel = ClipPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        let saved = UserDefaults.standard.double(forKey: Self.listHeightKey)
        draggedListHeight = saved > 0 ? saved : nil
        super.init()
        configurePanel()
        thumbnails.onLoad = { [weak self] link, title in self?.handleLinkMetadata(link, title: title) }
        localPaths.onResolve = { [weak self] clipID in self?.reloadRow(forClipID: clipID) }
    }

    var isVisible: Bool { panel.isVisible }

    func show() {
        logged("Purge trash") { try store.purgeExpiredTrash() }
        list = .history
        query = ""
        searchField.stringValue = ""
        clearSearchButton.isHidden = true
        clearSearchButton.resetHover()
        trashButton.resetHover()
        showsShortcutHints = false
        commandWasDown = NSEvent.modifierFlags.contains(.command)
        updateListAppearance()
        updateBanner()

        // The card's top-left corner goes to the mouse; reload() sizes it and keeps it on screen.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        visibleFrame = screen?.visibleFrame ?? NSRect(origin: .zero, size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        cardFrame = NSRect(x: mouse.x, y: mouse.y, width: Self.width, height: 0)
        reload()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    func hide() {
        panel.cancelDrag()
        lastClickedRow = nil
        clearSearchButton.resetHover()
        trashButton.resetHover()
        resizeHandle.gripView.isHovered = false
        panel.orderOut(nil)
        thumbnails.reset()
        store.clearThumbnails()
        appIcons.clear()
        localPaths.reset()
        // Drop cached rows and preview text; the next show reads fresh data anyway.
        rowCount = 0
        pages = [:]
        tableView.reloadData()
        previewFrame = nil
        isPreviewSuppressedByScroll = false
        previewCard.clear()
    }

    /// Refreshes the open history list when a background image write finishes.
    func reloadIfVisible() {
        guard panel.isVisible, list == .history else { return }
        let row = max(tableView.selectedRow, 0)
        reload(selecting: row)
    }

    // MARK: - Setup

    private func configurePanel() {
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // The glass draws its own shadow. A window shadow on top of it outlines the rectangular
        // window and is not recomputed when the panel resizes.
        panel.hasShadow = false
        panel.delegate = self
        panel.keyEquivalentHandler = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        panel.onModifiersChanged = { [weak self] flags in self?.modifiersChanged(flags) }
        panel.panelDragClickHandler = { [weak self] point in self?.panelDragClickHandler(at: point) }
        panel.multiClickHandler = { [weak self] point in self?.handleMultiClick(at: point) ?? false }
        panel.onDragBegin = { [weak self] mouse in self?.beginDraggingPanel(at: mouse) }
        panel.onDrag = { [weak self] mouse in self?.dragPanel(to: mouse) }
        panel.onDragEnd = { [weak self] in self?.endDraggingPanel() }

        let headerSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        searchIconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(headerSymbolConfig)
        searchIconView.contentTintColor = .secondaryLabelColor
        searchIconView.setContentHuggingPriority(.required, for: .horizontal)
        searchIconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 15.5)
        searchField.cell?.isScrollable = true
        searchField.cell?.wraps = false
        searchField.delegate = self

        let clearSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        clearSearchButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清除搜索")?
            .withSymbolConfiguration(clearSymbolConfig)
        clearSearchButton.baseTintColor = .tertiaryLabelColor
        clearSearchButton.hoverTintColor = .secondaryLabelColor
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearchClicked)
        clearSearchButton.toolTip = "清除搜索"
        clearSearchButton.setAccessibilityLabel("清除搜索")
        clearSearchButton.isHidden = true

        trashButton.target = self
        trashButton.action = #selector(toggleList)
        trashButton.toolTip = "回收站（⌘T）"
        trashButton.setAccessibilityLabel("切换回收站")

        let headerTrailing = NSStackView(views: [clearSearchButton, trashButton])
        headerTrailing.orientation = .horizontal
        headerTrailing.alignment = .centerY
        headerTrailing.spacing = 4
        headerTrailing.setHuggingPriority(.required, for: .horizontal)
        headerTrailing.setContentCompressionResistancePriority(.required, for: .horizontal)

        let trashBarLabel = NSTextField(labelWithString: "")
        let trashTitle = NSMutableAttributedString(
            string: "回收站",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        trashTitle.append(NSAttributedString(
            string: " · 30 天后自动清除",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        ))
        trashBarLabel.attributedStringValue = trashTitle
        trashBarLabel.lineBreakMode = .byTruncatingTail
        trashBarLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trashBarLabel.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        trashEmptyButton.title = "清空…"
        trashEmptyButton.bezelStyle = .push
        trashEmptyButton.controlSize = .small
        trashEmptyButton.refusesFirstResponder = true
        trashEmptyButton.target = self
        trashEmptyButton.action = #selector(emptyTrashClicked)
        trashEmptyButton.setAccessibilityLabel("清空回收站")
        trashEmptyButton.setContentHuggingPriority(.required, for: .horizontal)
        trashEmptyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let trashBarRow = NSStackView(views: [trashBarLabel, trashEmptyButton])
        trashBarRow.orientation = .horizontal
        trashBarRow.alignment = .centerY
        trashBarRow.spacing = 8
        trashBarRow.translatesAutoresizingMaskIntoConstraints = false
        trashBar.addSubview(trashBarRow)
        trashBar.isHidden = true
        NSLayoutConstraint.activate([
            trashBar.heightAnchor.constraint(equalToConstant: Self.trashBarHeight),
            trashBarRow.leadingAnchor.constraint(equalTo: trashBar.leadingAnchor, constant: 10),
            trashBarRow.trailingAnchor.constraint(equalTo: trashBar.trailingAnchor, constant: -8),
            trashBarRow.centerYAnchor.constraint(equalTo: trashBar.centerYAnchor),
        ])

        topStripsStack.orientation = .vertical
        topStripsStack.alignment = .leading
        topStripsStack.spacing = 6
        topStripsStack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 2, right: 10)
        topStripsStack.addArrangedSubview(trashBar)
        topStripsStack.isHidden = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("clip"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.rowHeight = Self.historyRowHeight
        tableView.backgroundColor = .clear
        tableView.refusesFirstResponder = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked)

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(listScrolled),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )

        emptyIconView.contentTintColor = .tertiaryLabelColor
        emptyIconView.imageScaling = .scaleProportionallyDown

        emptyTitleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        emptyTitleLabel.textColor = .labelColor
        emptyTitleLabel.alignment = .center
        emptyTitleLabel.lineBreakMode = .byTruncatingMiddle
        emptyTitleLabel.maximumNumberOfLines = 1

        emptySubtitleLabel.font = .systemFont(ofSize: 11.5)
        emptySubtitleLabel.textColor = .secondaryLabelColor
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.maximumNumberOfLines = 2
        emptySubtitleLabel.preferredMaxLayoutWidth = 280

        emptyClearButton.title = "清除搜索"
        emptyClearButton.bezelStyle = .push
        emptyClearButton.controlSize = .small
        emptyClearButton.refusesFirstResponder = true
        emptyClearButton.target = self
        emptyClearButton.action = #selector(clearSearchClicked)
        emptyClearButton.isHidden = true

        emptyStateView.orientation = .vertical
        emptyStateView.alignment = .centerX
        emptyStateView.spacing = 5
        emptyStateView.addArrangedSubview(emptyIconView)
        emptyStateView.addArrangedSubview(emptyTitleLabel)
        emptyStateView.addArrangedSubview(emptySubtitleLabel)
        emptyStateView.addArrangedSubview(emptyClearButton)
        emptyStateView.setCustomSpacing(7, after: emptyIconView)
        emptyStateView.setCustomSpacing(10, after: emptySubtitleLabel)
        emptyStateView.isHidden = true

        openHint.isHidden = true
        let leftHints = NSStackView(views: [primaryHint, openHint, deleteHint])
        leftHints.orientation = .horizontal
        leftHints.alignment = .centerY
        leftHints.spacing = 10
        leftHints.translatesAutoresizingMaskIntoConstraints = false
        listToggleHint.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.gripView.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.addSubview(leftHints)
        resizeHandle.addSubview(listToggleHint)
        resizeHandle.addSubview(resizeHandle.gripView)
        resizeHandle.toolTip = "拖动调整高度"
        resizeHandle.onDrag = { [weak self] mouse in self?.resizeList(bottom: mouse.y) }
        resizeHandle.onDragEnd = { [weak self] in self?.finishResizing() }

        let content = NSView()
        for view in [searchIconView, searchField, headerTrailing, headerDivider, topStripsStack, scrollView, emptyStateView, footerDivider, resizeHandle] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let listTop = scrollView.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.searchHeight + 0.5)
        listTopConstraint = listTop
        NSLayoutConstraint.activate([
            searchIconView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            searchIconView.centerYAnchor.constraint(equalTo: content.topAnchor, constant: Self.searchHeight / 2),
            searchIconView.widthAnchor.constraint(equalToConstant: 16),
            searchIconView.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchIconView.trailingAnchor, constant: 7),
            searchField.trailingAnchor.constraint(equalTo: headerTrailing.leadingAnchor, constant: -6),
            searchField.centerYAnchor.constraint(equalTo: searchIconView.centerYAnchor),

            clearSearchButton.widthAnchor.constraint(equalToConstant: 22),
            clearSearchButton.heightAnchor.constraint(equalToConstant: 22),
            trashButton.widthAnchor.constraint(equalToConstant: 24),
            trashButton.heightAnchor.constraint(equalToConstant: 24),
            headerTrailing.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            headerTrailing.centerYAnchor.constraint(equalTo: searchIconView.centerYAnchor),

            headerDivider.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.searchHeight),
            headerDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            topStripsStack.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            topStripsStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topStripsStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            trashBar.widthAnchor.constraint(equalToConstant: Self.width - 20),

            listTop,
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),

            emptyIconView.widthAnchor.constraint(equalToConstant: 26),
            emptyIconView.heightAnchor.constraint(equalToConstant: 26),
            emptyTitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 48),
            emptyStateView.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            leftHints.leadingAnchor.constraint(equalTo: resizeHandle.leadingAnchor, constant: 14),
            leftHints.topAnchor.constraint(equalTo: resizeHandle.topAnchor, constant: 6),
            listToggleHint.leadingAnchor.constraint(greaterThanOrEqualTo: leftHints.trailingAnchor, constant: 8),
            listToggleHint.trailingAnchor.constraint(equalTo: resizeHandle.trailingAnchor, constant: -14),
            listToggleHint.centerYAnchor.constraint(equalTo: leftHints.centerYAnchor),
            resizeHandle.gripView.centerXAnchor.constraint(equalTo: resizeHandle.centerXAnchor),
            resizeHandle.gripView.bottomAnchor.constraint(equalTo: resizeHandle.bottomAnchor, constant: -4),

            resizeHandle.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            resizeHandle.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            resizeHandle.heightAnchor.constraint(equalToConstant: Self.footerHeight),
        ])

        listCard.cornerRadius = 16
        listCard.contentView = content

        previewCard.isHidden = true
        previewCard.onMouseUp = { [weak self] in self?.focusSearchField() }
        previewCard.onOpenPath = { [weak self] in _ = self?.openSelected() }

        let container = MarginView()
        container.onMouseDown = { [weak self] in self?.hide() }
        container.addSubview(listCard)
        container.addSubview(previewCard)
        panel.contentView = container
    }

    // MARK: - Layout

    /// Sizes the window around the cards and places them inside it.
    private func layoutWindow() {
        let cards = previewFrame.map(cardFrame.union) ?? cardFrame
        let frame = cards.insetBy(dx: -Self.margin, dy: -Self.margin)
        let listFrame = cardFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let nextPreviewFrame = previewFrame?.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let sizeChanged = panel.frame.size != frame.size
        let subviewsChanged = listCard.frame != listFrame
            || previewCard.isHidden != (previewFrame == nil)
            || (nextPreviewFrame != nil && previewCard.frame != nextPreviewFrame)
        if sizeChanged {
            panel.setFrame(frame, display: panel.isVisible)
        } else if panel.frame.origin != frame.origin {
            panel.setFrameOrigin(frame.origin)
        }
        if subviewsChanged {
            listCard.frame = listFrame
            if let nextPreviewFrame {
                previewCard.frame = nextPreviewFrame
            }
            previewCard.isHidden = previewFrame == nil
            panel.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Shows the preview card beside the row for an image, hex color, local path, or truncated text.
    private func updatePreview() {
        isPreviewSuppressedByScroll = false
        let row = tableView.selectedRow
        let selectedClip = clip(at: row)
        updateHintLabel(for: selectedClip)
        guard let clip = selectedClip else { hidePreview(); return }
        let height: CGFloat
        if clip.image != nil {
            guard let loaded = logged("Load image preview", { try store.imagePreview(of: clip.id) }),
                  let image = loaded
            else { hidePreview(); return }
            height = previewCard.showImage(image.image, size: image.size, byteCount: image.byteCount,
                                           usedAt: image.usedAt, sourceApp: clip.sourceApp,
                                           maxHeight: Self.maxPreviewHeight)
        } else if let color = hexColor(for: clip) {
            height = previewCard.showColor(color, rawText: clip.preview, usedAt: clip.usedAt,
                                           sourceApp: clip.sourceApp)
        } else if let path = resolvedPath(for: clip) {
            let icon = LocalPathCache.icon(for: path, size: PreviewCard.pathIconSize)
            height = previewCard.showPath(path, icon: icon, usedAt: clip.usedAt,
                                          sourceApp: clip.sourceApp, matching: query)
        } else {
            guard isTruncated(clip, row: row),
                  let loaded = logged("Load preview", { try store.excerpt(of: clip.id, limit: PreviewCard.characterLimit) }),
                  let excerpt = loaded
            else { hidePreview(); return }
            height = previewCard.show(excerpt.text, length: excerpt.length, usedAt: excerpt.usedAt,
                                      sourceApp: clip.sourceApp, matching: query,
                                      maxHeight: Self.maxPreviewHeight)
        }
        let frame = previewFrame(forRow: row, height: height)
        if frame == nil {
            isPreviewSuppressedByScroll = true
            previewCard.clear()
        }
        previewFrame = frame
        layoutWindow()
    }

    private func hidePreview() {
        guard previewFrame != nil else { return }
        previewFrame = nil
        previewCard.clear()
        layoutWindow()
    }

    /// Frame of the preview card beside the row, or nil if the row is scrolled out of view.
    private func previewFrame(forRow row: Int, height: CGFloat) -> NSRect? {
        guard row >= 0, row < rowCount else { return nil }
        let rowRect = tableView.rect(ofRow: row)
        let visibleRowsRect = tableView.visibleRect
        guard visibleRowsRect.intersects(rowRect) else { return nil }
        let rowInCard = tableView.convert(rowRect, to: listCard)
        let rowOnScreen = rowInCard.offsetBy(dx: cardFrame.minX, dy: cardFrame.minY)
        let scrollInCard = tableView.convert(visibleRowsRect, to: listCard)
        let scrollOnScreen = scrollInCard.offsetBy(dx: cardFrame.minX, dy: cardFrame.minY)
        let anchorTop = min(max(rowOnScreen.maxY, scrollOnScreen.minY), scrollOnScreen.maxY)
        // Right of the list, or left when the screen has no room on the right.
        var frame = NSRect(x: cardFrame.maxX + Self.previewGap, y: anchorTop - height,
                           width: PreviewCard.width, height: height)
        if frame.maxX > visibleFrame.maxX {
            frame.origin.x = cardFrame.minX - Self.previewGap - frame.width
        }
        frame.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height)
        return frame
    }

    /// Keeps the card beside its row when the list scrolls under it.
    @objc private func listScrolled() {
        guard !isReloading else { return }
        let row = tableView.selectedRow
        if isPreviewSuppressedByScroll {
            guard row >= 0, tableView.visibleRect.intersects(tableView.rect(ofRow: row)) else { return }
            updatePreview()
            return
        }
        guard let shown = previewFrame else { return }
        guard let moved = previewFrame(forRow: row, height: shown.height) else {
            isPreviewSuppressedByScroll = true
            hidePreview()
            return
        }
        guard moved != shown else { return }
        previewFrame = moved
        layoutWindow()
    }

    private func isTruncated(_ clip: Clip, row: Int) -> Bool {
        display(clip, row: row).isTruncated
    }

    /// The row's text, and whether it leaves out part of the clip.
    private func display(_ clip: Clip, row: Int) -> (text: RowText, isTruncated: Bool) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (clip.link == nil ? RowText(string: clip.preview) : .link(clip.preview)).highlighting(term)
        let width = textWidth(for: clip, row: row)
        let attributed = ClipCellView.attributedText(text, emphasized: false)
        // When the first match is cut off or not in the preview at all, show the text around it.
        if let excerpt = clip.matchExcerpt {
            let matchFits = text.matches.first.map {
                attributed.attributedSubstring(from: NSRange(location: 0, length: NSMaxRange($0))).size().width <= width
            } ?? false
            if !matchFits {
                let excerptText = RowText(string: excerpt).highlighting(term)
                let excerptFits = ClipCellView.attributedText(excerptText, emphasized: false).size().width <= width
                return (excerptText, clip.isAbridged || !excerptFits)
            }
        }
        return (text, clip.isAbridged || attributed.size().width > width)
    }

    private func hexColor(for clip: Clip) -> HexColor? {
        guard clip.image == nil, !clip.isAbridged else { return nil }
        return HexColor(parsing: clip.preview)
    }

    private func resolvedPath(for clip: Clip) -> ResolvedLocalPath? {
        guard clip.image == nil, clip.link == nil else { return nil }
        return localPaths.resolvedPath(for: clip.id) {
            guard LocalPath.hasPathPrefix(clip.preview) else { return nil }
            if !clip.isAbridged {
                return clip.preview
            }
            guard let loaded = logged("Load path text", { try store.excerpt(of: clip.id, limit: LocalPath.maxLength + 1) }),
                  let excerpt = loaded,
                  excerpt.length <= LocalPath.maxLength
            else { return nil }
            return excerpt.text
        }
    }

    private func openAction(for clip: Clip) -> RowOpenAction? {
        if let link = clip.link {
            return .webLink(link)
        }
        if let path = resolvedPath(for: clip) {
            return .finder(path)
        }
        return nil
    }

    /// Width the row's text label gets.
    private func textWidth(for clip: Clip, row: Int) -> CGFloat {
        var width = tableView.frameOfCell(atColumn: 0, row: row).width - ClipCellView.textPadding
        width -= ClipCellView.sourceIconSize.width + ClipCellView.spacing
        if hexColor(for: clip) != nil {
            width -= ClipCellView.colorSwatchSize + ClipCellView.spacing
        }
        if clip.image != nil || (clip.link.map(thumbnails.hasImage(for:)) ?? false) {
            width -= ThumbnailCache.size.width + ClipCellView.spacing
        }
        if let accessory = accessory(for: row) {
            width -= ClipCellView.accessoryWidth(accessory)
        }
        return max(0, width)
    }

    /// Trailing text of a row. History: the ⌘1–⌘9 hint while ⌘ is held; the hints mirror
    /// ⌘1–⌘9, which only work in the history. Trash: days until the clip is deleted for good.
    private func accessory(for row: Int) -> String? {
        switch list {
        case .history:
            return showsShortcutHints && row < 9 ? "⌘\(row + 1)" : nil
        case .trash:
            guard let deletedAt = clip(at: row)?.deletedAt else { return nil }
            return "\(ClipStore.trashDaysLeft(deletedAt: deletedAt)) 天后删除"
        }
    }

    private func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let commandDown = flags.contains(.command)
        let shows = commandDown && (showsShortcutHints || !commandWasDown)
        commandWasDown = commandDown
        guard shows != showsShortcutHints else { return }
        showsShortcutHints = shows
        guard list == .history else { return }
        let visible = tableView.rows(in: tableView.visibleRect)
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.lowerBound..<visible.upperBound), columnIndexes: IndexSet(integer: 0))
        let selected = tableView.selectedRow
        if selected >= 0, selected < 9, let clip = clip(at: selected),
           clip.image == nil, hexColor(for: clip) == nil, resolvedPath(for: clip) == nil {
            let shouldShow = isTruncated(clip, row: selected)
            if shouldShow != (previewFrame != nil || isPreviewSuppressedByScroll) {
                shouldShow ? updatePreview() : hidePreview()
            }
        }
    }

    /// Returns focus to the search field without selecting its text, so typing continues.
    private func focusSearchField() {
        panel.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectedRange = NSRange(location: (searchField.stringValue as NSString).length, length: 0)
    }

    // MARK: - Data

    private func reload(selecting row: Int = 0) {
        isReloading = true
        lastClickedRow = nil
        pages = [:]
        isPreviewSuppressedByScroll = false
        rowCount = logged("Count clips") { try store.count(in: list, matching: query) } ?? 0
        tableView.reloadData()
        if rowCount > 0 {
            select(min(row, rowCount - 1))
        }
        isReloading = false

        clearSearchButton.isHidden = query.isEmpty
        if list == .trash {
            let totalTrashCount = query.isEmpty
                ? rowCount
                : (logged("Count trash") { try store.count(in: .trash, matching: "") } ?? rowCount)
            trashEmptyButton.isEnabled = totalTrashCount > 0
        }
        updateEmptyState()
        updateCardFrame()
        updatePreview()
    }

    private func updateEmptyState() {
        emptyStateView.isHidden = rowCount > 0
        guard rowCount == 0 else { return }
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 22, weight: .light)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            emptyIconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            emptyTitleLabel.stringValue = "没有匹配“\(trimmed)”的记录"
            emptySubtitleLabel.stringValue = list == .history
                ? "换个关键词试试，或清除搜索返回全部历史"
                : "换个关键词试试，或清除搜索查看回收站"
            emptyClearButton.isHidden = false
        } else if list == .history {
            emptyIconView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            emptyTitleLabel.stringValue = "暂无剪贴板记录"
            emptySubtitleLabel.stringValue = "复制文本或图片后会自动出现在这里"
            emptyClearButton.isHidden = true
        } else {
            emptyIconView.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            emptyTitleLabel.stringValue = "回收站为空"
            emptySubtitleLabel.stringValue = "删除的记录会保留 30 天，到期后自动清除"
            emptyClearButton.isHidden = true
        }
    }

    /// Card height outside the row area.
    private var chromeHeight: CGFloat {
        Self.searchHeight + 0.5 + topStripsHeight + Self.footerHeight
    }

    private var isBannerVisible: Bool { banner?.view.isHidden == false }

    private var isTrashBarVisible: Bool { !trashBar.isHidden }

    private var topStripsHeight: CGFloat {
        let count = (isBannerVisible ? 1 : 0) + (isTrashBarVisible ? 1 : 0)
        guard count > 0 else { return 0 }
        let itemsHeight = (isBannerVisible ? Self.bannerStripHeight : 0) + (isTrashBarVisible ? Self.trashBarHeight : 0)
        return 8 + itemsHeight + CGFloat(count - 1) * 6 + 2
    }

    private func updateTopStripsLayout() {
        let hasStrip = isBannerVisible || isTrashBarVisible
        topStripsStack.isHidden = !hasStrip
        listTopConstraint?.constant = Self.searchHeight + 0.5 + topStripsHeight
    }

    private var baseRowHeight: CGFloat {
        list == .history ? Self.historyRowHeight : Self.trashRowHeight
    }

    /// Height of a row: rows with a thumbnail or a titled link in history use the taller height.
    private func rowHeight(at row: Int) -> CGFloat {
        guard let clip = clip(at: row) else { return baseRowHeight }
        if clip.image != nil { return ClipCellView.imageRowHeight }
        guard let link = clip.link else { return baseRowHeight }
        if thumbnails.hasImage(for: link) { return ClipCellView.imageRowHeight }
        if clip.linkTitle != nil {
            return list == .history ? ClipCellView.imageRowHeight : Self.historyRowHeight
        }
        return baseRowHeight
    }

    /// Height of a full compact list, the panel's default size. Thumbnail rows make it show fewer rows.
    private var defaultListHeight: CGFloat {
        CGFloat(Self.defaultVisibleRows) * (baseRowHeight + tableView.intercellSpacing.height) + Self.tableInsets
    }

    private func listHeight(rows: Int, upTo limit: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        var height = Self.tableInsets
        for row in 0..<rows {
            height += rowHeight(at: row) + tableView.intercellSpacing.height
            if height >= limit { break }
        }
        return height
    }

    /// Fits the card to the rows, up to the dragged height, keeping its top edge in place
    /// and the whole card on screen.
    private func updateCardFrame() {
        let maxHeight = draggedListHeight ?? defaultListHeight
        let contentHeight = rowCount == 0
            ? Self.emptyListHeight
            : min(listHeight(rows: rowCount, upTo: maxHeight), maxHeight)
        let height = min(chromeHeight + contentHeight, visibleFrame.height)
        var card = NSRect(x: cardFrame.minX, y: cardFrame.maxY - height, width: Self.width, height: height)
        card.origin.x = min(max(card.minX, visibleFrame.minX), visibleFrame.maxX - card.width)
        card.origin.y = min(max(card.minY, visibleFrame.minY), visibleFrame.maxY - card.height)
        cardFrame = card
        layoutWindow()
    }

    /// Moves the card's bottom edge to the mouse while dragging the bottom strip.
    private func resizeList(bottom: CGFloat) {
        let top = cardFrame.maxY
        let height = min(max(top - bottom, chromeHeight + listHeight(rows: Self.minVisibleRows)), top - visibleFrame.minY)
        draggedListHeight = height - chromeHeight
        cardFrame = NSRect(x: cardFrame.minX, y: top - height, width: Self.width, height: height)
        layoutWindow()
    }

    /// Saves the dragged height and shrinks the card back when it is taller than its rows.
    private func finishResizing() {
        guard let draggedListHeight else { return }
        UserDefaults.standard.set(Double(draggedListHeight), forKey: Self.listHeightKey)
        updateCardFrame()
        updatePreview()
    }

    private func panelDragClickHandler(at windowPoint: NSPoint) -> (() -> Void)? {
        guard let hit = draggableHitView(at: windowPoint) else { return nil }
        if hit.isDescendant(of: tableView) {
            let row = tableView.row(at: tableView.convert(windowPoint, from: nil))
            return { [weak self] in self?.handleRowSingleClick(row) }
        }
        if hit.isDescendant(of: searchField)
            || (searchField.currentEditor().map { hit.isDescendant(of: $0) } ?? false) {
            return { [weak self] in self?.focusSearchField() }
        }
        return {}
    }

    private func handleMultiClick(at windowPoint: NSPoint) -> Bool {
        guard let hit = draggableHitView(at: windowPoint), hit.isDescendant(of: tableView) else {
            return false
        }
        let row = tableView.row(at: tableView.convert(windowPoint, from: nil))
        handleRowDoubleClick(row)
        return true
    }

    private func draggableHitView(at windowPoint: NSPoint) -> NSView? {
        guard let container = panel.contentView else { return nil }
        let pointInContainer = container.convert(windowPoint, from: nil)
        guard let hit = listCard.hitTest(pointInContainer) else { return nil }
        if hit.isDescendant(of: resizeHandle) { return nil }
        if !searchField.stringValue.isEmpty,
           hit.isDescendant(of: searchField)
            || (searchField.currentEditor().map { hit.isDescendant(of: $0) } ?? false) {
            return nil
        }
        var view: NSView? = hit
        while let current = view {
            if current is NSButton || current is NSScroller {
                return nil
            }
            if current === listCard { break }
            view = current.superview
        }
        return hit
    }

    private func handleRowSingleClick(_ row: Int) {
        guard row >= 0, row < rowCount else {
            lastClickedRow = nil
            return
        }
        lastClickedRow = row
        select(row)
    }

    private func handleRowDoubleClick(_ row: Int) {
        guard row >= 0, row < rowCount else { return }
        if lastClickedRow == row {
            lastClickedRow = nil
            activate(row)
        } else {
            lastClickedRow = row
            select(row)
        }
    }

    private func beginDraggingPanel(at mouse: NSPoint) {
        dragStartMouse = mouse
        dragStartCardOrigin = cardFrame.origin
    }

    private func dragPanel(to mouse: NSPoint) {
        guard let startMouse = dragStartMouse, let startOrigin = dragStartCardOrigin else { return }
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            visibleFrame = screen.visibleFrame
        }
        var card = NSRect(
            x: startOrigin.x + (mouse.x - startMouse.x),
            y: startOrigin.y + (mouse.y - startMouse.y),
            width: cardFrame.width,
            height: cardFrame.height
        )
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - card.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - card.height)
        card.origin.x = min(max(card.minX, visibleFrame.minX), maxX)
        card.origin.y = min(max(card.minY, visibleFrame.minY), maxY)
        guard card != cardFrame else { return }
        cardFrame = card
        if let shown = previewFrame {
            previewFrame = previewFrame(forRow: tableView.selectedRow, height: shown.height)
        }
        layoutWindow()
    }

    private func endDraggingPanel() {
        dragStartMouse = nil
        dragStartCardOrigin = nil
        if cardFrame.height > visibleFrame.height {
            updateCardFrame()
            updatePreview()
        }
    }

    private func clip(at row: Int) -> Clip? {
        guard row >= 0, row < rowCount else { return nil }
        let page = row / Self.pageSize
        let clips: [Clip]
        if let cached = pages[page] {
            clips = cached
        } else {
            let offset = page * Self.pageSize
            clips = logged("Load clips") {
                try store.clips(in: list, matching: query, offset: offset, limit: Self.pageSize)
            } ?? []
            if pages.count >= Self.maxCachedPages,
               let farthest = pages.keys.max(by: { abs($0 - page) < abs($1 - page) }) {
                pages[farthest] = nil
            }
            pages[page] = clips
        }
        let index = row % Self.pageSize
        return index < clips.count ? clips[index] : nil
    }

    private func handleLinkMetadata(_ link: URL, title: String?) {
        if let title, let cleaned = Link.cleanTitle(title), cleaned != link.absoluteString {
            logged("Save link title") { try store.updateLinkTitle(cleaned, for: link) }
            for (page, var clips) in pages {
                var changed = false
                for index in clips.indices where clips[index].link == link && clips[index].linkTitle == nil {
                    clips[index].linkTitle = cleaned
                    changed = true
                }
                if changed {
                    pages[page] = clips
                }
            }
        }
        reloadRows(showing: link)
    }

    private func reloadRows(showing link: URL) {
        guard panel.isVisible else { return }
        var rows = IndexSet()
        for (page, clips) in pages {
            let base = page * Self.pageSize
            for (offset, clip) in clips.enumerated() where clip.link == link {
                rows.insert(base + offset)
            }
        }
        guard !rows.isEmpty else { return }
        // The thumbnail makes the row taller, so its height and the card size change with it.
        tableView.noteHeightOfRows(withIndexesChanged: rows)
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        updateCardFrame()
        let selected = tableView.selectedRow
        if rows.contains(selected), let clip = clip(at: selected),
           clip.image == nil, hexColor(for: clip) == nil {
            let shouldShow = isTruncated(clip, row: selected)
            if shouldShow != (previewFrame != nil || isPreviewSuppressedByScroll) {
                shouldShow ? updatePreview() : hidePreview()
                return
            }
        }
        if let shown = previewFrame {
            previewFrame = previewFrame(forRow: selected, height: shown.height)
            if previewFrame == nil {
                isPreviewSuppressedByScroll = true
                previewCard.clear()
            }
            layoutWindow()
        }
    }

    private func reloadRow(forClipID clipID: Int64) {
        guard panel.isVisible else { return }
        var rows = IndexSet()
        for (page, clips) in pages {
            let base = page * Self.pageSize
            for (offset, clip) in clips.enumerated() where clip.id == clipID {
                rows.insert(base + offset)
            }
        }
        guard !rows.isEmpty else { return }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        if rows.contains(tableView.selectedRow) {
            updatePreview()
        }
    }

    private func updateListAppearance() {
        let inTrash = list == .trash
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        trashButton.image = NSImage(systemSymbolName: inTrash ? "trash.fill" : "trash", accessibilityDescription: "回收站")?
            .withSymbolConfiguration(symbolConfig)
        trashButton.baseTintColor = inTrash ? .controlAccentColor : .secondaryLabelColor
        trashButton.hoverTintColor = inTrash ? .controlAccentColor : .labelColor
        trashButton.toolTip = inTrash ? "返回历史（⌘T）" : "回收站（⌘T）"
        searchField.placeholderString = inTrash ? "搜索回收站" : "搜索"
        searchField.setAccessibilityLabel(inTrash ? "搜索回收站" : "搜索剪贴板历史")
        trashBar.isHidden = !inTrash
        updateTopStripsLayout()
        updateHintLabel(for: clip(at: tableView.selectedRow))
    }

    private func updateHintLabel(for selectedClip: Clip?) {
        let openActionTitle = selectedClip.flatMap(openAction(for:))?.shortHint
        switch list {
        case .history:
            primaryHint.update(key: "↩", verb: "粘贴")
            deleteHint.update(key: "⌘⌫", verb: "删除")
            listToggleHint.update(key: "⌘T", verb: "回收站")
        case .trash:
            primaryHint.update(key: "↩", verb: "恢复")
            deleteHint.update(key: "⌘⌫", verb: "永久删除")
            listToggleHint.update(key: "⌘T", verb: "返回历史")
        }
        if let openActionTitle {
            openHint.update(key: "⌘↩", verb: openActionTitle)
            openHint.isHidden = false
        } else {
            openHint.isHidden = true
        }
    }

    // MARK: - Actions

    /// Shows the most important missing permission, checked each time the panel opens.
    private func updateBanner() {
        let message: String?
        if PasteboardMonitor.isAccessDenied {
            message = "无法读取剪贴板，新复制的内容不会被记录"
            bannerAction = PasteboardMonitor.openPrivacySettings
        } else if !Paster.isTrusted {
            message = "未开启辅助功能权限，无法自动粘贴"
            bannerAction = Paster.openAccessibilitySettings
        } else {
            message = nil
            bannerAction = nil
        }
        if message != nil, banner == nil {
            banner = makeBanner()
        }
        banner?.label.stringValue = message ?? ""
        banner?.view.isHidden = message == nil
        updateTopStripsLayout()
    }

    private func makeBanner() -> (view: NSView, label: NSTextField)? {
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        let icon = NSImageView(
            image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(iconConfig) ?? NSImage()
        )
        icon.contentTintColor = .systemOrange
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The message stretches, so the button sits at the trailing edge.
        label.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        let button = NSButton(title: "打开设置", target: self, action: #selector(bannerButtonClicked))
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [icon, label, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false

        let strip = TintedStripView(tint: .systemOrange)
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(row)
        topStripsStack.insertArrangedSubview(strip, at: 0)
        NSLayoutConstraint.activate([
            strip.heightAnchor.constraint(equalToConstant: Self.bannerStripHeight),
            strip.widthAnchor.constraint(equalToConstant: Self.width - 20),
            row.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
        ])
        return (strip, label)
    }

    @objc private func bannerButtonClicked() {
        let action = bannerAction
        hide()
        action?()
    }

    @objc private func clearSearchClicked() {
        guard !searchField.stringValue.isEmpty || !query.isEmpty else { return }
        searchField.stringValue = ""
        query = ""
        reload()
        focusSearchField()
    }

    @objc private func emptyTrashClicked() {
        hide()
        onEmptyTrash()
    }
    private func select(_ row: Int) {
        guard rowCount > 0 else { return }
        let row = min(max(row, 0), rowCount - 1)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// History: paste the clip and move it to the top. Trash: restore it to the history.
    private func activate(_ row: Int) {
        guard let clip = clip(at: row) else { return }
        switch list {
        case .history:
            guard let loaded = logged("Load clip content", { try store.content(of: clip.id) }), let content = loaded else { return }
            logged("Move clip to top") { try store.moveToTop(clip.id) }
            hide()
            onPaste(content)
        case .trash:
            logged("Restore clip") { try store.restore(clip.id) }
            reload(selecting: row)
        }
    }

    /// History: move the clip to the trash. Trash: delete it permanently.
    private func deleteSelected() {
        let row = tableView.selectedRow
        guard let clip = clip(at: row) else { return }
        switch list {
        case .history: logged("Move clip to trash") { try store.moveToTrash(clip.id) }
        case .trash: logged("Delete clip") { try store.deletePermanently(clip.id) }
        }
        reload(selecting: row)
    }

    @objc private func toggleList() {
        list = list == .history ? .trash : .history
        updateListAppearance()
        reload()
    }

    @objc private func rowDoubleClicked() {
        activate(tableView.clickedRow)
    }

    private func open(_ action: RowOpenAction) {
        hide()
        switch action {
        case .finder(let path):
            LocalPathCache.open(path)
        case .webLink(let url):
            NSWorkspace.shared.open(url)
        }
    }

    private func openSelected() -> Bool {
        guard let clip = clip(at: tableView.selectedRow), let action = openAction(for: clip) else {
            return false
        }
        open(action)
        return true
    }

    private func openSettings() {
        hide()
        onOpenSettings()
    }

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.subtracting(.numericPad) == .command, event.keyCode == 36 || event.keyCode == 76 {
            return openSelected()
        }
        guard modifiers == .command else { return false }
        if event.keyCode == 51 { // Delete (backspace)
            deleteSelected()
            return true
        }
        switch event.charactersIgnoringModifiers {
        case ",", "，":
            openSettings()
        case "t":
            toggleList()
        case let key? where list == .history && key.count == 1 && ("1"..."9").contains(key):
            if let digit = Int(key) { activate(digit - 1) }
        // The app has no main menu, so standard editing shortcuts are routed by hand.
        case "x": NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
        case "c":
            if !previewCard.copySelection() {
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            }
        case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case "a": NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        case "z": NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        default:
            return false
        }
        return true
    }
}

// MARK: - NSWindowDelegate

extension PanelController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}

// MARK: - NSTextFieldDelegate

extension PanelController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        query = searchField.stringValue
        reload()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): select(tableView.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(tableView.selectedRow + 1)
        case #selector(NSResponder.insertNewline(_:)): activate(tableView.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): hide()
        case #selector(NSResponder.deleteBackward(_:)) where searchField.stringValue.isEmpty: deleteSelected()
        default: return false
        }
        return true
    }
}

// MARK: - NSTableViewDataSource, NSTableViewDelegate

extension PanelController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rowCount
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipRowView()
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rowHeight(at: row)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // reload() updates the preview itself once the new rows and frames are in place.
        if !isReloading {
            updatePreview()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ClipCellView.identifier, owner: nil) as? ClipCellView ?? ClipCellView()
        let clip = clip(at: row)
        let sourceIcon = clip?.sourceBundleID.flatMap(appIcons.icon(forBundleID:))
        let color = clip.flatMap(hexColor(for:))
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkTitle = clip?.linkTitle.map { RowText(string: $0).highlighting(term) }
        let thumbnail: NSImage? = clip.flatMap { clip in
            clip.image.map { store.thumbnail(digest: $0, size: ThumbnailCache.size) }
                ?? clip.link.flatMap { thumbnails.image(for: $0, needsTitle: clip.linkTitle == nil) }
        } ?? nil
        let action = list == .history ? clip.flatMap(openAction(for:)) : nil
        cell.configure(
            text: clip.map { display($0, row: row).text } ?? RowText(string: ""),
            linkTitle: linkTitle,
            subtitle: list == .history ? clip?.usedAt.formatted(.relative(presentation: .named)) : nil,
            sourceIcon: sourceIcon,
            color: color,
            thumbnail: thumbnail,
            accessory: accessory(for: row),
            openAction: action,
            onOpen: action.map { action in { [weak self] in self?.open(action) } }
        )
        return cell
    }
}
