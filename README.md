# GmailCheck

A tiny, native macOS menubar notifier for Gmail written in pure Swift and AppKit with zero third-party dependencies.

## Features

- **Native macOS floating toast** when new unread mail arrives, showing sender, subject, and preview snippet.
- **One-click actions** directly on the toast: **Archive**, **Mark Read**, **Delete** (moves to Trash), and **Dismiss**.
- **Click the preview** to open the email directly in your default browser.
- **Menubar icon with unread count**:
  - **Left-click** when unread emails exist opens a native macOS popover listing all unread messages (with Archive, Mark Read, Delete, click-to-open, and an **Open Gmail** button at the top).
  - **Left-click** when there are no unread emails opens the context menu (with **Open Gmail**, **Check Now**, **Account & Settings…**, **Sign Out**, **Open at Login**, and **Quit**).
  - **Right-click** opens the context menu (Check Now, Open Gmail, Account & Settings, Sign Out, Open at Login, Quit).
- **Optional hidden icon**: turn on **Hide Icon When No Unread Mail** (context menu or settings window) to show the menubar icon only when there is unread mail, or when GmailCheck needs your attention. While it is hidden, open GmailCheck again to reach the settings.
- **Secure OAuth 2.0 (PKCE)** via your default browser, storing credentials and tokens in the **macOS Keychain**.

## Google OAuth 2.0 Setup (One-Time)

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create a free project (or reuse an existing one).
2. Enable the **Gmail API** (**APIs & Services → Library → Gmail API → Enable**).
3. Configure the **OAuth consent screen**:
   - Choose **External** (or **Internal** if using Google Workspace).
   - Add your Gmail address under **Test users** (for External apps in Testing mode).
4. Create credentials (**APIs & Services → Credentials → Create Credentials → OAuth client ID**):
   - Application type: **Desktop app**.
   - Click **Download JSON** (`credentials.json`).
5. Launch **GmailCheck**, click **Import credentials.json…**, and click **Sign in with Google**.

> **Note:** For personal `@gmail.com` accounts in Google Cloud's *Testing* publishing status, Google expires refresh tokens after 7 days; clicking **Re-authenticate** refreshes your session in a few seconds.

## Build & Run

Requires macOS 13+ and Swift 6 (Xcode Command Line Tools).

```sh
# Build tiny optimized GmailCheck.app bundle
make app

# Launch the app
make run

# Optional: copy to /Applications
make install

# Run unit tests
make test
```

## License

BSD 3-Clause License — see [LICENSE](LICENSE).
