import AppKit

/// Hairline divider using semantic separator color so it adapts to Light/Dark and Increased Contrast.
final class HairlineView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 0.5)
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Image view that draws a subtle inset outline above the image so bright/dark edges stay crisp on glass.
final class BorderedImageView: NSImageView {
    var cornerRadius: CGFloat = 6 {
        didSet {
            layer?.cornerRadius = cornerRadius
            needsDisplay = true
        }
    }
    var isEmphasized = false {
        didSet {
            if isEmphasized != oldValue {
                needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard image != nil else { return }
        let strokeRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let strokePath = NSBezierPath(
            roundedRect: strokeRect,
            xRadius: max(cornerRadius - 0.5, 0),
            yRadius: max(cornerRadius - 0.5, 0)
        )
        strokePath.lineWidth = 1
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let border: NSColor
        if isEmphasized {
            border = NSColor.white.withAlphaComponent(highContrast ? 0.55 : 0.36)
        } else {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isDark {
                border = NSColor.white.withAlphaComponent(highContrast ? 0.28 : 0.14)
            } else {
                border = NSColor.black.withAlphaComponent(highContrast ? 0.24 : 0.12)
            }
        }
        border.setStroke()
        strokePath.stroke()
    }
}

/// Subtle light/dark checkerboard drawn behind transparent images and translucent color swatches.
final class CheckerboardView: NSView {
    var tileSize: CGFloat = 6 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let primary = isDark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.03)
        let secondary = isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.09)
        primary.setFill()
        dirtyRect.fill()

        let step = max(tileSize, 2)
        let startCol = Int(floor(dirtyRect.minX / step))
        let endCol = Int(ceil(dirtyRect.maxX / step))
        let startRow = Int(floor(dirtyRect.minY / step))
        let endRow = Int(ceil(dirtyRect.maxY / step))
        secondary.setFill()
        for row in startRow..<endRow {
            for col in startCol..<endCol where (row + col).isMultiple(of: 2) {
                NSRect(x: CGFloat(col) * step, y: CGFloat(row) * step, width: step, height: step).fill()
            }
        }
    }
}

/// Rounded swatch showing a `HexColor`, with a checkerboard backing when translucent.
final class ColorSwatchView: NSView {
    var color: HexColor? {
        didSet { needsDisplay = true }
    }
    var cornerRadius: CGFloat = 5 {
        didSet { needsDisplay = true }
    }
    var tileSize: CGFloat = 4 {
        didSet { needsDisplay = true }
    }
    var isEmphasized = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if color.a < 255 {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let primary = isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.04)
            let secondary = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12)
            primary.setFill()
            bounds.fill()
            let step = max(tileSize, 2)
            let cols = Int(ceil(bounds.width / step))
            let rows = Int(ceil(bounds.height / step))
            secondary.setFill()
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    NSRect(x: CGFloat(col) * step, y: CGFloat(row) * step, width: step, height: step).fill()
                }
            }
        }
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha).setFill()
        bounds.fill()
        NSGraphicsContext.restoreGraphicsState()

        let strokeRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let strokePath = NSBezierPath(roundedRect: strokeRect,
                                      xRadius: max(cornerRadius - 0.5, 0),
                                      yRadius: max(cornerRadius - 0.5, 0))
        strokePath.lineWidth = 1
        let border = isEmphasized ? NSColor.white.withAlphaComponent(0.45) : NSColor.labelColor.withAlphaComponent(0.18)
        border.setStroke()
        strokePath.stroke()
    }
}

/// Text view that hands keyboard focus back once a click or drag selection ends,
/// so typing keeps going to the search field.
private final class PreviewTextView: NSTextView {
    var onMouseUp: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        // NSTextView tracks the drag inside mouseDown and returns on mouse up.
        super.mouseDown(with: event)
        onMouseUp?()
    }
}

