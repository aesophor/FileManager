# File Manager

A file manager for Android, tuned for the Zinwa Q25 (a BlackBerry Q20 restomod: 720×720 screen, hardware keyboard). Fork of [NFile](https://github.com/Senzme/NFile).

| | | | |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/home.png" width="200"> | <img src="docs/screenshots/storage.png" width="200"> | <img src="docs/screenshots/folder.png" width="200"> | <img src="docs/screenshots/drawer.png" width="200"> |
| <img src="docs/screenshots/connect-to-server.png" width="200"> | <img src="docs/screenshots/multi-select.png" width="200"> | <img src="docs/screenshots/context-menu.png" width="200"> | <img src="docs/screenshots/storage-switcher.png" width="200"> |

## Features
- Internal storage, SD cards and USB drives
- Network storage: SMB, FTP / FTPS, SFTP, WebDAV, browsed like local folders
- Archives: ZIP (with AES password), RAR and 7z (via libarchive); create ZIP and 7z
- Recents and categories from MediaStore
- Built-in image, PDF and text viewers / editor
- Secure Vault (AES-256-GCM) and Recycle Bin
- Linux permissions shown and editable (root / Shizuku for restricted paths)

## Build
Requires Flutter 3.44.9 and JDK 21.

```sh
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm64
```

The APK is at `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`.

## License
GNU GPL v3
