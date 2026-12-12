import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/models/page_ops.dart';

void main() {
  test('notebook round-trips through JSON', () {
    final nb = Notebook(title: 'Bio');
    nb.pages.first.strokes
        .add(Stroke(points: const [InkPoint(1, 2, 0.5), InkPoint(3, 4, 1)], color: 0xFF000000, width: 3));
    nb.pages.first.texts.add(TextBlock(x: 10, y: 20, text: 'hello'));
    final back = Notebook.fromJson(nb.toJson());
    expect(back.title, 'Bio');
    expect(back.pages.first.strokes.first.points.length, 2);
    expect(back.pages.first.texts.first.text, 'hello');
  });

  test('insertSpace splits a worksheet image and moves ink below', () {
    final page = NotePage(images: [ImageItem(file: 'w.png', x: 0, y: 0, width: 1000, height: 1400)]);
    page.strokes.add(Stroke(points: const [InkPoint(10, 900, 1), InkPoint(20, 910, 1)], color: 0xFF000000, width: 2));
    insertSpace(page, 700, 300);
    expect(page.images.length, 2);
    expect(page.images[0].height, 700);
    expect(page.images[0].cropBottom, closeTo(0.5, 1e-9));
    expect(page.images[1].y, 1000);
    expect(page.images[1].cropTop, closeTo(0.5, 1e-9));
    expect(page.strokes.first.points.first.y, 1200);
    expect(page.height, kPageHeight + 300);
  });
}
