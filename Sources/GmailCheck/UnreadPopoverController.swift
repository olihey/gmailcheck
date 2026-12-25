import AppKit
import Foundation

/// Flipped NSView so NSScrollView stacks cards from the top downward.
@MainActor
private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

/// A single unread email card inside the menubar popover, styled to match the floating toast.
@MainActor
private final class UnreadEmailCardView: NSView {
    let email: EmailPreview
    private let onOpen: (EmailPreview) -> Void
    private let onAction: (EmailToastAction, EmailPreview) async throws -> Void
    private let onRemoved: (UnreadEmailCardView) -> Void

    private var actionButtons: [ToastActionButton] = []
    private var snippetLabel: NSTextField?

    static let cardWidth: CGFloat = 370
    // 370 card width - (4+4 preview inset) - (7+7 label inset) = 348
    private static let textMaxWidth: CGFloat = 348

    init(
        email: EmailPreview,
        onOpen: @escaping (EmailPreview) -> Void,
        onAction: @escaping (EmailToastAction, EmailPreview) async throws -> Void,
        onRemoved: @escaping (UnreadEmailCardView) -> Void
    ) {
        self.email = email
        self.onOpen = onOpen
        self.onAction = onAction
        self.onRemoved = onRemoved
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
        layer?.borderWidth = 0.6
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        let previewArea = ClickablePreviewArea()
        previewArea.translatesAutoresizingMaskIntoConstraints = false
        previewArea.onClick = { [weak self] in
            guard let self else { return }
            self.onOpen(self.email)
        }

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "envelope.fill", accessibilityDescription: "Mail")?
            .withSymbolConfiguration(iconConfig)
        iconView.contentTintColor = .controlAccentColor

        let senderLabel = NSTextField(labelWithString: email.senderName)
        senderLabel.translatesAutoresizingMaskIntoConstraints = false
        senderLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        senderLabel.textColor = .labelColor
        senderLabel.usesSingleLineMode = true
        senderLabel.lineBreakMode = .byTruncatingTail
        senderLabel.cell?.truncatesLastVisibleLine = true
        senderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let timeLabel = NSTextField(labelWithString: ToastController.relativeTimeString(for: email.receivedAt))
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.usesSingleLineMode = true
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let subjectLabel = NSTextField(labelWithString: email.subject)
        subjectLabel.translatesAutoresizingMaskIntoConstraints = false
        subjectLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        subjectLabel.textColor = .labelColor
        subjectLabel.usesSingleLineMode = true
        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.maximumNumberOfLines = 1
        subjectLabel.cell?.truncatesLastVisibleLine = true
        subjectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let snippetText = email.snippet.isEmpty ? email.senderEmail : email.snippet
        let snippet = NSTextField(wrappingLabelWithString: snippetText)
        snippet.translatesAutoresizingMaskIntoConstraints = false
        snippet.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        snippet.textColor = .secondaryLabelColor
        snippet.lineBreakMode = .byTruncatingTail
        snippet.maximumNumberOfLines = 2
        snippet.cell?.truncatesLastVisibleLine = true
        snippet.preferredMaxLayoutWidth = Self.textMaxWidth
        snippet.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.snippetLabel = snippet

        [iconView, senderLabel, timeLabel, subjectLabel, snippet].forEach { previewArea.addSubview($0) }

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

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
        actionButtons = [archiveBtn, readBtn, deleteBtn]

        let buttonStack = NSStackView(views: actionButtons)
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.distribution = .fillEqually
        buttonStack.spacing = 4

        addSubview(previewArea)
        addSubview(divider)
        addSubview(buttonStack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.cardWidth),

            previewArea.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            previewArea.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            previewArea.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),

            iconView.topAnchor.constraint(equalTo: previewArea.topAnchor, constant: 6),
            iconView.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 7),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            senderLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            senderLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            senderLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),

            timeLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            timeLabel.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -7),

            subjectLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            subjectLabel.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 7),
            subjectLabel.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -7),

            snippet.topAnchor.constraint(equalTo: subjectLabel.bottomAnchor, constant: 2),
            snippet.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor, constant: 7),
            snippet.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor, constant: -7),
            snippet.bottomAnchor.constraint(equalTo: previewArea.bottomAnchor, constant: -6),

            divider.topAnchor.constraint(equalTo: previewArea.bottomAnchor, constant: 2),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),

            buttonStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 3),
            buttonStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            buttonStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            buttonStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            buttonStack.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    @objc private func handleArchive() { runAction(.archive) }
    @objc private func handleMarkRead() { runAction(.markAsRead) }
    @objc private func handleDelete() { runAction(.delete) }

    private func runAction(_ action: EmailToastAction) {
        actionButtons.forEach { $0.isEnabled = false }
        Task { @MainActor in
            do {
                try await onAction(action, email)
                onRemoved(self)
            } catch {
                actionButtons.forEach { $0.isEnabled = true }
                snippetLabel?.stringValue = error.localizedDescription
                snippetLabel?.textColor = .systemRed
            }
        }
    }
}