/// Glass card that shows the full text, image, color swatch, or local path of the selected clip.
final class PreviewCard: NSGlassEffectView {
    static let width: CGFloat = 360
    static let characterLimit = 20_000
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
    private static let pathDetailFont = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    private static let textInset = NSSize(width: 12, height: 10)
    private static let proseLineSpacing: CGFloat = 3.5
    private static let codeLineSpacing: CGFloat = 2.5
    private static let footerHeight: CGFloat = 28
    private static let imageInset: CGFloat = 10
    private static let colorSwatchHeight: CGFloat = 108
    private static let colorCardHeight: CGFloat = 198
    static let pathIconSize = CGSize(width: 48, height: 48)
    private static let matchColor = NSColor.systemYellow.withAlphaComponent(0.38)

    private let textView = PreviewTextView()
    private let footerDivider = HairlineView()
    private let footerLeft = NSTextField(labelWithString: "")
    private let footerRight = NSTextField(labelWithString: "")
    private let imageBackdrop = CheckerboardView()
    private let imageView = BorderedImageView()
    private let imageWidthConstraint: NSLayoutConstraint
    private let imageHeightConstraint: NSLayoutConstraint
    private let colorContainer = NSView()
    private let colorSwatch = ColorSwatchView()
    private let colorHexLabel = NSTextField(labelWithString: "")
    private let colorRGBLabel = NSTextField(labelWithString: "")
    private let pathContainer = NSView()
    private let pathIconView = NSImageView()
    private let pathNameLabel = NSTextField(labelWithString: "")
    private let pathMetaLabel = NSTextField(labelWithString: "")
    private let pathDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let pathOpenButton = NSButton()
    private let textScroll = NSScrollView()

    var onMouseUp: (() -> Void)? {
        get { textView.onMouseUp }
        set { textView.onMouseUp = newValue }
    }
    var onOpenPath: (() -> Void)?

    init() {
        imageWidthConstraint = imageBackdrop.widthAnchor.constraint(equalToConstant: 0)
        imageHeightConstraint = imageBackdrop.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: .zero)
        cornerRadius = 16

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.textContainerInset = Self.textInset
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        textScroll.documentView = textView
        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay

        footerLeft.textColor = .secondaryLabelColor
        footerLeft.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footerLeft.lineBreakMode = .byTruncatingTail
        footerLeft.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerLeft.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        footerRight.textColor = .secondaryLabelColor
        footerRight.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        footerRight.alignment = .right
        footerRight.lineBreakMode = .byTruncatingTail
        footerRight.setContentCompressionResistancePriority(.required, for: .horizontal)
        footerRight.setContentHuggingPriority(.required, for: .horizontal)

        imageBackdrop.tileSize = 6
        imageBackdrop.wantsLayer = true
        imageBackdrop.layer?.cornerRadius = 8
        imageBackdrop.layer?.masksToBounds = true
        imageBackdrop.isHidden = true

        imageView.cornerRadius = 8
        imageView.imageScaling = .scaleAxesIndependently
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageBackdrop.addSubview(imageView)

        colorSwatch.cornerRadius = 8
        colorSwatch.tileSize = 8

        colorHexLabel.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        colorHexLabel.textColor = .labelColor
        colorHexLabel.lineBreakMode = .byTruncatingTail

        colorRGBLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        colorRGBLabel.textColor = .secondaryLabelColor
        colorRGBLabel.lineBreakMode = .byTruncatingTail

        let colorLabels = NSStackView(views: [colorHexLabel, colorRGBLabel])
        colorLabels.orientation = .vertical
        colorLabels.alignment = .leading
        colorLabels.spacing = 2

