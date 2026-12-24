import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_app/main.dart';
import 'package:image/image.dart' as img;

void main() {
  test('Food label formatting', () {
    expect(nameOf('french_fries'), 'French Fries');
    expect(nameOf('ice_cream'), 'Ice Cream');
  });

  test('Model class order', () {
    expect(labels, [
      'french_fries',
      'ice_cream',
      'pizza',
      'sushi',
      'waffles',
    ]);
  });

  test('Image preprocessing shape and RGB range', () {
    final image = img.Image(width: 1, height: 1);
    image.setPixelRgb(0, 0, 255, 0, 255);

    final input = preprocess(img.encodePng(image));

    expect(input.length, 1);
    expect(input[0].length, 160);
    expect(input[0][0].length, 160);
    expect(input[0][0][0], [255.0, 0.0, 255.0]);
  });
}