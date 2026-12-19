import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

/// Parses Google Cloud Console downloaded Desktop OAuth JSON files (`installed` or `web`).
enum GoogleCredentialsParser {
    private struct FileEnvelope: Decodable {
        let installed: ClientBlock?
        let web: ClientBlock?
    }

    private struct ClientBlock: Decodable {
        let client_id: String
        let client_secret: String?
    }

    static func parse(data: Data) throws -> OAuthConfig {
        let envelope: FileEnvelope
        do {
            envelope = try JSONDecoder().decode(FileEnvelope.self, from: data)
        } catch {
            throw GmailCheckError.invalidCredentialsFile("Expected Google OAuth client JSON.")
        }
        guard let block = envelope.installed ?? envelope.web, !block.client_id.isEmpty else {
            throw GmailCheckError.invalidCredentialsFile("Missing 'installed.client_id' field.")
        }
        let secret = block.client_secret?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OAuthConfig(
            clientId: block.client_id.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: (secret?.isEmpty == false) ? secret : nil
        )
    }
}

/// Minimal single-shot loopback HTTP server bound strictly to 127.0.0.1 on an ephemeral port.
/// Using POSIX sockets on loopback avoids macOS Local Network privacy prompts.
private final class LoopbackCallbackServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var isClosed = false

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GmailCheckError.oauthFailed("Could not create local loopback socket.")
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            throw GmailCheckError.oauthFailed("Could not bind loopback callback listener.")
        }

        guard Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw GmailCheckError.oauthFailed("Could not listen on loopback socket.")
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(fd)
            throw GmailCheckError.oauthFailed("Could not determine loopback port.")
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    deinit {
        close()
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if !isClosed {
            isClosed = true
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }

    func waitForCallback(timeoutSeconds: Int = 180) async throws -> URLComponents {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { self.close() }
                    do {
                        let components = try self.acceptSingleRequest(timeoutSeconds: timeoutSeconds)
                        continuation.resume(returning: components)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.close()
        }
    }

    private func acceptSingleRequest(timeoutSeconds: Int) throws -> URLComponents {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))

        while true {
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            if remainingMs <= 0 {
                throw GmailCheckError.oauthFailed("Timed out waiting for browser sign-in.")
            }

            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let pollRes = Darwin.poll(&pfd, 1, min(remainingMs, 1000))
            if pollRes < 0 {
                if errno == EINTR { continue }
                throw GmailCheckError.oauthCancelled
            }
            if pollRes == 0 {
                lock.lock()
                let closed = isClosed
                lock.unlock()
                if closed { throw GmailCheckError.oauthCancelled }
                continue
            }
            if (pfd.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 {
                throw GmailCheckError.oauthCancelled
            }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                throw GmailCheckError.oauthCancelled
            }
            defer { Darwin.close(clientFD) }

            var buffer = [UInt8](repeating: 0, count: 8192)
            let bytesRead = Darwin.read(clientFD, &buffer, buffer.count)
            guard bytesRead > 0 else { continue }

            let requestText = String(decoding: buffer[0..<bytesRead], as: UTF8.self)
            guard let firstLine = requestText.components(separatedBy: "\r\n").first else { continue }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else { continue }
            let target = String(parts[1])

            // Ignore automatic browser /favicon.ico requests and keep waiting.
            if target.hasPrefix("/favicon.ico") {
                Self.sendHTTP(fd: clientFD, status: "404 Not Found", body: "")
                continue
            }

            guard let components = URLComponents(string: "http://127.0.0.1:\(port)\(target)") else {
                Self.sendHTTP(fd: clientFD, status: "400 Bad Request", body: "Invalid OAuth callback.")
                throw GmailCheckError.oauthFailed("Malformed OAuth redirect URL.")
            }

            let hasError = components.queryItems?.contains(where: { $0.name == "error" }) == true
            let html: String
            if hasError {
                html = """
                <!doctype html><html><head><meta charset="utf-8"><title>GmailCheck</title>
                <style>body{font-family:-apple-system,system-ui,sans-serif;text-align:center;padding:64px;color:#1d1d1f;background:#f5f5f7}@media(prefers-color-scheme:dark){body{color:#f5f5f7;background:#1c1c1e}}</style>
                </head><body><h2>Sign-in was cancelled</h2><p>You can close this tab and return to GmailCheck.</p></body></html>
                """
            } else {
                html = """
                <!doctype html><html><head><meta charset="utf-8"><title>GmailCheck</title>
                <style>body{font-family:-apple-system,system-ui,sans-serif;text-align:center;padding:64px;color:#1d1d1f;background:#f5f5f7}@media(prefers-color-scheme:dark){body{color:#f5f5f7;background:#1c1c1e}}</style>
                </head><body><h2>Signed in to GmailCheck</h2><p>You can close this browser tab now.</p></body></html>
                """
            }
            Self.sendHTTP(fd: clientFD, status: "200 OK", body: html)
            return components
        }
    }

    private static func sendHTTP(fd: Int32, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let sent = Darwin.write(fd, base.advanced(by: totalSent), payload.count - totalSent)
                if sent <= 0 { break }
                totalSent += sent
            }
        }
    }
}

