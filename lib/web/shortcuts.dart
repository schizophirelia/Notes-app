import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../canvas/notebook_controller.dart';

/// Keyboard shortcuts for the open notebook, since the website is mostly
/// used with a mouse and keyboard.
class WebShortcuts {
  late void Function() _save;

  void start({required void Function() save}) {
    _save = save;
    HardwareKeyboard.instance.addHandler(_key);
  }

  void stop() => HardwareKeyboard.instance.removeHandler(_key);

  static bool get _typing =>
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

  bool _key(KeyEvent e) {
    if (e is KeyUpEvent) return false;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    final k = e.logicalKey;
    if (ctrl && k == LogicalKeyboardKey.keyS) {
      _save();
      return true; // not the browser's "save page"
    }
    final c = NotebookController.live.values.lastOrNull;
    if (c == null || _typing) return false;
    if (ctrl) {
      final VoidCallback? run = switch (k) {
        LogicalKeyboardKey.keyZ => keys.isShiftPressed ? c.redo : c.undo,
        LogicalKeyboardKey.keyY => c.redo,
        LogicalKeyboardKey.keyC when c.selection.isNotEmpty => c.copySelection,
        LogicalKeyboardKey.keyX when c.selection.isNotEmpty => c.cutSelection,
        LogicalKeyboardKey.keyD when c.selection.isNotEmpty => c.duplicateSelection,
        LogicalKeyboardKey.keyV when c.clipboard != null => c.paste,
        _ => null,
      };
      run?.call();
      return run != null;
    }
    if (keys.isAltPressed) return false;
    if (c.selection.isNotEmpty) {
      if (k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) {
        c.deleteSelection();
        return true;
      }
      if (k == LogicalKeyboardKey.escape) {
        c.clearSelection();
        return true;
      }
    }
    final tool = switch (k) {
      LogicalKeyboardKey.keyP => Tool.pen,
      LogicalKeyboardKey.keyH => Tool.highlighter,
      LogicalKeyboardKey.keyE => Tool.eraser,
      LogicalKeyboardKey.keyL => Tool.lasso,
      LogicalKeyboardKey.keyT => Tool.text,
      _ => null,
    };
    if (tool == null || e is KeyRepeatEvent) return false;
    c.setTool(tool);
    return true;
  }
}
