# Remote File Cache

Opening a network file (SMB, FTP, SFTP, WebDAV, Google Drive) downloads it to the
phone as a **local cache file**. The cache keeps it, so the next open is instant,
and edits to it are uploaded back. Settings: **Settings › Remote File Cache**.
Code: `lib/providers/file_manager_provider.dart`.

## Data

**Local cache files**: `remote_cache/<connection id>/<folder key>[-n]/<name>`
- `folder key` = first 16 hex digits of SHA-1(connection id + "\n" + remote folder).
- `-n` is a spare slot, used when the normal one holds another remote file's local cache file.

**Records**: `remote_cache_versions.json`, the source of truth, one entry per local cache file:

```json
"…/89e3…/b.txt":    {"o": "/@remote/1796…/rn/b.txt", "s": 21, "m": 1796814971000, "ls": 21, "lm": 1796814971000}
"…/89e3…/a.txt":    {"o": "/@remote/1796…/rn/b.txt", "s": 14, "m": 1767369600000, "ls": 14, "lm": 1767369600000, "x": 1}
"…/5f2c…/game.iso": {"o": "/@remote/1733…/ps2/game.iso", "s": 4294967296, "m": …, "ls": …, "lm": …, "i": "1AbC…", "h": "9e10…"}
```

| Field | Meaning |
|---|---|
| `o` | Remote path |
| `s` `m` | Server size / modified time at download (or last upload) |
| `ls` `lm` | The local cache file's size / time then (differs now = edited) |
| `u` | An upload was cut short (server copy may be incomplete) |
| `x` | Superseded: a newer local cache file of the same remote file is in use |
| `i` `h` | Google Drive file ID / MD5 at download |

**In memory only** (derived):

| Name | Holds |
|---|---|
| `_remoteToLocalMap` | remote path → local cache file (built from the records; superseded ones skipped) |
| `_cachedRemote` | remote paths shown with ✓ (current version), set at each folder listing |

## Current or not

A local cache file is current if its size and modified time (within 2 s) match the
listing (SMB, FTP, SFTP, WebDAV).

Google Drive changes the time on a rename, so it compares content instead:

1. You open a file: it downloads, and its record is saved with the MD5 Drive reported (`h`) and its Drive file ID (`i`).
2. Later the folder is listed: Drive sends each child's MD5 and ID.
3. For files that have a record, the app compares:
   - ID (`i`) finds the right record, even if the file was renamed or moved.
   - MD5 (`h`) says whether the content is unchanged. If it matches, the file is still current (✓), and the app accepts Drive's new mtime.

Files you never opened have no record, so a listing just shows them with no ✓.

In short: the ID says it's the same file, and the MD5 says it has the same content.

Old records without `h` are hashed if ≤ 64 MB; larger ones are downloaded again.

Google Docs, Sheets and Slides have no MD5, and Drive lists their size on Drive, not
the size of the exported file (`.docx`, `.xlsx`, `.pptx`). They are current while the
listing still shows the same ID (`i`), and the size (`s`) and time (`m`) recorded at
download. Renaming or moving one in the app gives it a new time on Drive; the
record takes that time (from Drive's reply) if it was current before.

## Edits

Uploaded on resume, at startup, before reopening, and on the editor's Save.
- If the server's file changed since the download, the edit goes up as
  `name (edited on phone).ext` instead of overwriting it.
- Edits that can't be uploaded are listed in **Unsent Changes**, where you can
  Upload now, Save a copy, or Discard.

## Renames

| Case | What happens |
|---|---|
| **In the app** | Records under the old path get the new `o`; the local cache file stays (an app may have it open). Reopened under a new name: copied to the new name's slot (≤ 64 MB) or moved (larger); the old one gets `x`. Uploads wait for the rename, so an edit never goes to the old path |
| **Elsewhere, Google Drive** | At listing, a file whose ID matches `i` takes over the record; ✓ stays if `h` matches. Old records without `i` are matched by size + MD5. An edit whose file moved follows it by ID (`pathOfId`). Never followed into the Trash |
| **Elsewhere, SMB/FTP/SFTP/WebDAV** | No stable ID: the file downloads again. An unsent edit goes to the old name, or to Unsent Changes if its folder is gone |
| **New file under an old name** | Its slot holds the renamed file's local cache file, so it goes to `<key>-2/` instead; nothing is written over |
| **Renamed over an existing file** | The replaced file's records get `x` and `s = -1`, so an unsent edit goes up as "(edited on phone)" |

When a new record is written, older records for the same remote file get `x`. The
cache uses only the newest one, but an edit saved to an older one is still uploaded.

## Cleanup

Least recently used first. Deleted:
- files past **Cache Size** or **Retention Period**;
- superseded files unused for a day;
- files of types turned off in **Storage Types**, and all files while the cache
  is off (except the one being opened);
- old staging folders and folders of removed connections.

Never deleted: unsent edits, the file being opened, and downloads in progress.
A deleted file's record goes with it. Android folders (SAF) are never cached.
