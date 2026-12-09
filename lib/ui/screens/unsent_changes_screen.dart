import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../providers/file_manager_provider.dart';
import '../../services/remote/remote_paths.dart';
import '../widgets/dialog_header.dart';
import '../widgets/nfile_icon.dart';

/// Settings › Remote File Cache › Unsent Changes: edits to network files that
/// aren't on the server yet (offline, or the file / its folder is gone there),
/// with what can be done about each.
class UnsentChangesScreen extends StatefulWidget {
  const UnsentChangesScreen({super.key});

  @override
  State<UnsentChangesScreen> createState() => _UnsentChangesScreenState();
}

class _UnsentChangesScreenState extends State<UnsentChangesScreen> {
  late Future<List<UnsentEdit>> _edits;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _edits = context.read<FileManagerProvider>().unsentEdits();
  }

  void _reload() => setState(() => _edits = context.read<FileManagerProvider>().unsentEdits());

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(UnsentEdit e, Future<void> Function() action) async {
    setState(() => _busy.add(e.local));
    try {
      await action();
    } finally {
      if (mounted) {
        _busy.remove(e.local);
        _reload();
      }
    }
  }

  Future<void> _retry(UnsentEdit e) => _run(e, () async {
        try {
          await context.read<FileManagerProvider>().retryUnsent(e.local);
          _say('Uploaded "${p.basename(e.remotePath)}"');
        } catch (err) {
          _say('Still can\'t upload: ${err.toString().replaceFirst('Exception: ', '')}');
        }
      });

  Future<void> _save(UnsentEdit e) => _run(e, () async {
        try {
          final dest = await context.read<FileManagerProvider>().saveUnsentToPhone(e.local);
          _say('Saved to $dest');
        } catch (err) {
          _say('Could not save it: $err');
        }
      });

  Future<void> _discard(UnsentEdit e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: DialogHeader(
          title: 'Discard changes?',
          subtitle: e.partial
              ? 'An upload of your changes to "${p.basename(e.remotePath)}" was cut short: the file on the '
                  'server is incomplete, and these changes are the only full version. Save a copy first '
                  '(Save a copy to Download), or Upload now.'
              : 'Your changes to "${p.basename(e.remotePath)}" will be deleted from this phone. '
                  'The file on the server stays as it is.',
          subtitleMaxLines: null,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: Text(e.partial ? 'Discard anyway' : 'Discard'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(e, () => context.read<FileManagerProvider>().discardUnsent(e.local));
  }

  static String _when(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Unsent Changes'),
        leading: IconButton(icon: const NfileIcon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
      ),
      body: SafeArea(
        child: FutureBuilder<List<UnsentEdit>>(
          future: _edits,
          builder: (context, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final edits = snap.data!;
            if (edits.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('All your changes are on the servers',
                      style: theme.textTheme.bodyLarge, textAlign: TextAlign.center),
                ),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: edits.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final e = edits[i];
                final busy = _busy.contains(e.local);
                return ListTile(
                  leading: const Icon(Icons.cloud_off_outlined),
                  title: Text(p.basename(e.remotePath), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    '${RemotePaths.display(p.dirname(e.remotePath))}\n'
                    'Saved ${_when(e.saved)}${e.partial ? ' · server copy incomplete' : ''}'
                    '${e.stranded ? ' · can\'t be uploaded: its connection was removed or changed by a settings restore' : ''}'
                    '${e.error != null ? ' · ${e.error}' : ''}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  trailing: busy
                      ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                      : PopupMenuButton<String>(
                          tooltip: 'Actions',
                          onSelected: (v) => switch (v) {
                            'retry' => _retry(e),
                            'save' => _save(e),
                            _ => _discard(e),
                          },
                          itemBuilder: (_) => [
                            if (!e.stranded) const PopupMenuItem(value: 'retry', child: Text('Upload now')),
                            const PopupMenuItem(value: 'save', child: Text('Save a copy to Download')),
                            const PopupMenuItem(value: 'discard', child: Text('Discard changes')),
                          ],
                        ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
