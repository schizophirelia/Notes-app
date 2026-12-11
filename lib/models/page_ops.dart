
import 'models.dart';

/// Opens a gap of [height] at [atY]: everything below moves down and the
/// page grows. An image crossing the line (a worksheet) is split in two so
/// the gap appears right where the student wants to write.
void insertSpace(NotePage page, double atY, double height) {
  if (height <= 0) return;
  final split = <ImageItem>[];
  for (final img in page.images) {
    if (img.y < atY - 4 && img.y + img.height > atY + 4) {
      final frac = (atY - img.y) / img.height;
      final cut = img.cropTop + (img.cropBottom - img.cropTop) * frac;
      split.add(ImageItem(
        file: img.file,
        x: img.x,
        y: atY,
        width: img.width,
        height: img.y + img.height - atY,
        cropTop: cut,
        cropBottom: img.cropBottom,
      ));
      img.height = atY - img.y;
      img.cropBottom = cut;
    }
  }
  for (final img in page.images) {
    if (img.y >= atY) img.y += height;
  }
  for (final img in split) {
    img.y += height;
    page.images.add(img);
  }
  for (final s in page.strokes) {
    if (s.bounds.center.dy >= atY) s.translate(0, height);
  }
  for (final t in page.texts) {
    if (t.y >= atY) t.y += height;
  }
  
  page.height += height;
}
