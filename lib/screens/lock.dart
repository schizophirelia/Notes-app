import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../theme.dart';
import '../widgets/app_icons.dart';

String hashPin(String id, String pin) => sha256.convert(utf8.encode('notes:$id:$pin')).toString();

/// Fingerprint / face unlock. Tests replace it.
Future<bool> Function(String reason) biometricUnlock = (reason) async {
  try {
    final auth = LocalAuthentication();
    if (!await auth.isDeviceSupported()) return false;
    return await auth.authenticate(localizedReason: reason, biometricOnly: true);
  } catch (_) {
    return false;
  }
};

/// Asks for the PIN of a locked notebook (or a fingerprint). True if it may open.
Future<bool> unlockNotebook(BuildContext context, NotebookMeta m) async {
  if (!m.locked) return true;
  final ok = await showDialog<bool>(context: context, builder: (_) => _PinDialog(meta: m));
  return ok ?? false;
}

/// Asks for a new PIN twice. Returns it, or null if cancelled.
Future<String?> askNewPin(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _NewPinDialog());

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.meta});
  final NotebookMeta meta;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _check() {
    if (hashPin(widget.meta.id, _pin.text) == widget.meta.lockHash) {
      Navigator.pop(context, true);
    } else {
      setState(() => _error = 'That PIN isn\'t right.');
      _pin.clear();
    }
  }

  Future<void> _finger() async {
    if (await biometricUnlock('Open "${widget.meta.title}"') && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: Icon(AppIcons.lock, color: Theme.of(context).colorScheme.primary),
      title: Text('"${widget.meta.title}" is locked'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          controller: _pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 22, letterSpacing: 8),
          decoration: InputDecoration(hintText: 'PIN', errorText: _error),
          onSubmitted: (_) => _check(),
        ),
        const SizedBox(height: 12),
        TextButton.icon(onPressed: _finger, icon: Icon(AppIcons.fingerprint), label: const Text('Use fingerprint')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _check, child: const Text('Open')),
      ],
    );
  }
}

class _NewPinDialog extends StatefulWidget {
  const _NewPinDialog();

  @override
  State<_NewPinDialog> createState() => _NewPinDialogState();
}

class _NewPinDialogState extends State<_NewPinDialog> {
  final _a = TextEditingController(), _b = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  void _save() {
    if (_a.text.length < 4) return setState(() => _error = 'Use at least 4 digits.');
    if (_a.text != _b.text) return setState(() => _error = 'The two PINs don\'t match.');
    Navigator.pop(context, _a.text);
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration d(String h) => InputDecoration(hintText: h);
    return AlertDialog(
      title: const Text('Lock with a PIN'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            'You\'ll need this PIN (or your fingerprint) to open the notebook. If you forget it, the notes can\'t be opened.',
            style: TextStyle(color: context.pal.muted)),
        const SizedBox(height: 12),
        TextField(
            controller: _a,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: d('New PIN')),
        const SizedBox(height: 8),
        TextField(
            controller: _b,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: d('Same PIN again').copyWith(errorText: _error),
            onSubmitted: (_) => _save()),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Lock')),
      ],
    );
  }
}
