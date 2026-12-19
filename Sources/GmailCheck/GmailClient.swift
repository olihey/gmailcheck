import Foundation

/// Minimal Gmail REST API v1 client using URLSession and OAuthManager.
actor GmailClient {
    private static let baseURL = "https://gmail.googleapis.com/gmail/v1/users/me"

    private let oauth: OAuthManager
    private let urlSession: URLSession

    init(oauth: OAuthManager, urlSession: URLSession = .shared) {
        self.oauth = oauth
        self.urlSession = urlSession
    }

    func fetchProfileEmail() async throws -> String {
        struct ProfileResponse: Decodable {
            let emailAddress: String
        }
        let data = try await authorizedRequest(path: "/profile")
        let profile = try JSONDecoder().decode(ProfileResponse.self, from: data)
        await oauth.updateUserEmail(profile.emailAddress)
        return profile.emailAddress
    }

    struct UnreadInboxSummary: Sendable {
        let unreadCount: Int
        let messageIds: [String]
    }

    func fetchUnreadInboxSummary(maxResults: Int = 20) async throws -> UnreadInboxSummary {
        struct LabelResponse: Decodable {
            let messagesUnread: Int?
        }
        struct MessagesListResponse: Decodable {
            struct MessageRef: Decodable {
                let id: String
            }
            let messages: [MessageRef]?
        }

        async let labelData = authorizedRequest(path: "/labels/INBOX")
        async let listData = authorizedRequest(
            path: "/messages",
            queryItems: [
                URLQueryItem(name: "labelIds", value: "INBOX"),
                URLQueryItem(name: "labelIds", value: "UNREAD"),
                URLQueryItem(name: "maxResults", value: String(maxResults))
            ]
        )

        let label = try JSONDecoder().decode(LabelResponse.self, from: try await labelData)
        let list = try JSONDecoder().decode(MessagesListResponse.self, from: try await listData)
        let ids = (list.messages ?? []).map(\.id)
        return UnreadInboxSummary(
            unreadCount: label.messagesUnread ?? ids.count,
            messageIds: ids
        )
    }

    func fetchAllUnreadInboxIds(limit: Int = 100) async throws -> [String] {
        struct MessagesListResponse: Decodable {
            struct MessageRef: Decodable {
                let id: String
            }
            let messages: [MessageRef]?
            let nextPageToken: String?
        }

        var collected: [String] = []
        var pageToken: String?

        while collected.count < limit {
            let remaining = min(50, limit - collected.count)
            var query: [URLQueryItem] = [
                URLQueryItem(name: "labelIds", value: "INBOX"),
                URLQueryItem(name: "labelIds", value: "UNREAD"),
                URLQueryItem(name: "maxResults", value: String(remaining))
            ]
            if let pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let data = try await authorizedRequest(path: "/messages", queryItems: query)
            let response = try JSONDecoder().decode(MessagesListResponse.self, from: data)
            let pageIds = (response.messages ?? []).map(\.id)
            collected.append(contentsOf: pageIds)
            guard let next = response.nextPageToken, !pageIds.isEmpty else { break }
            pageToken = next
        }
        return collected
    }

    /// Fetches metadata previews concurrently (bounded) while preserving the input order.
    func fetchMessagePreviews(ids: [String], maxConcurrency: Int = 8) async -> [EmailPreview] {
        guard !ids.isEmpty else { return [] }
        let limit = max(1, maxConcurrency)
        var resultsById: [String: EmailPreview] = [:]

        await withTaskGroup(of: (String, EmailPreview?).self) { group in
            var nextIndex = 0
            let initialCount = min(limit, ids.count)
            while nextIndex < initialCount {
                let id = ids[nextIndex]
                nextIndex += 1
                group.addTask { [self] in
                    let preview = try? await self.fetchMessagePreview(id: id)
                    return (id, preview)
                }
            }

            while let (id, preview) = await group.next() {
                if let preview {
                    resultsById[id] = preview
                }
                if nextIndex < ids.count {
                    let nextId = ids[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        let preview = try? await self.fetchMessagePreview(id: nextId)
                        return (nextId, preview)
                    }
                }
            }
        }

        return ids.compactMap { resultsById[$0] }
    }

    func fetchMessagePreview(id: String) async throws -> EmailPreview {
        struct MessageResponse: Decodable {
            struct Payload: Decodable {
                struct Header: Decodable {
                    let name: String
                    let value: String
                }
                let headers: [Header]?
            }
            let id: String
            let threadId: String
            let snippet: String?
            let internalDate: String?
            let payload: Payload?
        }

        let data = try await authorizedRequest(
            path: "/messages/\(id)",
            queryItems: [
                URLQueryItem(name: "format", value: "metadata"),
                URLQueryItem(name: "metadataHeaders", value: "From"),
                URLQueryItem(name: "metadataHeaders", value: "Subject"),
                URLQueryItem(name: "metadataHeaders", value: "Date")
            ]
        )

        let msg = try JSONDecoder().decode(MessageResponse.self, from: data)
        let headers = msg.payload?.headers ?? []
        let rawFrom = headers.first(where: { $0.name.caseInsensitiveCompare("From") == .orderedSame })?.value ?? ""
        let rawSubject = headers.first(where: { $0.name.caseInsensitiveCompare("Subject") == .orderedSame })?.value ?? ""

        let sender = EmailParsing.parseSender(rawFrom)
        let subject = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = EmailParsing.decodeHTMLEntities(msg.snippet ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let receivedAt: Date
        if let msString = msg.internalDate, let ms = Double(msString) {
            receivedAt = Date(timeIntervalSince1970: ms / 1000.0)
        } else {
            receivedAt = Date()
        }

        let accountEmail = await oauth.userEmail
        return EmailPreview(
            id: msg.id,
            threadId: msg.threadId,
            senderName: sender.name,
            senderEmail: sender.email,
            subject: subject.isEmpty ? "(No Subject)" : subject,
            snippet: snippet,
            receivedAt: receivedAt,
            accountEmail: accountEmail
        )
    }

    func markAsRead(messageId: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["removeLabelIds": ["UNREAD"]])
        _ = try await authorizedRequest(path: "/messages/\(messageId)/modify", method: "POST", body: body)
    }

    func archive(messageId: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["removeLabelIds": ["INBOX"]])
        _ = try await authorizedRequest(path: "/messages/\(messageId)/modify", method: "POST", body: body)
    }

    func delete(messageId: String) async throws {
        _ = try await authorizedRequest(path: "/messages/\(messageId)/trash", method: "POST")
    }

    // MARK: - HTTP helper

    private func authorizedRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem]? = nil,
        body: Data? = nil,
        allowRetryOnUnauthorized: Bool = true
    ) async throws -> Data {
        let token = try await oauth.validAccessToken()
        var components = URLComponents(string: Self.baseURL + path)!
        if let queryItems, !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw GmailCheckError.networkError(error.localizedDescription)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if statusCode == 401 && allowRetryOnUnauthorized {
            _ = try await oauth.refreshAccessToken()
            return try await authorizedRequest(
                path: path,
                method: method,
                queryItems: queryItems,
                body: body,
                allowRetryOnUnauthorized: false
            )
        }

        guard (200..<300).contains(statusCode) else {
            let message = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
            throw GmailCheckError.apiError(statusCode, message)
        }
        return data
    }

    private static func extractAPIErrorMessage(from data: Data) -> String? {
        struct Envelope: Decodable {
            struct Inner: Decodable {
                let message: String?
            }
            let error: Inner?
        }
        return (try? JSONDecoder().decode(Envelope.self, from: data))?.error?.message
    }
}
