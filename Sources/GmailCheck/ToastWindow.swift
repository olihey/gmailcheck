import AppKit
import Foundation

/// A native macOS floating toast panel styled with vibrancy/glass material.
@MainActor
final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Interactive preview area (sender + subject + snippet) that opens the email in the browser on click.
@MainActor
final class ClickablePreviewArea: NSView {
    var onClick: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { updateHighlight() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.push()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.pop()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick?()
        }
    }

    private func updateHighlight() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            layer?.backgroundColor = isHovered
                ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
                : NSColor.clear.cgColor
        }
    }
}

/// Subtle native macOS hover button used in the toast and unread popover action bars.
@MainActor
final class ToastActionButton: NSButton {
    private let isDestructive: Bool
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { updateStyle() }
    }

    init(title: String, symbolName: String, isDestructive: Bool = false, target: AnyObject?, action: Selector?) {
        self.isDestructive = isDestructive
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 7
        self.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        self.imagePosition = .imageLeading
        self.imageHugsTitle = true
        self.setButtonType(.momentaryChange)

        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        self.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config)

        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 14, height: 26)
    }

    private func updateStyle() {
        let tint: NSColor = isDestructive
            ? (isHovered ? .systemRed : NSColor.systemRed.withAlphaComponent(0.85))
            : (isHovered ? .labelColor : .secondaryLabelColor)

        contentTintColor = tint
        attributedTitle = NSAttributedString(
            string: " " + title.trimmingCharacters(in: .whitespaces),
            attributes: [
                .font: font ?? NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: tint
            ]
        )

        if isHovered {
            layer?.backgroundColor = isDestructive
                ? NSColor.systemRed.withAlphaComponent(0.14).cgColor
                : NSColor.labelColor.withAlphaComponent(0.09).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

/// Manages a single email toast panel, hover pause, auto-dismiss, and action dispatch.
@MainActor
final class ToastController: NSObject {
    let email: EmailPreview
    let panel: ToastPanel

    private let onOpen: (EmailPreview) -> Void
    private let onAction: (EmailToastAction, EmailPreview) async throws -> Void
    private let onDismiss: (ToastController) -> Void
    private let onContextMenu: (() -> NSMenu)?

    private var actionButtons: [ToastActionButton] = []
    private var statusLabel: NSTextField?
    private var dismissTimer: Timer?
    private var isMouseInside = false
    private var isDismissing = false
    private let autoDismissDelay: TimeInterval = 15.0

    static let toastWidth: CGFloat = 376
    static let toastHeight: CGFloat = 138

    init(
        email: EmailPreview,
        onOpen: @escaping (EmailPreview) -> Void,
        onAction: @escaping (EmailToastAction, EmailPreview) async throws -> Void,
        onDismiss: @escaping (ToastController) -> Void,
        onContextMenu: (() -> NSMenu)? = nil
    ) {
        self.email = email
        self.onOpen = onOpen
        self.onAction = onAction
        self.onDismiss = onDismiss
        self.onContextMenu = onContextMenu

        let frame = NSRect(x: 0, y: 0, width: Self.toastWidth, height: Self.toastHeight)
        self.panel = ToastPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(width: Self.toastWidth, height: Self.toastHeight)
        panel.maxSize = NSSize(width: Self.toastWidth, height: Self.toastHeight)
        panel.contentView = buildContentView(frame: frame)
    }

    func startAutoDismissTimer() {
        dismissTimer?.invalidate()
        guard !isMouseInside else { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: autoDismissDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        guard !isDismissing else { return }
        isDismissing = true
        dismissTimer?.invalidate()
        dismissTimer = nil
        onDismiss(self)
    }

    private func buildContentView(frame: NSRect) -> NSView {
        let root = ToastContainerView(frame: frame)
        root.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            self.isMouseInside = hovering
            if hovering {
                self.dismissTimer?.invalidate()
                self.dismissTimer = nil
            } else if !self.isDismissing {
                self.startAutoDismissTimer()
            }
        }
        root.menuProvider = onContextMenu

        let visualEffect = NSVisualEffectView(frame: frame)
        visualEffect.autoresizingMask = [.width, .height]
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 16
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 0.75
        visualEffect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        root.addSubview(visualEffect)

        // Clickable upper preview section
        let previewArea = ClickablePreviewArea()
        previewArea.translatesAutoresizingMaskIntoConstraints = false
        previewArea.onClick = { [weak self] in
            guard let self else { return }
            self.onOpen(self.email)
            self.dismiss()
        }
        visualEffect.addSubview(previewArea)

        // Mail icon badge
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "envelope.fill", accessibilityDescription: "Mail")?
            .withSymbolConfiguration(iconConfig)
        iconView.contentTintColor = .controlAccentColor

        let senderLabel = NSTextField(labelWithString: email.senderName)
        senderLabel.translatesAutoresizingMaskIntoConstraints = false
        senderLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        senderLabel.textColor = .labelColor
        senderLabel.usesSingleLineMode = true
        senderLabel.lineBreakMode = .byTruncatingTail
        senderLabel.cell?.truncatesLastVisibleLine = true
        senderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let timeLabel = NSTextField(labelWithString: Self.relativeTimeString(for: email.receivedAt))
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.usesSingleLineMode = true
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let subjectLabel = NSTextField(labelWithString: email.subject)
        subjectLabel.translatesAutoresizingMaskIntoConstraints = false
        subjectLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        subjectLabel.textColor = .labelColor
        subjectLabel.usesSingleLineMode = true
        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.maximumNumberOfLines = 1
        subjectLabel.cell?.truncatesLastVisibleLine = true
        subjectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let snippetText = email.snippet.isEmpty ? email.senderEmail : email.snippet
        let snippetLabel = NSTextField(wrappingLabelWithString: snippetText)
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false
        snippetLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        snippetLabel.textColor = .secondaryLabelColor
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 2
        snippetLabel.cell?.truncatesLastVisibleLine = true
        // 376 toast width - (6+6 preview inset) - (8+8 label inset) = 348
        snippetLabel.preferredMaxLayoutWidth = Self.toastWidth - 28
        snippetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.statusLabel = snippetLabel

        previewArea.addSubview(iconView)
        previewArea.addSubview(senderLabel)
        previewArea.addSubview(timeLabel)
        previewArea.addSubview(subjectLabel)
        previewArea.addSubview(snippetLabel)

        // Subtle separator line
        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator
        visualEffect.addSubview(divider)

        // Action bar
        let archiveBtn = ToastActionButton(
            title: "Archive",
            symbolName: "archivebox",
            target: self,
            action: #selector(handleArchive)
        )
        let readBtn = ToastActionButton(
            title: "Mark Read",
            symbolName: "envelope.open",
            target: self,
            action: #selector(handleMarkRead)
        )
        let deleteBtn = ToastActionButton(
            title: "Delete",
            symbolName: "trash",
            isDestructive: true,
            target: self,
            action: #selector(handleDelete)
        )
        let dismissBtn = ToastActionButton(
            title: "Dismiss",
            symbolName: "xmark",
            target: self,
            action: #selector(handleDismiss)
        )
        actionButtons = [archiveBtn, readBtn, deleteBtn, dismissBtn]

        let buttonStack = NSStackView(views: actionButtons)
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.distribution = .equalCentering
        buttonStack.spacing = 4
        visualEffect.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            previewArea.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 6),
            previewArea.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 6),
            previewArea.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -6),
            previewArea.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -4),

            iconView.topAnchor.constraint(equalTo: previewArea.topAnchor, constant: 7),
            iconView.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 8),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            senderLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            senderLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            senderLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),

            timeLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            timeLabel.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -8),

            subjectLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            subjectLabel.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 8),
            subjectLabel.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -8),

            snippetLabel.topAnchor.constraint(equalTo: subjectLabel.bottomAnchor, constant: 2),
            snippetLabel.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 8),
            snippetLabel.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -8),
            snippetLabel.bottomAnchor.constraint(lessThanOrEqualTo: previewArea.bottomAnchor, constant: -6),

            divider.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 12),
            divider.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -12),
            divider.bottomAnchor.constraint(equalTo: buttonStack.topAnchor, constant: -4),

            buttonStack.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 10),
            buttonStack.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -10),
            buttonStack.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -6),
            buttonStack.heightAnchor.constraint(equalToConstant: 28)
        ])

        return root
    }

    @objc private func handleArchive() {
        runAction(.archive)
    }

    @objc private func handleMarkRead() {
        runAction(.markAsRead)
    }

    @objc private func handleDelete() {
        runAction(.delete)
    }

    @objc private func handleDismiss() {
        dismiss()
    }

    private func runAction(_ action: EmailToastAction) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        actionButtons.forEach { $0.isEnabled = false }

        Task { @MainActor in
            do {
                try await onAction(action, email)
                dismiss()
            } catch {
                actionButtons.forEach { $0.isEnabled = true }
                statusLabel?.stringValue = error.localizedDescription
                statusLabel?.textColor = .systemRed
                startAutoDismissTimer()
            }
        }
    }

    static func relativeTimeString(for date: Date) -> String {
        let delta = max(0, Date().timeIntervalSince(date))
        if delta < 60 { return "now" }
        if delta < 3600 { return "\(Int(delta / 60))m ago" }
        if delta < 86400 { return "\(Int(delta / 3600))h ago" }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

@MainActor
private final class ToastContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var menuProvider: (() -> NSMenu)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }
}