/// Content view controller displayed inside the menubar popover listing all unread inbox emails.
@MainActor
private final class UnreadListViewController: NSViewController {
    var onOpenGmail: (() -> Void)?
    var onOpenEmail: ((EmailPreview) -> Void)?
    var onAction: ((EmailToastAction, EmailPreview) async throws -> Void)?
    var onBecameEmpty: (() -> Void)?
    var onPreferredSizeChange: ((NSSize) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Unread")
    private let spinner = NSProgressIndicator()
    private let openGmailButton = NSButton()
    private let scrollView = NSScrollView()
    private let documentView = FlippedContentView()
    private let listStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var cards: [UnreadEmailCardView] = []
    private(set) var displayedIds: [String] = []

    static let popoverWidth: CGFloat = 390
    private static let headerHeight: CGFloat = 46
    private static let maxHeight: CGFloat = 520
    private static let estimatedCardHeight: CGFloat = 114
    private static let verticalPadding: CGFloat = 10

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 180))
        self.view = root
        buildUI(in: root)
    }

    func prepareBeforeShow(cachedEmails: [EmailPreview], expectedCount: Int) -> NSSize {
        _ = view // Ensure view hierarchy exists before measuring.
        let size: NSSize
        if !cachedEmails.isEmpty {
            applyEmails(cachedEmails)
            spinner.startAnimation(nil)
            size = layoutDocumentAndMeasurePopoverSize()
        } else {
            clearCards()
            titleLabel.stringValue = expectedCount > 0 ? "Unread (\(expectedCount))" : "Unread"
            spinner.startAnimation(nil)
            emptyLabel.stringValue = "Loading unread messages…"
            emptyLabel.textColor = .secondaryLabelColor
            emptyLabel.isHidden = false
            documentView.frame = NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 100)
            let estimated = min(
                Self.maxHeight,
                max(140, Self.headerHeight + 20 + CGFloat(max(1, expectedCount)) * (Self.estimatedCardHeight + 8))
            )
            size = NSSize(width: Self.popoverWidth, height: estimated)
        }
        preferredContentSize = size
        documentView.scroll(.zero)
        return size
    }

    func finishRefresh(with emails: [EmailPreview]) {
        spinner.stopAnimation(nil)
        let newIds = emails.map(\.id)
        if newIds == displayedIds && !cards.isEmpty {
            titleLabel.stringValue = "Unread (\(emails.count))"
            return
        }
        applyEmails(emails)
        let newSize = layoutDocumentAndMeasurePopoverSize()
        preferredContentSize = newSize
        onPreferredSizeChange?(newSize)
    }

    func showError(_ message: String) {
        spinner.stopAnimation(nil)
        if cards.isEmpty {
            emptyLabel.stringValue = message
            emptyLabel.textColor = .systemRed
            emptyLabel.isHidden = false
            let errSize = NSSize(width: Self.popoverWidth, height: 150)
            preferredContentSize = errSize
            onPreferredSizeChange?(errSize)
        }
    }

    private func applyEmails(_ emails: [EmailPreview]) {
        clearCards()
        displayedIds = emails.map(\.id)

        if emails.isEmpty {
            titleLabel.stringValue = "Unread (0)"
            emptyLabel.stringValue = "No unread messages."
            emptyLabel.textColor = .secondaryLabelColor
            emptyLabel.isHidden = false
            return
        }

        emptyLabel.isHidden = true
        titleLabel.stringValue = "Unread (\(emails.count))"

        for email in emails {
            let card = UnreadEmailCardView(
                email: email,
                onOpen: { [weak self] mail in
                    self?.onOpenEmail?(mail)
                },
                onAction: { [weak self] action, mail in
                    guard let self, let handler = self.onAction else { return }
                    try await handler(action, mail)
                },
                onRemoved: { [weak self] removedCard in
                    self?.removeCard(removedCard)
                }
            )
            cards.append(card)
            listStack.addArrangedSubview(card)
        }
    }

    private func removeCard(_ card: UnreadEmailCardView) {
        guard let index = cards.firstIndex(where: { $0 === card }) else { return }
        cards.remove(at: index)
        displayedIds.removeAll { $0 == card.email.id }
        listStack.removeArrangedSubview(card)
        card.removeFromSuperview()

        titleLabel.stringValue = "Unread (\(cards.count))"
        if cards.isEmpty {
            onBecameEmpty?()
        } else {
            let newSize = layoutDocumentAndMeasurePopoverSize()
            preferredContentSize = newSize
            onPreferredSizeChange?(newSize)
        }
    }

    private func clearCards() {
        for card in cards {
            listStack.removeArrangedSubview(card)
            card.removeFromSuperview()
        }
        cards.removeAll()
        displayedIds.removeAll()
    }

    private func layoutDocumentAndMeasurePopoverSize() -> NSSize {
        if cards.isEmpty {
            documentView.frame = NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 100)
            return NSSize(width: Self.popoverWidth, height: 150)
        }

        // Measure the exact height of all cards at our fixed 370pt card width without touching root's frame.
        listStack.layoutSubtreeIfNeeded()
        let stackHeight = listStack.fittingSize.height
        let docHeight = max(1, stackHeight + Self.verticalPadding * 2)
        documentView.frame = NSRect(x: 0, y: 0, width: Self.popoverWidth, height: docHeight)
        documentView.layoutSubtreeIfNeeded()

        let totalHeight = min(Self.maxHeight, max(136, Self.headerHeight + docHeight))
        return NSSize(width: Self.popoverWidth, height: totalHeight)
    }

    private func buildUI(in root: NSView) {
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        openGmailButton.translatesAutoresizingMaskIntoConstraints = false
        openGmailButton.title = "Open Gmail"
        openGmailButton.bezelStyle = .rounded
        openGmailButton.controlSize = .small
        openGmailButton.imagePosition = .imageTrailing
        let openIconConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        openGmailButton.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: "Open Gmail")?
            .withSymbolConfiguration(openIconConfig)
        openGmailButton.target = self
        openGmailButton.action = #selector(handleOpenGmail)

        headerView.addSubview(titleLabel)
        headerView.addSubview(spinner)
        headerView.addSubview(openGmailButton)

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        // Use frame-based width tracking on documentView to avoid NSClipView Auto Layout conflicts.
        documentView.frame = NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 100)
        documentView.autoresizingMask = [.width]
        scrollView.documentView = documentView

        listStack.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 8
        documentView.addSubview(listStack)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = NSFont.systemFont(ofSize: 12.5)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.isHidden = true

        root.addSubview(headerView)
        root.addSubview(divider)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: root.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),

            spinner.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            spinner.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),

            openGmailButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            openGmailButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),

            divider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            listStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Self.verticalPadding),
            listStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 10),
            listStack.widthAnchor.constraint(equalToConstant: UnreadEmailCardView.cardWidth),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 20),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20)
        ])
    }

    @objc private func handleOpenGmail() {
        onOpenGmail?()
    }
}