/// Manages Google OAuth 2.0 PKCE authentication, token storage, and automatic refresh.
actor OAuthManager {
    private static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let gmailScope = "https://www.googleapis.com/auth/gmail.modify"

    private let keychain: KeychainStore
    private let urlSession: URLSession
    private var session: StoredSession?
    private var activeLoopback: LoopbackCallbackServer?

    init(keychain: KeychainStore = KeychainStore(), urlSession: URLSession = .shared) {
        self.keychain = keychain
        self.urlSession = urlSession
        self.session = try? keychain.loadSession()
    }

    var currentConfig: OAuthConfig? {
        session?.config
    }

    var isSignedIn: Bool {
        session?.tokens != nil
    }

    var userEmail: String? {
        session?.tokens?.userEmail
    }

    func updateConfig(_ config: OAuthConfig) throws {
        let trimmedId = config.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = config.clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = OAuthConfig(
            clientId: trimmedId,
            clientSecret: (trimmedSecret?.isEmpty == false) ? trimmedSecret : nil
        )
        let existingTokens = (session?.config == normalized) ? session?.tokens : nil
        let updated = StoredSession(config: normalized, tokens: existingTokens)
        try keychain.saveSession(updated)
        session = updated
    }

    func updateUserEmail(_ email: String) {
        guard var current = session, var tokens = current.tokens else { return }
        if tokens.userEmail == email { return }
        tokens.userEmail = email
        current.tokens = tokens
        session = current
        try? keychain.saveSession(current)
    }

    func signOut(keepConfig: Bool = true) throws {
        activeLoopback?.close()
        activeLoopback = nil
        if keepConfig, let config = session?.config {
            let updated = StoredSession(config: config, tokens: nil)
            try keychain.saveSession(updated)
            session = updated
        } else {
            try keychain.deleteSession()
            session = nil
        }
    }

    func cancelOngoingSignIn() {
        activeLoopback?.close()
        activeLoopback = nil
    }

    /// Launches the default browser for Google PKCE sign-in and stores the resulting tokens in Keychain.
    func signIn() async throws -> OAuthTokens {
        guard let config = session?.config, !config.clientId.isEmpty else {
            throw GmailCheckError.notConfigured
        }

        activeLoopback?.close()
        let server = try LoopbackCallbackServer()
        activeLoopback = server
        defer {
            server.close()
            if activeLoopback === server {
                activeLoopback = nil
            }
        }

        let redirectURI = "http://127.0.0.1:\(server.port)"
        let codeVerifier = Self.randomURLSafeString(byteCount: 48)
        let codeChallenge = Self.pkceChallenge(for: codeVerifier)
        let state = Self.randomURLSafeString(byteCount: 24)

        var components = URLComponents(string: Self.authEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.gmailScope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]

        guard let authURL = components.url else {
            throw GmailCheckError.oauthFailed("Failed to construct Google authorization URL.")
        }

        let opened = await MainActor.run {
            NSWorkspace.shared.open(authURL)
        }
        guard opened else {
            throw GmailCheckError.oauthFailed("Could not open your default browser.")
        }

        let callback = try await server.waitForCallback()
        let query = Dictionary(
            uniqueKeysWithValues: (callback.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            }
        )

        if let error = query["error"] {
            if error == "access_denied" {
                throw GmailCheckError.oauthCancelled
            }
            throw GmailCheckError.oauthFailed(error)
        }
        guard query["state"] == state else {
            throw GmailCheckError.oauthFailed("OAuth state mismatch.")
        }
        guard let code = query["code"], !code.isEmpty else {
            throw GmailCheckError.oauthFailed("Missing authorization code in callback.")
        }

        var params: [String: String] = [
            "client_id": config.clientId,
            "code": code,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }

        let tokenResponse = try await requestToken(params: params)
        let tokens = OAuthTokens(
            accessToken: tokenResponse.access_token,
            refreshToken: tokenResponse.refresh_token,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokenResponse.expires_in)),
            userEmail: nil
        )
        let updated = StoredSession(config: config, tokens: tokens)
        try keychain.saveSession(updated)
        session = updated
        return tokens
    }

    /// Returns a valid access token, automatically refreshing via the Keychain refresh token when needed.
    func validAccessToken() async throws -> String {
        guard let current = session else {
            throw GmailCheckError.notConfigured
        }
        guard let tokens = current.tokens else {
            throw GmailCheckError.notSignedIn
        }
        if !tokens.isExpiredOrExpiringSoon {
            return tokens.accessToken
        }
        return try await refreshAccessToken()
    }

    func refreshAccessToken() async throws -> String {
        guard var current = session else {
            throw GmailCheckError.notConfigured
        }
        guard let tokens = current.tokens else {
            throw GmailCheckError.notSignedIn
        }
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            throw GmailCheckError.sessionExpired("No refresh token stored.")
        }

        var params: [String: String] = [
            "client_id": current.config.clientId,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        if let secret = current.config.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }

        do {
            let response = try await requestToken(params: params)
            let updatedTokens = OAuthTokens(
                accessToken: response.access_token,
                refreshToken: response.refresh_token ?? refreshToken,
                expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in)),
                userEmail: tokens.userEmail
            )
            current.tokens = updatedTokens
            try keychain.saveSession(current)
            session = current
            return updatedTokens.accessToken
        } catch let error as GmailCheckError {
            if case .sessionExpired = error {
                // Clear stale tokens so UI reflects signed-out state while preserving Client ID.
                current.tokens = nil
                try? keychain.saveSession(current)
                session = current
            }
            throw error
        }
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let token_type: String?
    }

    private struct TokenErrorResponse: Decodable {
        let error: String?
        let error_description: String?
    }

    private func requestToken(params: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: Self.tokenEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncoded(params)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw GmailCheckError.networkError(error.localizedDescription)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(statusCode) {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        }

        let errBody = try? JSONDecoder().decode(TokenErrorResponse.self, from: data)
        let errCode = errBody?.error ?? "http_\(statusCode)"
        let detail = errBody?.error_description ?? errCode
        if errCode == "invalid_grant" {
            throw GmailCheckError.sessionExpired(detail)
        }
        throw GmailCheckError.oauthFailed(detail)
    }

    static func pkceChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URLEncode(Data(bytes))
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formURLEncoded(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = params.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }
}
