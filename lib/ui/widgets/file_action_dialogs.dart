import 'package:flutter/material.dart';

import '../../services/archive_names.dart';
import '../../services/recycle_bin_service.dart';
import 'dialog_header.dart';
import '../../services/remote/google_drive_client.dart';
import '../../services/remote/remote_paths.dart';

class FileActionDialogs {
  /// Text for a delete confirmation, matching what will actually happen:
  /// local items go to the app's Recycle Bin when it's on; network items are
  /// deleted on the server (only the server's own recycle bin, e.g. Synology's
  /// #recycle, can bring them back, and the app can't tell if it has one).
  static String deleteMessage(Iterable<String> paths) {
    final n = paths.length;
    final what = n == 1 ? 'this item' : '$n items';
    bool drive(String path) => RemotePaths.connectionFor(path)?.type == 'GDrive';
    bool inTrash(String path) => drive(path) && GoogleDriveClient.isTrashPath(RemotePaths.remotePath(path));
    if (paths.isNotEmpty && paths.every(inTrash)) {
      return 'Delete $what from Google Drive for good? This cannot be undone.';
    }
    if (paths.isNotEmpty && paths.every((path) => drive(path) && !inTrash(path))) {
      return 'Move $what to the Google Drive Trash? You can restore ${n == 1 ? 'it' : 'them'} '
          'from the ${GoogleDriveClient.trashName} folder for 30 days.';
    }
    if (paths.any(RemotePaths.isRemote)) {
      return 'Delete $what on the server? The app can\'t restore network files; '
          'only the server\'s own recycle bin can, if it has one.';
    }
    if (RecycleBinService.isEnabled()) {
      return 'Move $what to the Recycle Bin? You can restore ${n == 1 ? 'it' : 'them'} from there.';
    }
    return 'Delete $what permanently? This cannot be undone.';
  }

  static Future<String?> showTextInputDialog(
    BuildContext context, {
    required String title,
    required String hint,
    String initialValue = '',
    required String actionText,
  }) async {
    // Select the name without its extension ("[hi].pdf"), cursor at its end,
    // so typing replaces the name but keeps the type
    final controller = TextEditingController(text: initialValue)
      ..selection = TextSelection(baseOffset: 0, extentOffset: nameStemLength(initialValue));
    
    return showDialog<String>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(title),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          content: TextField(
            controller: controller,
            decoration: InputDecoration(
              hintText: hint,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Theme.of(context).colorScheme.primary,
                  width: 2,
                ),
              ),
            ),
            autofocus: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(actionText),
            ),
          ],
        );
      },
    );
  }

  static Future<bool> showConfirmDialog(
    BuildContext context, {
    required String title,
    required String content,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          // The message as the title's subtitle, like the other dialogs
          title: DialogHeader(title: title, subtitle: content, subtitleMaxLines: null),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    return result ?? false;
  }

  static Future<void> showWarningDialog(
    BuildContext context, {
    required String title,
    required String content,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          // The message as the title's subtitle, like the other dialogs
          title: DialogHeader(title: title, subtitle: content, subtitleMaxLines: null),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );
  }
}
