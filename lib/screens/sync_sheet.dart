import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/local_store.dart';
import '../sync/drive_api.dart';
import '../sync/drive_sync.dart';
import '../sync/google_auth.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';
import '../errors.dart';

/// Syncs by itself when auto-sync is on: after a notebook closes, when the app
/// opens or goes to the background, and every minute in between to pick up
/// what was changed on the website. Errors are kept for the settings dialog.
class AutoSync {
  static Timer? _timer;
  static String? lastError;

  /// Off under `flutter test`, so widget tests don't leave timers behind.
  static bool active = !Platform.environment.containsKey('FLUTTER_TEST');

  static void kick(LocalStore store, {Duration delay = const Duration(seconds: 3)}) {
    if (!active || !GoogleAuth.instance.configured) return;
    _timer?.cancel();
    _timer = Timer(delay, () => _go(store));
  }

  static Timer? _watch;

  /// Looks for changes from the website every minute, until [unwatch].
  static void watch(LocalStore store) {
    if (!active || !GoogleAuth.instance.configured) return;
    _watch?.cancel();
    _watch = Timer.periodic(const Duration(minutes: 1), (_) => _go(store, quiet: true));
  }

  static void unwatch() {
    _watch?.cancel();
    _watch = null;
  }

  static Future<void> _go(LocalStore store, {bool quiet = false}) async {
    final state = await SyncState.load(store);
    if (DriveSync.running) return;
    if (!state.enabled) {
      if (quiet) return;
      // Full sync is off, but transcripts still go to Drive when Google is
      // signed in (for the PDFs-from-Claude inbox, say).
      try {
        await DriveSync(store, DriveApi(GoogleAuth.instance.token)).transcriptsOnly();
      } catch (_) {}
      return;
    }
    try {
      await DriveSync(store, DriveApi(GoogleAuth.instance.token)).run(quiet: quiet);
      lastError = null;
    } catch (e) {
      lastError = plainError(e);
    }
  }
}

Future<void> showSyncSettings(BuildContext context, LocalStore store) =>
    showDialog(context: context, builder: (_) => _SyncSettings(store: store));

class _SyncSettings extends StatefulWidget {
  const _SyncSettings({required this.store});
  final LocalStore store;
  @override
  State<_SyncSettings> createState() => _SyncSettingsState();
}

class _SyncSettingsState extends State<_SyncSettings> {
  SyncState? _state;
  bool _busy = false;
  String? _status;

  GoogleAuth get _auth => GoogleAuth.instance;

  @override
  void initState() {
    super.initState();
    _status = AutoSync.lastError;
    _load();
  }

  Future<void> _load() async {
    final s = await SyncState.load(widget.store);
    if (mounted) setState(() => _state = s);
  }

  Future<void> _job(String working, Future<String> Function() job) async {
    setState(() {
      _busy = true;
      _status = working;
    });
    String msg;
    try {
      msg = await job();
    } catch (e) {
      msg = plainError(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = msg;
    });
    await _load();
  }

  Future<void> _signIn() => _job('Opening Google sign-in…', () async {
        final email = await _auth.signIn();
        final s = await SyncState.load(widget.store);
        s
          ..email = email
          ..enabled = true;
        await s.save(widget.store);
        final r = await DriveSync(widget.store, DriveApi(_auth.token)).run();
        return 'Signed in as $email. Synced ${r.notebooks} notebooks.';
      });

  Future<void> _syncNow() => _job('Syncing…', () async {
        final r = await DriveSync(widget.store, DriveApi(_auth.token)).run();
        AutoSync.lastError = null;
        if (r.uploaded == 0 && r.removed == 0 && r.received == 0) return 'Everything is already up to date.';
        return 'Done: ${[
          '${r.uploaded} file${r.uploaded == 1 ? '' : 's'} uploaded',
          if (r.received > 0) '${r.received} notebook${r.received == 1 ? '' : 's'} updated from Drive',
          if (r.removed > 0) '${r.removed} removed',
        ].join(', ')}.';
      });

  Future<void> _signOut() => _job('Signing out…', () async {
        await _auth.signOut();
        final s = await SyncState.load(widget.store);
        s
          ..enabled = false
          ..email = null;
        await s.save(widget.store);
        return 'Signed out. Your notes stay in Drive until you delete the "$kSyncFolderName" folder.';
      });

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = _state;
    final signedIn = s?.email != null;
    return AlertDialog(
      icon: Icon(AppIcons.cloudSync, color: Theme.of(context).colorScheme.primary),
      title: const Text('Website & Drive sync'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (!_auth.configured)
            Text(
                'This build has no Google sign-in set up yet. It arrives in an update once the Google Cloud '
                'project is ready.',
                style: TextStyle(color: p.body))
          else if (!signedIn)
            Text(
                'Sign in with Google to copy your notebooks to a "$kSyncFolderName" folder in your Drive. '
                'You can then read and edit them on the website, on any computer, and the changes come back here. The app can only see files it made.',
                style: TextStyle(color: p.body))
          else ...[
            Text('Signed in as ${s!.email}', style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(s.lastSync == null ? 'Not synced yet.' : 'Last sync ${_ago(s.lastSync!)} · ${s.notebooks} notebooks',
                style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Sync automatically'),
              subtitle: const Text('While the app is open, and when you leave it'),
              value: s.enabled,
              onChanged: (v) async {
                s.enabled = v;
                await s.save(widget.store);
                setState(() {});
              },
            ),
          ],
          if (_status != null) ...[
            const SizedBox(height: 8),
            Text(_status!, style: TextStyle(color: p.muted, fontSize: 13)),
          ],
          const SizedBox(height: 12),
          TextButton.icon(
            icon: Icon(AppIcons.globe, size: 18),
            label: const Text('Open the website'),
            onPressed: () => launchUrl(Uri.parse(kNotesWebUrl), mode: LaunchMode.externalApplication),
          ),
        ]),
      ),
      actions: [
        if (signedIn) TextButton(onPressed: _busy ? null : _signOut, child: const Text('Sign out')),
        if (signedIn)
          FilledButton.icon(
              icon: Icon(AppIcons.syncNow, size: 18),
              onPressed: _busy ? null : _syncNow,
              label: Text(_busy ? 'Working…' : 'Sync now'))
        else
          FilledButton(
              onPressed: _busy || !_auth.configured ? null : _signIn,
              child: Text(_busy ? 'Working…' : 'Sign in with Google')),
      ],
    );
  }
}
