import 'dart:io';

class FileItemModel {
  final FileSystemEntity entity;
  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final DateTime modified;
  /// st_mode permission bits (0 when unknown: remote, root listings, ...).
  final int mode;

  FileItemModel({
    required this.entity,
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.modified,
    this.mode = 0,
  });

  factory FileItemModel.fromEntity(FileSystemEntity entity) {
    try {
      final stat = entity.statSync();
      return FileItemModel(
        entity: entity,
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        isDirectory: entity is Directory,
        size: stat.size,
        modified: stat.modified,
        mode: stat.mode,
      );
    } catch (_) {
      return FileItemModel(
        entity: entity,
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        isDirectory: entity is Directory,
        size: 0,
        modified: DateTime.fromMillisecondsSinceEpoch(0),
      );
    }
  }

  static Future<FileItemModel> fromEntityAsync(FileSystemEntity entity) async {
    try {
      final stat = await entity.stat();
      return FileItemModel(
        entity: entity,
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        isDirectory: entity is Directory,
        size: stat.size,
        modified: stat.modified,
        mode: stat.mode,
      );
    } catch (_) {
      return FileItemModel(
        entity: entity,
        name: entity.path.split(Platform.pathSeparator).last,
        path: entity.path,
        isDirectory: entity is Directory,
        size: 0,
        modified: DateTime.fromMillisecondsSinceEpoch(0),
      );
    }
  }

  factory FileItemModel.fromCustom({
    required String path,
    required bool isDirectory,
    required int size,
    required DateTime modified,
    int mode = 0,
  }) {
    final entity = isDirectory ? Directory(path) : File(path);
    return FileItemModel(
      entity: entity,
      name: path.split(Platform.pathSeparator).last,
      path: path,
      isDirectory: isDirectory,
      size: size,
      modified: modified,
      mode: mode,
    );
  }

  FileItemModel withMode(int newMode) => FileItemModel(
        entity: entity,
        name: name,
        path: path,
        isDirectory: isDirectory,
        size: size,
        modified: modified,
        mode: newMode,
      );

  /// "drwxrwx--x" style permissions; null when unknown.
  String? get permissions => mode == 0 ? null : modeString(mode, isDirectory: isDirectory);

  /// ls -l style string for [mode]: type char + rwx for owner / group / others,
  /// with setuid / setgid as s|S in the owner / group x slot and sticky as t|T in
  /// the others x slot (lowercase when x is also set).
  static String modeString(int mode, {required bool isDirectory}) {
    String triad(int shift, int specialBit, String special) {
      final r = (mode >> (shift + 2)) & 1 == 1 ? 'r' : '-';
      final w = (mode >> (shift + 1)) & 1 == 1 ? 'w' : '-';
      final x = (mode >> shift) & 1 == 1;
      final s = mode & specialBit != 0;
      final xc = s ? (x ? special : special.toUpperCase()) : (x ? 'x' : '-');
      return '$r$w$xc';
    }

    return '${isDirectory ? 'd' : '-'}'
        '${triad(6, 0x800, 's')}' // 04000 setuid
        '${triad(3, 0x400, 's')}' // 02000 setgid
        '${triad(0, 0x200, 't')}'; // 01000 sticky
  }

  /// "drwxrws--- (2770)" for the Info dialog; the leading digit only when a
  /// special bit is set.
  static String modeWithOctal(int mode, {required bool isDirectory}) {
    final bits = mode & 0xfff;
    final octal = bits.toRadixString(8).padLeft(bits > 0x1ff ? 4 : 3, '0');
    return '${modeString(mode, isDirectory: isDirectory)} ($octal)';
  }

  bool get isHidden => name.startsWith('.') && name != '.' && name != '..';
}
