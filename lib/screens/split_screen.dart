import 'package:material_ui/material_ui.dart';

import '../data/local_store.dart';
import '../models/models.dart';
import '../theme.dart';
import 'notebook_screen.dart';

/// Two notebooks side by side, e.g. a textbook PDF and your notes. Drag the
/// divider to resize; close either side to go back to one.
class SplitScreen extends StatefulWidget {
  const SplitScreen({super.key, required this.store, required this.left, required this.right});
  final LocalStore store;
  final Notebook left, right;

  @override
  State<SplitScreen> createState() => _SplitScreenState();
}

class _SplitScreenState extends State<SplitScreen> {
  double _split = 0.5;

  void _keep(Notebook nb) {
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
      builder: (_) => NotebookScreen(notebook: nb, store: widget.store),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.pal.desk,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          return Row(children: [
            SizedBox(
              width: w * _split - 6,
              child: NotebookScreen(
                key: ValueKey(widget.left.id),
                notebook: widget.left,
                store: widget.store,
                compact: true,
                onClose: () => _keep(widget.right),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (d) => setState(() => _split = (_split + d.delta.dx / w).clamp(0.25, 0.75)),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: SizedBox(
                  width: 12,
                  child: Center(
                    child: Container(
                      width: 5,
                      height: 56,
                      decoration:
                          BoxDecoration(color: context.pal.strongBorder, borderRadius: BorderRadius.circular(3)),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: NotebookScreen(
                key: ValueKey(widget.right.id),
                notebook: widget.right,
                store: widget.store,
                compact: true,
                onClose: () => _keep(widget.left),
              ),
            ),
          ]);
        }),
      ),
    );
  }
}