        colorContainer.isHidden = true
        for view in [colorSwatch, colorLabels] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            colorContainer.addSubview(view)
        }

        pathIconView.imageScaling = .scaleProportionallyDown
        pathIconView.setContentHuggingPriority(.required, for: .horizontal)
        pathIconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        pathNameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        pathNameLabel.textColor = .labelColor
        pathNameLabel.lineBreakMode = .byTruncatingMiddle
        pathNameLabel.maximumNumberOfLines = 1
        pathNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pathMetaLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        pathMetaLabel.textColor = .secondaryLabelColor
        pathMetaLabel.lineBreakMode = .byTruncatingTail
        pathMetaLabel.maximumNumberOfLines = 1
        pathMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pathTitleStack = NSStackView(views: [pathNameLabel, pathMetaLabel])
        pathTitleStack.orientation = .vertical
        pathTitleStack.alignment = .leading
        pathTitleStack.spacing = 3

        let pathHeader = NSStackView(views: [pathIconView, pathTitleStack])
        pathHeader.spacing = 12
        pathHeader.alignment = .centerY

        pathDetailLabel.font = Self.pathDetailFont
        pathDetailLabel.textColor = .secondaryLabelColor
        pathDetailLabel.maximumNumberOfLines = 4
        pathDetailLabel.lineBreakMode = .byTruncatingMiddle
        pathDetailLabel.cell?.truncatesLastVisibleLine = true
        pathDetailLabel.preferredMaxLayoutWidth = Self.width - 32

        pathOpenButton.bezelStyle = .push
        pathOpenButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        pathOpenButton.imagePosition = .imageLeading
        pathOpenButton.refusesFirstResponder = true
        pathOpenButton.target = self
        pathOpenButton.action = #selector(openPathClicked)

        let pathShortcutLabel = NSTextField(labelWithString: "⌘↩")
        pathShortcutLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        pathShortcutLabel.textColor = .tertiaryLabelColor

        let pathActionRow = NSStackView(views: [pathOpenButton, pathShortcutLabel])
        pathActionRow.spacing = 8
        pathActionRow.alignment = .centerY

        pathContainer.isHidden = true
        for view in [pathHeader, pathDetailLabel, pathActionRow] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pathContainer.addSubview(view)
        }

        let content = NSView()
        for view in [textScroll, imageBackdrop, colorContainer, pathContainer, footerDivider, footerLeft, footerRight] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            textScroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            textScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            textScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            textScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),

            imageBackdrop.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.imageInset),
            imageBackdrop.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            imageWidthConstraint,
            imageHeightConstraint,
            imageView.topAnchor.constraint(equalTo: imageBackdrop.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageBackdrop.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: imageBackdrop.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageBackdrop.trailingAnchor),

            colorContainer.topAnchor.constraint(equalTo: content.topAnchor),
            colorContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            colorContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            colorContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),
            colorSwatch.topAnchor.constraint(equalTo: colorContainer.topAnchor, constant: Self.imageInset),
            colorSwatch.leadingAnchor.constraint(equalTo: colorContainer.leadingAnchor, constant: Self.imageInset),
            colorSwatch.trailingAnchor.constraint(equalTo: colorContainer.trailingAnchor, constant: -Self.imageInset),
            colorSwatch.heightAnchor.constraint(equalToConstant: Self.colorSwatchHeight),
            colorLabels.topAnchor.constraint(equalTo: colorSwatch.bottomAnchor, constant: 10),
            colorLabels.leadingAnchor.constraint(equalTo: colorContainer.leadingAnchor, constant: 14),
            colorLabels.trailingAnchor.constraint(lessThanOrEqualTo: colorContainer.trailingAnchor, constant: -14),

            pathContainer.topAnchor.constraint(equalTo: content.topAnchor),
            pathContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pathContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            pathContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),
            pathIconView.widthAnchor.constraint(equalToConstant: Self.pathIconSize.width),
            pathIconView.heightAnchor.constraint(equalToConstant: Self.pathIconSize.height),
            pathHeader.topAnchor.constraint(equalTo: pathContainer.topAnchor, constant: 14),
            pathHeader.leadingAnchor.constraint(equalTo: pathContainer.leadingAnchor, constant: 16),
            pathHeader.trailingAnchor.constraint(equalTo: pathContainer.trailingAnchor, constant: -16),
            pathDetailLabel.topAnchor.constraint(equalTo: pathHeader.bottomAnchor, constant: 12),
            pathDetailLabel.leadingAnchor.constraint(equalTo: pathContainer.leadingAnchor, constant: 16),
            pathDetailLabel.trailingAnchor.constraint(equalTo: pathContainer.trailingAnchor, constant: -16),
            pathActionRow.topAnchor.constraint(equalTo: pathDetailLabel.bottomAnchor, constant: 12),
            pathActionRow.leadingAnchor.constraint(equalTo: pathContainer.leadingAnchor, constant: 16),
            pathActionRow.trailingAnchor.constraint(lessThanOrEqualTo: pathContainer.trailingAnchor, constant: -16),

            footerDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            footerLeft.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            footerLeft.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.footerHeight / 2),
            footerRight.leadingAnchor.constraint(greaterThanOrEqualTo: footerLeft.trailingAnchor, constant: 10),
            footerRight.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            footerRight.centerYAnchor.constraint(equalTo: footerLeft.centerYAnchor),
        ])
        contentView = content
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `text`, whose full length is `length` characters, and returns the card height
    /// that fits it, capped at `maxHeight`.
    func show(_ text: String, length: Int, usedAt: Date, sourceApp: String?,
              matching term: String, maxHeight: CGFloat) -> CGFloat {
        textScroll.isHidden = false
        imageBackdrop.isHidden = true
        imageView.image = nil
        colorContainer.isHidden = true
        colorSwatch.color = nil
        pathContainer.isHidden = true
        pathIconView.image = nil

        let isCode = ClipFormat.isCodeLike(text)
        let font = isCode ? Self.codeFont : Self.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isCode ? Self.codeLineSpacing : Self.proseLineSpacing
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ])
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var start = text.startIndex
            while let range = text.range(of: trimmed, options: .caseInsensitive, range: start..<text.endIndex) {
                attributed.addAttribute(.backgroundColor, value: Self.matchColor, range: NSRange(range, in: text))
                start = range.upperBound
            }
        }
        textView.textStorage?.setAttributedString(attributed)
        textView.scroll(.zero)
        let metric: String
        if length > Self.characterLimit {
            metric = "共 \(length.formatted()) 字（前 \(Self.characterLimit.formatted())）"
        } else {
            let lineCount = Self.lineCount(of: text)
            metric = lineCount > 1
                ? "\(lineCount.formatted()) 行 · \(length.formatted()) 字"
                : "\(length.formatted()) 字"
        }
        setFooter(sourceApp: sourceApp, usedAt: usedAt, metric: metric)

        let padding = textView.textContainer?.lineFragmentPadding ?? 0
        let textWidth = Self.width - 2 * (Self.textInset.width + padding)
        let textHeight = (text as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph]
        ).height
        return min(maxHeight, textHeight.rounded(.up) + 2 * Self.textInset.height + 4 + Self.footerHeight)
    }

    /// Shows the image over a fitted checkerboard backdrop, and returns the card height capped at `maxHeight`.
    func showImage(_ image: NSImage, size: CGSize, byteCount: Int, usedAt: Date,
                   sourceApp: String?, maxHeight: CGFloat) -> CGFloat {
        textScroll.isHidden = true
        colorContainer.isHidden = true
        colorSwatch.color = nil
        pathContainer.isHidden = true
        pathIconView.image = nil
        imageBackdrop.isHidden = false
        imageView.image = image

        let sizeText = "\(Int(size.width))×\(Int(size.height))"
        let bytes = byteCount.formatted(.byteCount(style: .file, allowedUnits: [.kb, .mb], spellsOutZero: false))
        setFooter(sourceApp: sourceApp, usedAt: usedAt, metric: "\(sizeText) · \(bytes)")

        let maxWidth = Self.width - 2 * Self.imageInset
        let maxImageHeight = maxHeight - Self.footerHeight - 2 * Self.imageInset
        let sourceWidth = max(size.width, 1)
        let sourceHeight = max(size.height, 1)
        let scale = min(1, maxWidth / sourceWidth, maxImageHeight / sourceHeight)
        let fittedWidth = max(1, (sourceWidth * scale).rounded())
        let fittedHeight = max(1, (sourceHeight * scale).rounded())
        imageWidthConstraint.constant = fittedWidth
        imageHeightConstraint.constant = fittedHeight
        return fittedHeight + 2 * Self.imageInset + Self.footerHeight
    }

    /// Shows a large color block and RGB readout for a hex color clip.
    func showColor(_ color: HexColor, rawText: String, usedAt: Date, sourceApp: String?) -> CGFloat {
        textScroll.isHidden = true
        imageBackdrop.isHidden = true
        imageView.image = nil
        pathContainer.isHidden = true
        pathIconView.image = nil
        colorContainer.isHidden = false
        colorSwatch.color = color
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        colorHexLabel.stringValue = trimmed
        let detail = color.canonicalHex.caseInsensitiveCompare(trimmed) == .orderedSame
            ? color.rgbDescription
            : "\(color.canonicalHex) · \(color.rgbDescription)"
        colorRGBLabel.stringValue = detail
        setFooter(sourceApp: sourceApp, usedAt: usedAt, metric: color.hasAlpha ? "HEX · RGBA" : "HEX · RGB")
        return Self.colorCardHeight
    }

    /// Shows the file or folder icon, metadata, full path, and Finder action button for a local path clip.
    func showPath(_ resolved: ResolvedLocalPath, icon: NSImage, usedAt: Date,
                  sourceApp: String?, matching term: String) -> CGFloat {
        textScroll.isHidden = true
        imageBackdrop.isHidden = true
        imageView.image = nil
        colorContainer.isHidden = true
        colorSwatch.color = nil
        pathContainer.isHidden = false

        pathIconView.image = icon
        pathNameLabel.stringValue = resolved.displayName

        var metaParts: [String] = []
        if let kind = resolved.kindDescription, !kind.isEmpty {
            metaParts.append(kind)
        }
        if let fileSize = resolved.fileSize {
            metaParts.append(fileSize.formatted(.byteCount(style: .file)))
        }
        pathMetaLabel.stringValue = metaParts.joined(separator: " · ")
        pathMetaLabel.isHidden = metaParts.isEmpty

        let pathText = resolved.fullPath
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.lineSpacing = 2
        let attributed = NSMutableAttributedString(string: pathText, attributes: [
            .font: Self.pathDetailFont,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ])
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var start = pathText.startIndex
            while let range = pathText.range(of: trimmed, options: .caseInsensitive, range: start..<pathText.endIndex) {
                attributed.addAttribute(.backgroundColor, value: Self.matchColor, range: NSRange(range, in: pathText))
                start = range.upperBound
            }
        }
        pathDetailLabel.attributedStringValue = attributed
        pathOpenButton.title = resolved.actionTitle
        pathOpenButton.toolTip = "\(resolved.actionTitle)（⌘↩）"
        setFooter(sourceApp: sourceApp, usedAt: usedAt, metric: nil)

        let maxDetailWidth = Self.width - 32
        let lineHeight = ceil(Self.pathDetailFont.ascender - Self.pathDetailFont.descender + Self.pathDetailFont.leading + paragraph.lineSpacing)
        let measuredDetailHeight = attributed.boundingRect(
            with: NSSize(width: maxDetailWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height.rounded(.up)
        let detailHeight = min(measuredDetailHeight, ceil(lineHeight * 4) + 2)
        let buttonHeight = max(pathOpenButton.fittingSize.height, 26)
        return 14 + Self.pathIconSize.height + 12 + detailHeight + 12 + buttonHeight + 10 + Self.footerHeight
    }

    /// Releases the shown content.
    func clear() {
        textView.textStorage?.setAttributedString(NSAttributedString())
        imageView.image = nil
        imageBackdrop.isHidden = true
        colorSwatch.color = nil
        colorContainer.isHidden = true
        pathIconView.image = nil
        pathDetailLabel.attributedStringValue = NSAttributedString()
        pathContainer.isHidden = true
    }

    @objc private func openPathClicked() {
        onOpenPath?()
    }

    /// Copies the selected preview text. Returns false when nothing is selected.
    func copySelection() -> Bool {
        guard !isHidden, !textScroll.isHidden, textView.selectedRange().length > 0 else { return false }
        textView.copy(nil)
        return true
    }

    private func setFooter(sourceApp: String?, usedAt: Date, metric: String?) {
        var leftParts: [String] = []
        if let sourceApp, !sourceApp.isEmpty {
            leftParts.append(sourceApp)
        }
        leftParts.append(usedAt.formatted(.relative(presentation: .named)))
        footerLeft.stringValue = leftParts.joined(separator: " · ")
        footerRight.stringValue = metric ?? ""
        footerRight.isHidden = metric == nil
    }

    private static func lineCount(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var lines = 1
        for byte in text.utf8 where byte == 0x0A {
            lines += 1
        }
        return lines
    }
}
