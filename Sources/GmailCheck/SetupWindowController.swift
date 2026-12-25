import AppKit
import Foundation
import UniformTypeIdentifiers

/// Native macOS Settings / Google OAuth 2.0 setup window.
@MainActor
final class SetupWindowController: NSWindowController {
    private let oauth: OAuthManager
    private let onSignedIn: () -> Void
    private let onSignedOut: () -> Void
    private let onTestToast: () -> Void

    private let statusDot = NSView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let clientIdField = NSTextField()
    private let clientSecretField = NSSecureTextField()
    private let signInButton = NSButton()
    private let signOutButton = NSButton()
    private let importButton = NSButton()
    private let testToastButton = NSButton()
    private let spinner = NSProgressIndicator()
    private let hideIconCheckbox = NSButton()

    var isHideIconEnabled: (() -> Bool)?
    var onSetHideIcon: ((Bool) -> Void)?

    private var signInTask: Task<Void, Never>?

    init(
        oauth: OAuthManager,
        onSignedIn: @escaping () -> Void,
        onSignedOut: @escaping () -> Void,
        onTestToast: @escaping () -> Void
    ) {
        self.oauth = oauth
        self.onSignedIn = onSignedIn
        self.onSignedOut = onSignedOut
        self.onTestToast = onTestToast

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 382),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "GmailCheck"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.center()

        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        refreshState()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func refreshState() {
        hideIconCheckbox.state = (isHideIconEnabled?() == true) ? .on : .off
        Task { @MainActor in
            let config = await oauth.currentConfig
            let isSignedIn = await oauth.isSignedIn
            let email = await oauth.userEmail

            if let config {
                if clientIdField.stringValue.isEmpty {
                    clientIdField.stringValue = config.clientId
                }
                if clientSecretField.stringValue.isEmpty, let secret = config.clientSecret {
                    clientSecretField.stringValue = secret
                }
            }

            if isSignedIn {
                statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
                statusLabel.stringValue = "Connected as \(email ?? "Google account")"
                statusLabel.textColor = .labelColor
                signInButton.title = "Re-authenticate"
                signOutButton.isHidden = false
            } else {
                statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
                statusLabel.stringValue = "Not signed in — import your Google Desktop OAuth JSON or enter a Client ID."
                statusLabel.textColor = .secondaryLabelColor
                signInButton.title = "Sign in with Google"
                signOutButton.isHidden = true
            }
        }
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let titleLabel = NSTextField(labelWithString: "Google Account (OAuth 2.0)")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4.5
        statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2

        let hintLabel = NSTextField(wrappingLabelWithString:
            "Create a Desktop App OAuth Client ID in Google Cloud Console with the Gmail API enabled, then import the downloaded JSON file or paste the values below. Tokens are stored in your macOS Keychain."
        )
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = NSFont.systemFont(ofSize: 11.5)
        hintLabel.textColor = .secondaryLabelColor

        let clientIdTitle = NSTextField(labelWithString: "Client ID:")
        clientIdTitle.translatesAutoresizingMaskIntoConstraints = false
        clientIdTitle.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        clientIdTitle.alignment = .right

        clientIdField.translatesAutoresizingMaskIntoConstraints = false
        clientIdField.placeholderString = "1234567890-xxxx.apps.googleusercontent.com"
        clientIdField.font = NSFont.systemFont(ofSize: 12)

        let clientSecretTitle = NSTextField(labelWithString: "Client Secret:")
        clientSecretTitle.translatesAutoresizingMaskIntoConstraints = false
        clientSecretTitle.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        clientSecretTitle.alignment = .right

        clientSecretField.translatesAutoresizingMaskIntoConstraints = false
        clientSecretField.placeholderString = "Optional (included in Google Desktop JSON)"
        clientSecretField.font = NSFont.systemFont(ofSize: 12)

        importButton.translatesAutoresizingMaskIntoConstraints = false
        importButton.title = "Import credentials.json…"
        importButton.bezelStyle = .rounded
        importButton.target = self
        importButton.action = #selector(handleImportJSON)

        testToastButton.translatesAutoresizingMaskIntoConstraints = false
        testToastButton.title = "Test Toast"
        testToastButton.bezelStyle = .rounded
        testToastButton.target = self
        testToastButton.action = #selector(handleTestToast)

        signOutButton.translatesAutoresizingMaskIntoConstraints = false
        signOutButton.title = "Sign Out"
        signOutButton.bezelStyle = .rounded
        signOutButton.target = self
        signOutButton.action = #selector(handleSignOut)
        signOutButton.isHidden = true

        signInButton.translatesAutoresizingMaskIntoConstraints = false
        signInButton.title = "Sign in with Google"
        signInButton.bezelStyle = .rounded
        signInButton.keyEquivalent = "\r"
        signInButton.target = self
        signInButton.action = #selector(handleSignIn)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        hideIconCheckbox.translatesAutoresizingMaskIntoConstraints = false
        hideIconCheckbox.setButtonType(.switch)
        hideIconCheckbox.title = "Hide menubar icon when there is no unread mail"
        hideIconCheckbox.font = NSFont.systemFont(ofSize: 12.5)
        hideIconCheckbox.target = self
        hideIconCheckbox.action = #selector(handleToggleHideIcon)

        let hideIconHint = NSTextField(wrappingLabelWithString:
            "While the icon is hidden, open GmailCheck again from Finder or Spotlight to return to this window."
        )
        hideIconHint.translatesAutoresizingMaskIntoConstraints = false
        hideIconHint.font = NSFont.systemFont(ofSize: 11.5)
        hideIconHint.textColor = .secondaryLabelColor

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

        [
            titleLabel, statusDot, statusLabel, hintLabel,
            clientIdTitle, clientIdField, clientSecretTitle, clientSecretField,
            importButton, divider, hideIconCheckbox, hideIconHint, testToastButton, spinner, signOutButton, signInButton
        ].forEach { contentView.addSubview($0) }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            statusDot.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 11),
            statusDot.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9),

            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            hintLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            hintLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            hintLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            importButton.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 12),
            importButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            clientIdTitle.topAnchor.constraint(equalTo: importButton.bottomAnchor, constant: 16),
            clientIdTitle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            clientIdTitle.widthAnchor.constraint(equalToConstant: 88),

            clientIdField.centerYAnchor.constraint(equalTo: clientIdTitle.centerYAnchor),
            clientIdField.leadingAnchor.constraint(equalTo: clientIdTitle.trailingAnchor, constant: 8),
            clientIdField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            clientSecretTitle.topAnchor.constraint(equalTo: clientIdTitle.bottomAnchor, constant: 14),
            clientSecretTitle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            clientSecretTitle.widthAnchor.constraint(equalToConstant: 88),

            clientSecretField.centerYAnchor.constraint(equalTo: clientSecretTitle.centerYAnchor),
            clientSecretField.leadingAnchor.constraint(equalTo: clientSecretTitle.trailingAnchor, constant: 8),
            clientSecretField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            divider.topAnchor.constraint(equalTo: clientSecretField.bottomAnchor, constant: 18),
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            hideIconCheckbox.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 14),
            hideIconCheckbox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            hideIconHint.topAnchor.constraint(equalTo: hideIconCheckbox.bottomAnchor, constant: 4),
            hideIconHint.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 38),
            hideIconHint.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            testToastButton.topAnchor.constraint(equalTo: hideIconHint.bottomAnchor, constant: 14),
            testToastButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            testToastButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),

            signInButton.centerYAnchor.constraint(equalTo: testToastButton.centerYAnchor),
            signInButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            signOutButton.centerYAnchor.constraint(equalTo: testToastButton.centerYAnchor),
            signOutButton.trailingAnchor.constraint(equalTo: signInButton.leadingAnchor, constant: -8),

            spinner.centerYAnchor.constraint(equalTo: testToastButton.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: signOutButton.leadingAnchor, constant: -10)
        ])
    }

    @objc private func handleImportJSON() {
        let panel = NSOpenPanel()
        panel.title = "Select Google OAuth credentials JSON"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let config = try GoogleCredentialsParser.parse(data: data)
            clientIdField.stringValue = config.clientId
            clientSecretField.stringValue = config.clientSecret ?? ""
            Task {
                try? await oauth.updateConfig(config)
            }
            statusLabel.stringValue = "Loaded OAuth credentials from \(url.lastPathComponent). Click Sign in with Google."
            statusLabel.textColor = .labelColor
        } catch {
            statusLabel.stringValue = error.localizedDescription
            statusLabel.textColor = .systemRed
        }
    }

    @objc private func handleSignIn() {
        if let active = signInTask {
            active.cancel()
            signInTask = nil
            Task { await oauth.cancelOngoingSignIn() }
            setSigningIn(false)
            return
        }

        let clientId = clientIdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = clientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            statusLabel.stringValue = "Please import a credentials.json file or enter your Client ID first."
            statusLabel.textColor = .systemRed
            return
        }

        setSigningIn(true)
        statusLabel.stringValue = "Complete sign-in in your browser…"
        statusLabel.textColor = .secondaryLabelColor

        signInTask = Task { @MainActor in
            defer {
                self.signInTask = nil
                self.setSigningIn(false)
            }
            do {
                try await oauth.updateConfig(
                    OAuthConfig(
                        clientId: clientId,
                        clientSecret: clientSecret.isEmpty ? nil : clientSecret
                    )
                )
                _ = try await oauth.signIn()
                onSignedIn()
                refreshState()
            } catch is CancellationError {
                statusLabel.stringValue = "Sign-in cancelled."
                statusLabel.textColor = .secondaryLabelColor
            } catch {
                statusLabel.stringValue = error.localizedDescription
                statusLabel.textColor = .systemRed
            }
        }
    }

    @objc private func handleSignOut() {
        Task { @MainActor in
            try? await oauth.signOut(keepConfig: true)
            onSignedOut()
            refreshState()
        }
    }

    @objc private func handleToggleHideIcon() {
        onSetHideIcon?(hideIconCheckbox.state == .on)
    }

    @objc private func handleTestToast() {
        onTestToast()
    }

    private func setSigningIn(_ signingIn: Bool) {
        if signingIn {
            spinner.startAnimation(nil)
            signInButton.title = "Cancel"
            importButton.isEnabled = false
            clientIdField.isEnabled = false
            clientSecretField.isEnabled = false
        } else {
            spinner.stopAnimation(nil)
            importButton.isEnabled = true
            clientIdField.isEnabled = true
            clientSecretField.isEnabled = true
            refreshState()
        }
    }
}
