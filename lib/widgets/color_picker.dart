import 'package:material_ui/material_ui.dart';

/// Opens a colour picker (saturation/brightness square, hue strip, hex code
/// and quick swatches). Returns the chosen colour as ARGB, or null.
Future<int?> showColorPicker(BuildContext context, {required int initial, String title = 'Pick a colour'}) {
  return showDialog<int>(
    context: context,
    builder: (_) => _ColorPickerDialog(initial: initial | 0xFF000000, title: title),
  );
}

const _swatches = [
  0xFF111111,
  0xFF4A4F5C,
  0xFF8D6E63,
  0xFFD32F2F,
  0xFFE91E63,
  0xFFFF7043,
  0xFFFFB300,
  0xFFFDD835,
  0xFF7CB342,
  0xFF2E7D32,
  0xFF00897B,
  0xFF00ACC1,
  0xFF1E88E5,
  0xFF1E4FD8,
  0xFF5E35B1,
  0xFF8E24AA,
];

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({required this.initial, required this.title});
  final int initial;
  final String title;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSVColor _hsv = HSVColor.fromColor(Color(widget.initial));
  late final _hex = TextEditingController(text: _hexOf(widget.initial));

  static String _hexOf(int c) => (c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  int get _value => _hsv.toColor().toARGB32();

  void _set(HSVColor c, {bool fromHex = false}) {
    setState(() => _hsv = c);
    if (!fromHex) _hex.text = _hexOf(_value);
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth, h = 190.0;
            void pick(Offset p) =>
                _set(_hsv.withSaturation((p.dx / w).clamp(0.0, 1.0)).withValue(1 - (p.dy / h).clamp(0.0, 1.0)));
            return GestureDetector(
              onPanDown: (d) => pick(d.localPosition),
              onPanUpdate: (d) => pick(d.localPosition),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: w,
                  height: h,
                  child: CustomPaint(painter: _SvPainter(_hsv)),
                ),
              ),
            );
          }),
          const SizedBox(height: 14),
          LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth;
            void pick(Offset p) => _set(_hsv.withHue((p.dx / w).clamp(0.0, 1.0) * 359.9));
            return GestureDetector(
              onPanDown: (d) => pick(d.localPosition),
              onPanUpdate: (d) => pick(d.localPosition),
              child: SizedBox(width: w, height: 26, child: CustomPaint(painter: _HuePainter(_hsv.hue))),
            );
          }),
          const SizedBox(height: 14),
          Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Color(_value),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0x22000000)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _hex,
                decoration: const InputDecoration(prefixText: '#  ', labelText: 'Hex code', isDense: true),
                onChanged: (v) {
                  final n = int.tryParse(v.replaceAll('#', ''), radix: 16);
                  if (v.replaceAll('#', '').length == 6 && n != null) {
                    _set(HSVColor.fromColor(Color(0xFF000000 | n)), fromHex: true);
                  }
                },
              ),
            ),
          ]),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in _swatches)
              GestureDetector(
                onTap: () => _set(HSVColor.fromColor(Color(s))),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(s),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: s == _value ? Theme.of(context).colorScheme.primary : Theme.of(context).dividerColor,
                        width: s == _value ? 3 : 1),
                  ),
                ),
              ),
          ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, _value), child: const Text('Use colour')),
      ],
    );
  }
}

class _SvPainter extends CustomPainter {
  _SvPainter(this.hsv);
  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final hue = HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor();
    canvas.drawRect(r, Paint()..shader = LinearGradient(colors: [Colors.white, hue]).createShader(r));
    canvas.drawRect(
        r,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0xFF000000)],
          ).createShader(r));
    final p = Offset(hsv.saturation * size.width, (1 - hsv.value) * size.height);
    canvas.drawCircle(p, 10, Paint()..color = hsv.toColor());
    canvas.drawCircle(
        p,
        10,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(_SvPainter old) => old.hsv != hsv;
}

class _HuePainter extends CustomPainter {
  _HuePainter(this.hue);
  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(r, Radius.circular(size.height / 2));
    canvas.drawRRect(
        rr,
        Paint()
          ..shader = LinearGradient(
                  colors: [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h.toDouble() % 360, 1, 1).toColor()])
              .createShader(r));
    final x = hue / 360 * size.width;
    canvas.drawCircle(Offset(x, size.height / 2), size.height / 2 + 1, Paint()..color = Colors.white);
    canvas.drawCircle(
        Offset(x, size.height / 2), size.height / 2 - 3, Paint()..color = HSVColor.fromAHSV(1, hue, 1, 1).toColor());
  }

  @override
  bool shouldRepaint(_HuePainter old) => old.hue != hue;
}
