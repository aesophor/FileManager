# Google Drive (experimental)

File Manager can open My Drive in the normal folder view. To turn it on, go to
**Settings → Remote Storage → Google Drive (Experimental)**, then open
**Connect to Server → GDrive**.

Sign-in goes through Google Play Services, so the phone needs them. The app
gets Drive access tokens by account email. It never sees a password, and it
has no client secret.

## Why a fork needs its own Google Cloud project

The OAuth clients built into `lib/services/remote/google_drive_client.dart`
belong to the upstream project, and Google ties them to three things:

1. The package name `dev.aesophor.filemanager`.
2. The SHA-1 of the key that signs the release APK.
3. The project's list of test users. The project stays in **Testing**, so only
   those accounts can sign in.

A build signed with another key, or a Google account that isn't on that list,
can't sign in. When that happens, the app shows "This build can't use Google
Drive" or "Access not granted".

## Setting up your own project (about 10 minutes)

1. Open <https://console.cloud.google.com> and create or pick a project.
   - Go to **APIs & Services → + Enable APIs and Services**.
   - Search for **Google Drive API** and click **Enable**.
2. Open <https://console.cloud.google.com/auth/overview> and click **Get started**:
   - **App Information:** an app name, and your email as the user support email.
   - **Audience:** **External**.
   - **Contact Information:** your email.
   - **Finish:** accept the policy, click **Continue**, then **Create**.
   - Leave the logo and the authorized domains empty. A logo makes Google
     require verification, and an empty domain row fails with "Invalid domain".
3. In the left sidebar, open **Audience**:
   - Leave **Publishing status** at **Testing**.
   - Under **Test users**, click **+ Add users** and add every Gmail account that
     should be able to sign in.
   - Publishing would also need a homepage URL and a privacy policy URL.
   - The cost of staying in Testing: Google asks each user to approve access
     again every 7 days.
4. In the left sidebar, open **Clients → + Create client → Android**:
   - **Package name:** your `applicationId` (see `android/app/build.gradle.kts`).
   - **SHA-1:** the SHA-1 of your release signing key. To get it, run:
     `keytool -list -v -keystore <your.keystore> -alias <alias>`
5. Still under **Clients**, click **+ Create client → Web application**:
   - Leave every field empty and click **Create**.
   - Copy the **Client ID**. Android sign-in needs it as the "server client ID".
6. Put that Web client ID into `_serverClientId` in
   `lib/services/remote/google_drive_client.dart`. The Android client from step 4
   isn't referenced in code: Google matches it by package name and SHA-1.

## Cost

The Drive API is free, and creating the project doesn't need billing. Only the
user's own Drive storage counts against their quota.

## Behaviour notes

- **Delete** moves items to the Drive trash, where they can be restored for 30 days.
- **Google Docs / Sheets / Slides / Drawings** show as `.docx` / `.xlsx` /
  `.pptx` / `.png` and download as exports.
- **Forms, Sites and shortcuts** aren't listed.
- **One Google Drive at a time:** signing in with another account replaces the
  current connection.
- **Opened files** stay in the network file cache, which is LRU with a 500 MB
  default. To change the limit, go to **Settings → Remote Storage → Network File Cache**.
