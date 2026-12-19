import Foundation

/// Coordinates periodic polling for new Gmail Inbox messages without spamming old unread mail on startup.
@MainActor
final class MailMonitor {
    enum State: Equatable {
        case signedOut
        case syncing
        case active(email: String, unreadCount: Int)
        case error(String)
    }

    private let gmail: GmailClient
    private let oauth: OAuthManager
    private let pollIntervalSeconds: TimeInterval

    private var pollTask: Task<Void, Never>?
    private var knownMessageIds: Set<String> = []
    private var hasCompletedInitialSync = false
    private var isChecking = false

    var onStateChange: ((State) -> Void)?
    var onNewEmail: ((EmailPreview) -> Void)?

    private(set) var currentState: State = .signedOut {
        didSet {
            onStateChange?(currentState)
        }
    }

    init(oauth: OAuthManager, gmail: GmailClient, pollIntervalSeconds: TimeInterval = 30) {
        self.oauth = oauth
        self.gmail = gmail
        self.pollIntervalSeconds = pollIntervalSeconds
    }

    func start() {
        stop()
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.checkNow()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self.pollIntervalSeconds))
                guard !Task.isCancelled else { break }
                await self.checkNow()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func resetBaseline() {
        knownMessageIds.removeAll()
        hasCompletedInitialSync = false
    }

    func checkNow() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        guard await oauth.isSignedIn else {
            resetBaseline()
            currentState = .signedOut
            return
        }

        if case .signedOut = currentState {
            currentState = .syncing
        }

        do {
            let email: String
            if let cached = await oauth.userEmail {
                email = cached
            } else {
                email = try await gmail.fetchProfileEmail()
            }

            let summary = try await gmail.fetchUnreadInboxSummary()

            if !hasCompletedInitialSync {
                knownMessageIds = Set(summary.messageIds)
                hasCompletedInitialSync = true
                currentState = .active(email: email, unreadCount: summary.unreadCount)
                return
            }

            // Messages list is returned newest-first; notify oldest-to-newest so newest ends up on top.
            let newlyArrivedIds = summary.messageIds.filter { !knownMessageIds.contains($0) }
            for id in summary.messageIds {
                knownMessageIds.insert(id)
            }
            // Keep memory bounded if the app runs for weeks.
            if knownMessageIds.count > 500 {
                knownMessageIds = Set(summary.messageIds)
            }

            currentState = .active(email: email, unreadCount: summary.unreadCount)

            let toNotify = Array(newlyArrivedIds.prefix(5)).reversed()
            for id in toNotify {
                if let preview = try? await gmail.fetchMessagePreview(id: id) {
                    onNewEmail?(preview)
                }
            }
        } catch let error as GmailCheckError {
            switch error {
            case .notConfigured, .notSignedIn:
                resetBaseline()
                currentState = .signedOut
            case .sessionExpired(let detail):
                resetBaseline()
                currentState = .error("Session expired — please sign in again (\(detail))")
            default:
                currentState = .error(error.localizedDescription)
            }
        } catch {
            currentState = .error(error.localizedDescription)
        }
    }

    func performAction(_ action: EmailToastAction, on email: EmailPreview) async throws {
        switch action {
        case .markAsRead:
            try await gmail.markAsRead(messageId: email.id)
        case .archive:
            try await gmail.archive(messageId: email.id)
        case .delete:
            try await gmail.delete(messageId: email.id)
        }
        // Optimistically decrement unread count, then refresh exact count from Gmail.
        if case .active(let emailAddress, let count) = currentState, count > 0 {
            currentState = .active(email: emailAddress, unreadCount: count - 1)
        }
        Task { [weak self] in
            await self?.checkNow()
        }
    }
}

enum EmailToastAction: Sendable {
    case markAsRead
    case archive
    case delete
}