/// Manages the menubar popover showing all unread inbox emails.
@MainActor
final class UnreadPopoverController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let contentVC = UnreadListViewController()
    private var loadTask: Task<Void, Never>?
    private var globalClickMonitor: Any?

    var onOpenGmail: (() -> Void)?
    var onOpenEmail: ((EmailPreview) -> Void)?
    var onAction: ((EmailToastAction, EmailPreview) async throws -> Void)?

    var onDidClose: (() -> Void)?

    var isShown: Bool { popover.isShown }

    override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = contentVC
        popover.delegate = self

        contentVC.onOpenGmail = { [weak self] in
            self?.close()
            self?.onOpenGmail?()
        }
        contentVC.onOpenEmail = { [weak self] email in
            self?.close()
            self?.onOpenEmail?(email)
        }
        contentVC.onAction = { [weak self] action, email in
            guard let self, let handler = self.onAction else { return }
            try await handler(action, email)
        }
        contentVC.onBecameEmpty = { [weak self] in
            self?.close()
        }
        contentVC.onPreferredSizeChange = { [weak self] size in
            guard let self, self.popover.contentSize != size else { return }
            self.popover.contentSize = size
        }
    }

    func toggle(relativeTo button: NSStatusBarButton, monitor: MailMonitor, expectedCount: Int) {
        if popover.isShown {
            close()
            return
        }

        // Pre-populate cached emails and set the exact final popover size BEFORE showing to avoid jumps.
        let initialSize = contentVC.prepareBeforeShow(
            cachedEmails: monitor.cachedUnreadEmails,
            expectedCount: expectedCount
        )
        popover.contentSize = initialSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()

        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await monitor.fetchAllUnreadPreviews()
                guard !Task.isCancelled else { return }
                self.contentVC.finishRefresh(with: result.emails)
            } catch {
                guard !Task.isCancelled else { return }
                self.contentVC.showError(error.localizedDescription)
            }
        }
    }

    func close() {
        loadTask?.cancel()
        loadTask = nil
        if popover.isShown {
            popover.performClose(nil)
        }
        removeOutsideClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        loadTask?.cancel()
        loadTask = nil
        removeOutsideClickMonitor()
        onDidClose?()
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }
}
