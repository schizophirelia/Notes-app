import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Lets go of any text field that still has focus and hides the keyboard.
///
/// The keyboard should only be up while the person is typing with the text
/// tool. A text field that keeps focus after it closes (the calculator's
/// "Fix" box, a text box) also makes Android treat every pen stroke as
/// handwriting into that field: a thin system line, the stroke cancelled,
/// and the keyboard popping up.
bool dropTextFocus() {
  final f = FocusManager.instance.primaryFocus;
  if (f == null || f.context?.findAncestorWidgetOfExactType<EditableText>() == null) return false;
  f.unfocus();
  SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
  return true;
}

/// [dropTextFocus] now and again after the next frame, for when a closing
/// dialog hands focus back to the field it came from.
void dropTextFocusSoon() {
  dropTextFocus();
  SchedulerBinding.instance.addPostFrameCallback((_) => dropTextFocus());
}
