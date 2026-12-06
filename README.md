# File Manager

The ultimate file manager for Android. Fork of [NFile](https://github.com/Senzme/NFile).

| | | | |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/home.png" width="200"> | <img src="docs/screenshots/storage.png" width="200"> | <img src="docs/screenshots/folder.png" width="200"> | <img src="docs/screenshots/drawer.png" width="200"> |
| <img src="docs/screenshots/connect-to-server.png" width="200"> | <img src="docs/screenshots/multi-select.png" width="200"> | <img src="docs/screenshots/context-menu.png" width="200"> | <img src="docs/screenshots/storage-switcher.png" width="200"> |

## Features
- Local storage: internal storage, SD cards, USB drives and SAF folders
- Remote storage: SMB, FTP / FTPS, SFTP, WebDAV and Google Drive, browsed like local folders
- Remote Storage Cache: opened remote files are cached; edits made on the phone upload back to the server
- Background operations: copy, move, compress, extract and uploads can be hidden, with progress in a notification and in each storage's ⇅ operations list
- Archives (native, via libarchive): open ZIP, RAR, 7z and TAR; create ZIP (AES-256 password), 7z, TAR, TAR.GZ, TAR.BZ2, TAR.LZ4 and TAR.ZSTD
- Recents and categories from MediaStore
- Built-in image, PDF and text viewers / editor
- Secure Vault (AES-256-GCM) and Recycle Bin
- Linux permissions shown and editable (root / Shizuku for restricted paths)

Google Drive needs your own Google Cloud OAuth client: see [docs/google-drive.md](docs/google-drive.md).

## Build
Requires Flutter 3.44.9 and JDK 21.

```sh
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm64
```

The APK is at `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`.

## License
GNU GPL v3
