import 'dart:io';

import 'package:path/path.dart' as p;

/// Archive extensions, compound ones first so "a.tar.gz" loses ".tar.gz",
/// not just ".gz".
const _archiveExtensions = [
  '.tar.gz', '.tar.bz2', '.tar.xz', '.tar.lz4', '.tar.zst', '.tar.zstd',
  '.tgz', '.tbz2', '.txz', '.zip', '.7z', '.rar', '.tar', '.gz', '.bz2', '.xz', '.lz4', '.zst',
];

/// "backup.zip" -> "backup", "logs.tar.gz" -> "logs"; other names unchanged.
/// Keeps the name if nothing would be left (".zip" stays ".zip").
String stripArchiveExtension(String name) {
  final lower = name.toLowerCase();
  for (final ext in _archiveExtensions) {
    if (lower.endsWith(ext) && name.length > ext.length) {
      return name.substring(0, name.length - ext.length);
    }
  }
  return name;
}

/// Suggested archive name for [path]: "photos" for a folder (dots kept),
/// "report" for report.pdf, "logs" for logs.tar.gz.
String archiveBaseName(String path) {
  final base = p.basename(path);
  if (FileSystemEntity.isDirectorySync(path)) return base;
  final stripped = stripArchiveExtension(base);
  return stripped != base ? stripped : p.basenameWithoutExtension(path);
}
