import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_app/main.dart';

void main() {
  test('all five classifier labels have a category-specific alternative', () {
    expect(foodAlternatives.keys.toSet(), labels.toSet());
    for (final label in labels) {
      expect(foodAlternatives[label]!.reference.fdc, isPositive);
      expect(foodAlternatives[label]!.reference.fdc, isNot(references[label]!.fdc));
    }
  });

  test('only confirmed supported categories produce suggestions', () {
    expect(alternativeLabelsFor(['pizza', 'pizza', 'chocolate_cake', 'waffles']),
        ['pizza', 'waffles']);
    expect(alternativeLabelsFor(['chocolate_cake']), isEmpty);
    expect(alternativeLabelsFor([]), isEmpty);
  });

  test('alternative reference details and missing fibre remain explicit', () {
    expect(foodAlternatives['pizza']!.reference.fdc, 2708630);
    expect(foodAlternatives['pizza']!.reference.kcal, 221);
    expect(foodAlternatives['sushi']!.reference.fiber, 1.4);
    expect(foodAlternatives['waffles']!.reference.fiber, 4.3);
    expect(references['waffles']!.fiber, isNull);
    expect(estimate('pizza', 150)['kcal'], closeTo(399, 0.0001));
  });
}
