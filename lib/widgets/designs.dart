import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'asset_image.dart';

import '../canvas/painters.dart';
import '../models/models.dart';

const List<int> kCoverColors = [
  0xFF3F51B5,
  0xFF1E88E5,
  0xFF00897B,
  0xFF43A047,
  0xFFF9A825,
  0xFFEF6C00,
  0xFFD81B60,
  0xFF8E24AA,
  0xFF5D4037,
  0xFF37474F,
];
const List<String> kCoverPatterns = ['plain', 'stripe', 'dots', 'linen', 'grid'];

/// A notebook cover: colored board with a pattern, spine and title label,
/// or the first page of an imported PDF.
class NotebookCover extends StatelessWidget {
  const NotebookCover({super.key, required this.design, required this.title, this.imageFile, this.imageBytes});
  final NotebookDesign design;
  final String title;
  final File? imageFile;

  /// Cover image already in memory (the website has no files).
  final Uint8List? imageBytes;

  @override
  Widget build(BuildContext context) {
    final showImage = design.coverPattern == 'image' && (imageFile != null || imageBytes != null);
    return ClipRRect(
      borderRadius: const BorderRadius.horizontal(left: Radius.circular(4), right: Radius.circular(10)),
      child: Stack(fit: StackFit.expand, children: [
        if (showImage)
          imageBytes != null
              ? Image.memory(imageBytes!,
                  fit: BoxFit.cover,
                  cacheWidth: 400,
                  errorBuilder: (_, __, ___) => ColoredBox(color: Color(design.coverColor)))
              : Image(
                  image: ResizeImage(assetImage(imageFile!), width: 400),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => ColoredBox(color: Color(design.coverColor)))
        else
          CustomPaint(painter: CoverPainter(Color(design.coverColor), design.coverPattern)),
        // spine
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 12,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [
                Colors.black.withValues(alpha: 0.28),
                Colors.black.withValues(alpha: 0.04),
              ]),
            ),
          ),
        ),
        // elastic band
        if (!showImage)
          Positioned(
            right: 16,
            top: 0,
            bottom: 0,
            width: 7,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color.lerp(Color(design.coverColor), Colors.black, 0.45)!.withValues(alpha: 0.75),
                boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 2, offset: Offset(1, 0))],
              ),
            ),
          ),
        if (!showImage && title.isEmpty)
          Align(
            alignment: const Alignment(0.1, -0.35),
            child: FractionallySizedBox(
              widthFactor: 0.5,
              child: Container(height: 10, color: const Color(0xFFFFFDF7)),
            ),
          ),
        if (!showImage && title.isNotEmpty)
          Align(
            alignment: const Alignment(0.1, -0.35),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 18),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFDF7),
                borderRadius: BorderRadius.circular(6),
                border: Border(bottom: BorderSide(color: Color(design.coverColor), width: 3)),
                boxShadow: const [BoxShadow(color: Color(0x2E000000), blurRadius: 4, offset: Offset(0, 1))],
              ),
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: Color(0xFF263238), height: 1.2),
              ),
            ),
          ),
      ]),
    );
  }
}

/// The colored board of a cover, without its title.
class CoverPainter extends CustomPainter {
  CoverPainter(this.color, this.pattern);
  final Color color;
  final String pattern;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = color);
    final light = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 6;
    final thin = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeWidth = 1;
    switch (pattern) {
      case 'stripe':
        for (double x = -size.height; x < size.width; x += 22) {
          canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), light);
        }
      case 'dots':
        final dot = Paint()..color = Colors.white.withValues(alpha: 0.22);
        for (double y = 10; y < size.height; y += 16) {
          for (double x = 10; x < size.width; x += 16) {
            canvas.drawCircle(Offset(x, y), 2.2, dot);
          }
        }
      case 'linen':
        for (double y = 0; y < size.height; y += 3) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), thin);
        }
        for (double x = 0; x < size.width; x += 3) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), thin);
        }
      case 'grid':
        for (double y = 0; y < size.height; y += 14) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), thin);
        }
        for (double x = 0; x < size.width; x += 14) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), thin);
        }
    }
    // soft light from the top-left
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.white.withValues(alpha: 0.14), Colors.black.withValues(alpha: 0.12)],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(CoverPainter old) => old.color != color || old.pattern != pattern;
}

/// Miniature of a paper template.
class PaperPreview extends StatelessWidget {
  const PaperPreview(
      {super.key, required this.paper, this.color = 0xFFFFFFFF, this.landscape = false, this.lineScale = 5});
  final double lineScale;
  final PaperStyle paper;
  final int color;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final w = landscape ? kPageHeight : kPageWidth;
    final h = landscape ? kPageWidth : kPageHeight;
    return AspectRatio(
      aspectRatio: w / h,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0xFFDCDDE2)),
          boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2))],
        ),
        child: FittedBox(
          child: SizedBox(
              width: w,
              height: h,
              child: CustomPaint(painter: PaperPainter(paper, color: color, lineScale: lineScale))),
        ),
      ),
    );
  }
}

/// All page layouts, grouped (Paper, Note layouts, Planners, Creative).
class LayoutGrid extends StatelessWidget {
  const LayoutGrid({
    super.key,
    required this.selected,
    required this.onSelect,
    this.paperColor = 0xFFFFFFFF,
    this.landscape = false,
    this.tileWidth = 112,
  });
  final PaperStyle? selected;
  final ValueChanged<PaperStyle> onSelect;
  final int paperColor;
  final bool landscape;
  final double tileWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final ratio = landscape ? kPageHeight / kPageWidth : kPageWidth / kPageHeight;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final g in PaperGroup.values) ...[
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 8),
          child: Text(g.label.toUpperCase(),
              style: text.labelSmall
                  ?.copyWith(letterSpacing: 1.1, color: const Color(0xFF7A8296), fontWeight: FontWeight.w700)),
        ),
        Wrap(spacing: 14, runSpacing: 14, children: [
          for (final p in PaperStyle.values.where((p) => p.group == g))
            SizedBox(
              width: tileWidth,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => onSelect(p),
                child: Column(children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: selected == p ? scheme.primaryContainer.withValues(alpha: 0.6) : Colors.transparent,
                      border: Border.all(color: selected == p ? scheme.primary : Colors.transparent, width: 2),
                    ),
                    child: SizedBox(
                      height: (tileWidth - 12) / ratio,
                      child: Center(child: PaperPreview(paper: p, color: paperColor, landscape: landscape)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(p.label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      style: text.labelMedium?.copyWith(
                          fontWeight: selected == p ? FontWeight.w700 : FontWeight.w500,
                          color: selected == p ? scheme.primary : const Color(0xFF3E4556))),
                ]),
              ),
            ),
        ]),
        const SizedBox(height: 14),
      ],
    ]);
  }
}

/// Bottom sheet to choose a page layout. Returns null when dismissed.
Future<PaperStyle?> showLayoutPicker(BuildContext context,
    {required String title, PaperStyle? current, int paperColor = 0xFFFFFFFF, bool landscape = false}) {
  return showModalBottomSheet<PaperStyle>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    constraints: const BoxConstraints(maxWidth: 900),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.92,
      builder: (ctx, scroll) =>
          ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(24, 0, 24, 24), children: [
        Text(title, style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 16),
        LayoutGrid(
          selected: current,
          paperColor: paperColor,
          landscape: landscape,
          onSelect: (p) => Navigator.pop(ctx, p),
        ),
      ]),
    ),
  );
}
