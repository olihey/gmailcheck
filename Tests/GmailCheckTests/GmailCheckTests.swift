import Foundation
import Testing
@testable import GmailCheck

@Test func senderParsingHandlesDisplayNameAndQuotedName() {
    let simple = EmailParsing.parseSender("Alice Smith <alice@example.com>")
    #expect(simple.name == "Alice Smith")
    #expect(simple.email == "alice@example.com")

    let quoted = EmailParsing.parseSender("\"Bob, Jr.\" <bob@example.com>")
    #expect(quoted.name == "Bob, Jr.")
    #expect(quoted.email == "bob@example.com")

    let bare = EmailParsing.parseSender("noreply@example.com")
    #expect(bare.name == "noreply@example.com")
    #expect(bare.email == "noreply@example.com")
}

@Test func htmlEntityDecodingCoversNamedAndNumericEntities() {
    let raw = "Tom &amp; Jerry &#39;hello&#39; &quot;world&quot; &#x2014; &#65;"
    let decoded = EmailParsing.decodeHTMLEntities(raw)
    #expect(decoded == "Tom & Jerry 'hello' \"world\" — A")
}

@Test func gmailWebURLIncludesAccountAndThreadId() {
    let mail = EmailPreview(
        id: "msg123",
        threadId: "thr456",
        senderName: "Alice",
        senderEmail: "alice@example.com",
        subject: "Hi",
        snippet: "Hello",
        receivedAt: Date(),
        accountEmail: "me@gmail.com"
    )
    #expect(mail.gmailWebURL.absoluteString == "https://mail.google.com/mail/?authuser=me@gmail.com#inbox/thr456")
}

@Test func pkceChallengeMatchesRFC7636Vector() {
    // RFC 7636 Appendix B test vector
    let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    let expected = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
    #expect(OAuthManager.pkceChallenge(for: verifier) == expected)
}

@Test func googleCredentialsParserReadsInstalledDesktopJSON() throws {
    let json = """
    {
      "installed": {
        "client_id": "12345.apps.googleusercontent.com",
        "client_secret": "GOCSPX-secret"
      }
    }
    """
    let config = try GoogleCredentialsParser.parse(data: Data(json.utf8))
    #expect(config.clientId == "12345.apps.googleusercontent.com")
    #expect(config.clientSecret == "GOCSPX-secret")
}

@Test func iconHidesOnlyWhenEnabledAndInboxHasNoUnreadMail() {
    let empty = MailMonitor.State.active(email: "me@gmail.com", unreadCount: 0)
    let unread = MailMonitor.State.active(email: "me@gmail.com", unreadCount: 2)

    #expect(!StatusBarController.shouldShowIcon(for: empty, hidesWhenNoMail: true))
    #expect(StatusBarController.shouldShowIcon(for: empty, hidesWhenNoMail: false))
    #expect(StatusBarController.shouldShowIcon(for: unread, hidesWhenNoMail: true))

    for state in [MailMonitor.State.signedOut, .syncing, .error("offline")] {
        #expect(StatusBarController.shouldShowIcon(for: state, hidesWhenNoMail: true))
    }
}
