# Google Drive (experimental)

File Manager can open My Drive in the normal folder view. To turn it on, go to
**Settings → Remote Storage → Google Drive (Experimental)**, then open
**Connect to Server → Google Drive**.

## Your own Google Cloud client

Each user signs in with their own Google Cloud OAuth client, the way rclone does.
That's because the app requests full Drive access, which Google treats as a
"restricted" permission. A shared client would need a paid yearly security audit
to work for the public. A private client in your own project needs neither an
audit nor approval from Google.

The in-app guide walks through the setup once. It takes about 10 minutes:

1. Create a Cloud project and enable the **Google Drive API**. It's free, with no billing.
2. Open **Google Auth Platform → Get started**:
   - Any app name and your email.
   - Audience **External**.
   - Leave the logo empty: a logo makes Google ask for verification.
3. Go to **Audience → Test users** and add your Gmail.
   - Leave the status at Testing.
   - In Testing, Google asks you to sign in again every 7 days.
4. Go to **Clients → + Create client** and choose **Desktop app**. Paste its
   **Client ID** and **Client secret** into the app.
5. Tap **Sign in with Google**:
   - Your browser opens; pick your account.
   - When Google shows "Google hasn't verified this app", tap **Continue**. That
     message is expected, because it's your own app.
   - Allow Drive access, then return to File Manager.

## How it works

- **Sign-in:** the sign-in page opens in the browser, which then redirects to
  a temporary server inside the app on `127.0.0.1`. The flow uses PKCE and a
  random `state` value. No Google Play Services are needed.
- **What's stored:**
  - The client ID.
  - The client secret and the refresh token, both encrypted with the Android Keystore.
  - Access tokens are only kept in memory and are renewed before they expire.
- **The client secret isn't confidential:** Google treats installed apps as public
  clients, so a Desktop-app secret isn't a real secret.
- **Sign-in expires:** "Google Drive sign-in expired" means the refresh token is
  no longer valid, for example after 7 days in Testing. Run the setup again, and
  the fields are already filled in.

## Behaviour notes

- **Delete** moves items to the Drive trash, where they can be restored for 30 days.
- **Google Docs / Sheets / Slides / Drawings** show as `.docx` / `.xlsx` /
  `.pptx` / `.png` and download as exports.
- **Forms, Sites and shortcuts** aren't listed.
- **One Google Drive at a time:** signing in again replaces the connection. The
  cached files stay for the same account and are deleted when you switch to
  another account.
- **Opened files** stay in the network file cache, which is LRU with a 500 MB
  default. To change the limit or clear the cache, go to
  **Settings → Remote Storage**.
- **Cost:** the Drive API is free. Only the user's own Drive storage counts
  against their quota.
