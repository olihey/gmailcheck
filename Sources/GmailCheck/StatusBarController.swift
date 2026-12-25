import AppKit
import Foundation

/// Menubar status item displaying the mail icon and unread message count, with right-click context menu.
@MainActor
final class StatusBarController: NSObject {
    private static let hideWhenNoMailKey = "hideIconWhenNoUnreadMail"

    private let statusItem: NSStatusItem

    var button: NSStatusBarButton? { statusItem.button }

    var onLeftClick: (() -> Void)?
    var onWillShowContextMenu: (() -> Void)?
    var onCheckNow: (() -> Void)?
    var onOpenGmail: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onToggleOpenAtLogin: (() -> Void)?
    var isOpenAtLoginEnabled: (() -> Bool)?
    var onToggleHideWhenNoMail: (() -> Void)?
    var onQuit: (() -> Void)?

    private var currentState: MailMonitor.State = .signedOut

    /// User preference: remove the icon from the menubar while there is no unread mail.
    var hidesWhenNoMail: Bool {
        get { UserDefaults.standard.bool(forKey: Self.hideWhenNoMailKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.hideWhenNoMailKey)
            updateVisibility()
        }
    }

    /// While the popover is open the icon must stay put, because the popover is anchored to it.
    var isPopoverOpen = false {
        didSet { updateVisibility() }
    }

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
        update(state: .signedOut)
    }

    /// Only a confirmed empty inbox hides the icon; sign-in prompts and errors always stay visible.
    nonisolated static func shouldShowIcon(for state: MailMonitor.State, hidesWhenNoMail: Bool) -> Bool {
        if hidesWhenNoMail, case .active(_, let unreadCount) = state {
            return unreadCount > 0
        }
        return true
    }

    private func updateVisibility() {
        let shouldShow = isPopoverOpen
            || Self.shouldShowIcon(for: currentState, hidesWhenNoMail: hidesWhenNoMail)
        if statusItem.isVisible != shouldShow {
            statusItem.isVisible = shouldShow
        }
    }

    func update(state: MailMonitor.State) {
        currentState = state
        updateVisibility()
        guard let button = statusItem.button else { return }

        let symbolName: String
        let badgeText: String
        let tooltip: String

        switch state {
        case .signedOut:
            symbolName = "envelope"
            badgeText = ""
            tooltip = "GmailCheck — Not signed in (click to set up, right-click for menu)"
        case .syncing:
            symbolName = "envelope"
            badgeText = ""
            tooltip = "GmailCheck — Checking mail…"
        case .active(let email, let unreadCount):
            symbolName = unreadCount > 0 ? "envelope.fill" : "envelope"
            badgeText = unreadCount > 0 ? " \(unreadCount)" : ""
            tooltip = unreadCount > 0
                ? "GmailCheck (\(email)) — \(unreadCount) unread"
                : "GmailCheck (\(email)) — No unread mail"
        case .error(let message):
            symbolName = "exclamationmark.triangle"
            badgeText = ""
            tooltip = "GmailCheck — \(message)"
        }

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "GmailCheck")?
            .withSymbolConfiguration(iconConfig)
        image?.isTemplate = true
        button.image = image
        button.toolTip = tooltip

        if badgeText.isEmpty {
            button.title = ""
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.attributedTitle = NSAttributedString(
                string: badgeText,
                attributes: [.font: font]
            )
        }
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let statusTitle: String
        let isSignedIn: Bool
        switch currentState {
        case .signedOut:
            statusTitle = "Not signed in"
            isSignedIn = false
        case .syncing:
            statusTitle = "Checking Gmail…"
            isSignedIn = true
        case .active(let email, let unreadCount):
            let suffix = unreadCount == 1 ? "1 unread" : "\(unreadCount) unread"
            statusTitle = "\(email) — \(suffix)"
            isSignedIn = true
        case .error(let message):
            statusTitle = "Error: \(message)"
            isSignedIn = false
        }

        let header = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if isSignedIn {
            let checkItem = NSMenuItem(title: "Check Now", action: #selector(menuCheckNow), keyEquivalent: "r")
            checkItem.target = self
            menu.addItem(checkItem)

            let openItem = NSMenuItem(title: "Open Gmail", action: #selector(menuOpenGmail), keyEquivalent: "o")
            openItem.target = self
            menu.addItem(openItem)

            menu.addItem(.separator())
        }

        let settingsTitle = isSignedIn ? "Account & Settings…" : "Sign In / Setup…"
        let settingsItem = NSMenuItem(title: settingsTitle, action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        if isSignedIn {
            let signOutItem = NSMenuItem(title: "Sign Out", action: #selector(menuSignOut), keyEquivalent: "")
            signOutItem.target = self
            menu.addItem(signOutItem)
        }

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Open at Login", action: #selector(menuToggleOpenAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = (isOpenAtLoginEnabled?() == true) ? .on : .off
        menu.addItem(loginItem)

        let hideItem = NSMenuItem(
            title: "Hide Icon When No Unread Mail",
            action: #selector(menuToggleHideWhenNoMail),
            keyEquivalent: ""
        )
        hideItem.target = self
        hideItem.state = hidesWhenNoMail ? .on : .off
        hideItem.toolTip = "While the icon is hidden, open GmailCheck again to show its settings."
        menu.addItem(hideItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit GmailCheck", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    func showContextMenu() {
        onWillShowContextMenu?()
        let menu = buildContextMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // Clear menu immediately afterwards so future clicks hit our action handler.
        statusItem.menu = nil
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            onLeftClick?()
            return
        }

        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            showContextMenu()
        } else {
            onLeftClick?()
        }
    }

    @objc private func menuCheckNow() { onCheckNow?() }
    @objc private func menuOpenGmail() { onOpenGmail?() }
    @objc private func menuOpenSettings() { onOpenSettings?() }
    @objc private func menuSignOut() { onSignOut?() }
    @objc private func menuToggleOpenAtLogin() { onToggleOpenAtLogin?() }
    @objc private func menuToggleHideWhenNoMail() { onToggleHideWhenNoMail?() }
    @objc private func menuQuit() { onQuit?() }
}
