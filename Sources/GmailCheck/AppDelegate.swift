import AppKit
import Foundation
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let oauth = OAuthManager()
    private lazy var gmail = GmailClient(oauth: oauth)
    private lazy var monitor = MailMonitor(oauth: oauth, gmail: gmail, pollIntervalSeconds: 30)
    private lazy var statusBar = StatusBarController()
    private let toastManager = ToastManager()
    private let unreadPopover = UnreadPopoverController()
    private var setupWindow: SetupWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMinimalMainMenu()

        setupWindow = SetupWindowController(
            oauth: oauth,
            onSignedIn: { [weak self] in
                self?.monitor.resetBaseline()
                self?.monitor.start()
            },
            onSignedOut: { [weak self] in
                self?.monitor.stop()
                self?.monitor.resetBaseline()
                self?.statusBar.update(state: .signedOut)
            },
            onTestToast: { [weak self] in
                self?.showSampleToast()
            }
        )

        setupWindow?.isHideIconEnabled = { [weak self] in
            self?.statusBar.hidesWhenNoMail ?? false
        }
        setupWindow?.onSetHideIcon = { [weak self] hide in
            self?.statusBar.hidesWhenNoMail = hide
        }

        statusBar.onLeftClick = { [weak self] in
            self?.handleStatusBarLeftClick()
        }
        statusBar.onWillShowContextMenu = { [weak self] in
            self?.unreadPopover.close()
        }
        statusBar.onCheckNow = { [weak self] in
            Task { await self?.monitor.checkNow() }
        }
        statusBar.onOpenGmail = { [weak self] in
            self?.openGmailInBrowser()
        }
        statusBar.onOpenSettings = { [weak self] in
            self?.setupWindow?.show()
        }
        statusBar.onSignOut = { [weak self] in
            Task { @MainActor in
                self?.unreadPopover.close()
                try? await self?.oauth.signOut(keepConfig: true)
                self?.monitor.stop()
                self?.monitor.resetBaseline()
                self?.statusBar.update(state: .signedOut)
                self?.setupWindow?.refreshState()
            }
        }
        statusBar.isOpenAtLoginEnabled = {
            SMAppService.mainApp.status == .enabled
        }
        statusBar.onToggleOpenAtLogin = { [weak self] in
            self?.toggleOpenAtLogin()
        }
        statusBar.onToggleHideWhenNoMail = { [weak self] in
            guard let self else { return }
            self.statusBar.hidesWhenNoMail.toggle()
            self.setupWindow?.refreshState()
        }
        statusBar.onQuit = {
            NSApp.terminate(nil)
        }

        toastManager.contextMenuProvider = { [weak self] in
            self?.statusBar.buildContextMenu() ?? NSMenu()
        }
        toastManager.onOpenEmail = { email in
            NSWorkspace.shared.open(email.gmailWebURL)
        }
        toastManager.onAction = { [weak self] action, email in
            guard let self else { return }
            // Sample preview toasts are local-only; real emails call the Gmail API.
            if email.id.hasPrefix("sample-") { return }
            try await self.monitor.performAction(action, on: email)
        }

        unreadPopover.onDidClose = { [weak self] in
            self?.statusBar.isPopoverOpen = false
        }
        unreadPopover.onOpenGmail = { [weak self] in
            self?.openGmailInBrowser()
        }
        unreadPopover.onOpenEmail = { email in
            NSWorkspace.shared.open(email.gmailWebURL)
        }
        unreadPopover.onAction = { [weak self] action, email in
            guard let self else { return }
            try await self.monitor.performAction(action, on: email)
        }

        monitor.onStateChange = { [weak self] state in
            self?.statusBar.update(state: state)
            self?.setupWindow?.refreshState()
        }
        monitor.onNewEmail = { [weak self] preview in
            self?.toastManager.show(email: preview)
        }

        // Re-check Gmail shortly after the Mac wakes from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                await self?.monitor.checkNow()
            }
        }

        Task { @MainActor in
            if await oauth.isSignedIn {
                monitor.start()
            } else {
                statusBar.update(state: .signedOut)
                setupWindow?.show()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setupWindow?.show()
        return true
    }

    private func handleStatusBarLeftClick() {
        switch monitor.currentState {
        case .active(_, let unreadCount) where unreadCount > 0:
            if let button = statusBar.button {
                unreadPopover.toggle(relativeTo: button, monitor: monitor, expectedCount: unreadCount)
                statusBar.isPopoverOpen = unreadPopover.isShown
            } else {
                statusBar.showContextMenu()
            }
        case .active, .syncing:
            unreadPopover.close()
            statusBar.showContextMenu()
        case .signedOut, .error:
            unreadPopover.close()
            setupWindow?.show()
        }
    }

    private func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could not update Open at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nMake sure GmailCheck is launched from /Applications/GmailCheck.app."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func openGmailInBrowser() {
        Task { @MainActor in
            var components = URLComponents(string: "https://mail.google.com/mail/")!
            if let email = await oauth.userEmail, !email.isEmpty {
                components.queryItems = [URLQueryItem(name: "authuser", value: email)]
            }
            if let url = components.url {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func showSampleToast() {
        let sample = EmailPreview(
            id: "sample-\(UUID().uuidString)",
            threadId: "inbox",
            senderName: "Ada Lovelace",
            senderEmail: "ada@example.com",
            subject: "Welcome to GmailCheck",
            snippet: "Click this preview to open Gmail in your default browser, or use Archive, Mark Read, Delete, or Dismiss below.",
            receivedAt: Date(),
            accountEmail: nil
        )
        toastManager.show(email: sample)
    }
    private func installMinimalMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit GmailCheck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

@main
struct GmailCheckApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
