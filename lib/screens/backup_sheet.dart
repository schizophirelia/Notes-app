import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

import '../data/backup.dart';
import '../data/local_store.dart';
import '../widgets/app_icons.dart';
import 'notebook_dialogs.dart';
import '../errors.dart';

/// Back up the whole library to Google Drive (or anywhere), or restore it.
Future<void> showBackupSheet(BuildContext context, LocalStore store) {
  final backup = Backup(store);
  Future<void> run(BuildContext ctx, Future<void> Function() job) async {
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
          content: Row(children: [CircularProgressIndicator(), SizedBox(width: 20), Text('Working…')])),
    );
    try {
      await job();
    } catch (e) {
      if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(plainError(e))));
    } finally {
      if (ctx.mounted) Navigator.of(ctx).pop();
    }
  }

  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Backup & restore', style: Theme.of(ctx).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          'Your notes live on this device. A backup puts every notebook, PDF, picture and folder in one file. '
          'Save it to Google Drive, and you can restore it on a new tablet.',
          style: TextStyle(color: context.pal.muted),
        ),
        const SizedBox(height: 18),
        ListTile(
          leading: Icon(AppIcons.backup),
          title: const Text('Save backup to Google Drive or files'),
          subtitle: const Text('Pick "Drive" in the save window'),
          onTap: () => run(ctx, () async {
            final bytes = await backup.create();
            if (ctx.mounted) await saveBytes(ctx, bytes, Backup.fileName(), 'application/zip');
          }),
        ),
        ListTile(
          leading: Icon(AppIcons.share),
          title: const Text('Share backup'),
          subtitle: const Text('Send it to the Drive app, email or another device'),
          onTap: () => run(ctx, () async {
            final bytes = await backup.create();
            await shareBytes(bytes, Backup.fileName(), 'application/zip');
          }),
        ),
        ListTile(
          leading: Icon(AppIcons.restore),
          title: const Text('Restore from a backup'),
          subtitle: const Text('Adds the backup\'s notebooks; same notebooks are replaced'),
          onTap: () async {
            final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
            final f = files.isEmpty ? null : files.first;
            if (f == null || !ctx.mounted) return;
            await run(ctx, () async {
              final n = await backup.restore(await f.readAsBytes());
              if (ctx.mounted) {
                ScaffoldMessenger.of(ctx)
                    .showSnackBar(SnackBar(content: Text('Restored $n notebook${n == 1 ? '' : 's'}.')));
              }
            });
          },
        ),
        const SizedBox(height: 6),
        Text(
          'Android also copies the app\'s data to your Google account backup automatically (up to 25 MB).',
          style: TextStyle(fontSize: 12, color: context.pal.faint),
        ),
      ]),
    ),
  );
}
