import Foundation

struct OAuthConfig: Codable, Sendable, Equatable {
    var clientId: String
    var clientSecret: String?
}

struct OAuthTokens: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var userEmail: String?

    var isExpiredOrExpiringSoon: Bool {
        Date().addingTimeInterval(60) >= expiresAt
    }
}

struct StoredSession: Codable, Sendable, Equatable {
    var config: OAuthConfig
    var tokens: OAuthTokens?
}

struct EmailPreview: Sendable, Equatable, Identifiable {
    let id: String
    let threadId: String
    let senderName: String
    let senderEmail: String
    let subject: String
    let snippet: String
    let receivedAt: Date
    let accountEmail: String?

    var gmailWebURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "mail.google.com"
        components.path = "/mail/"
        if let accountEmail, !accountEmail.isEmpty {
            components.queryItems = [URLQueryItem(name: "authuser", value: accountEmail)]
        }
        components.fragment = "inbox/\(threadId)"
        return components.url ?? URL(string: "https://mail.google.com/mail/#inbox/\(threadId)")!
    }
}

enum GmailCheckError: LocalizedError, Sendable {
    case notConfigured
    case notSignedIn
    case sessionExpired(String)
    case oauthCancelled
    case oauthFailed(String)
    case invalidCredentialsFile(String)
    case networkError(String)
    case apiError(Int, String)
    case keychainError(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Google OAuth Client ID is not configured."
        case .notSignedIn:
            return "Not signed in to Google."
        case .sessionExpired(let detail):
            return "Google session expired. Please sign in again. (\(detail))"
        case .oauthCancelled:
            return "Google sign-in was cancelled."
        case .oauthFailed(let detail):
            return "Google sign-in failed: \(detail)"
        case .invalidCredentialsFile(let detail):
            return "Invalid Google credentials JSON: \(detail)"
        case .networkError(let detail):
            return "Network error: \(detail)"
        case .apiError(let code, let detail):
            return "Gmail API error (\(code)): \(detail)"
        case .keychainError(let status):
            return "Keychain error (\(status))."
        }
    }
}

enum EmailParsing {
    /// Parses an RFC 5322 `From` header like `"Alice Example <alice@example.com>"` into display name + email.
    static func parseSender(_ rawFrom: String) -> (name: String, email: String) {
        let trimmed = rawFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("Unknown Sender", "") }

        if let openAngle = trimmed.lastIndex(of: "<"),
           let closeAngle = trimmed.lastIndex(of: ">"),
           openAngle < closeAngle {
            let email = String(trimmed[trimmed.index(after: openAngle)..<closeAngle])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var name = String(trimmed[..<openAngle])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 {
                name = String(name.dropFirst().dropLast())
            }
            return (name.isEmpty ? email : name, email)
        }

        return (trimmed, trimmed)
    }

    /// Decodes common HTML entities returned by Gmail's `snippet` field.
    static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let namedEntities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&hellip;", "…"),
            ("&mdash;", "—"),
            ("&ndash;", "–")
        ]
        for (entity, replacement) in namedEntities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }

        // Decode numeric decimal (&#123;) and hex (&#x1F600;) character references.
        let pattern = #"&#(x[0-9A-Fa-f]+|[0-9]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return result
        }
        let nsRange = NSRange(result.startIndex..<result.endIndex, in: result)
        let matches = regex.matches(in: result, range: nsRange).reversed()
        for match in matches {
            guard let fullRange = Range(match.range, in: result),
                  let codeRange = Range(match.range(at: 1), in: result) else {
                continue
            }
            let codeStr = String(result[codeRange])
            let scalarValue: UInt32?
            if codeStr.hasPrefix("x") || codeStr.hasPrefix("X") {
                scalarValue = UInt32(codeStr.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(codeStr, radix: 10)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                result.replaceSubrange(fullRange, with: String(Character(scalar)))
            }
        }
        return result
    }
}