/// Stacks and animates floating macOS toast notifications in the top-right corner of the active screen.
@MainActor
final class ToastManager {
    private var activeToasts: [ToastController] = []
    private let maxVisibleToasts = 4
    private let marginRight: CGFloat = 14
    private let marginTop: CGFloat = 12
    private let spacing: CGFloat = 10

    var onOpenEmail: ((EmailPreview) -> Void)?
    var onAction: ((EmailToastAction, EmailPreview) async throws -> Void)?
    var contextMenuProvider: (() -> NSMenu)?

    func show(email: EmailPreview) {
        // Avoid duplicate toasts for the same message ID.
        if activeToasts.contains(where: { $0.email.id == email.id }) {
            return
        }

        // Dismiss oldest toast if stack is full.
        if activeToasts.count >= maxVisibleToasts, let oldest = activeToasts.last {
            dismiss(oldest)
        }

        let controller = ToastController(
            email: email,
            onOpen: { [weak self] mail in
                self?.onOpenEmail?(mail)
            },
            onAction: { [weak self] action, mail in
                guard let self, let handler = self.onAction else { return }
                try await handler(action, mail)
            },
            onDismiss: { [weak self] toast in
                self?.dismiss(toast)
            },
            onContextMenu: contextMenuProvider
        )

        activeToasts.insert(controller, at: 0)

        let targetFrame = frameForToast(at: 0)
        var startFrame = targetFrame
        startFrame.origin.x += 40

        controller.panel.setFrame(startFrame, display: false)
        controller.panel.alphaValue = 0
        controller.panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            controller.panel.animator().setFrame(targetFrame, display: true)
            controller.panel.animator().alphaValue = 1
        }

        relayout(skipIndex: 0)
        controller.startAutoDismissTimer()
    }

    private func dismiss(_ controller: ToastController) {
        guard let index = activeToasts.firstIndex(where: { $0 === controller }) else { return }
        activeToasts.remove(at: index)

        var exitFrame = controller.panel.frame
        exitFrame.origin.x += 28

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            controller.panel.animator().setFrame(exitFrame, display: true)
            controller.panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                controller.panel.orderOut(nil)
            }
        })

        relayout(skipIndex: nil)
    }

    private func relayout(skipIndex: Int?) {
        for (idx, toast) in activeToasts.enumerated() {
            if idx == skipIndex { continue }
            let target = frameForToast(at: idx)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                toast.panel.animator().setFrame(target, display: true)
            }
        }
    }

    private func frameForToast(at index: Int) -> NSRect {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visible.maxX - ToastController.toastWidth - marginRight
        let y = visible.maxY - marginTop - ToastController.toastHeight
            - CGFloat(index) * (ToastController.toastHeight + spacing)
        return NSRect(x: x, y: y, width: ToastController.toastWidth, height: ToastController.toastHeight)
    }
}
