import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_app/main.dart';

void main() {
  test('valid portion and invalid entries', () {
    expect(parsePortion('150.5'), 150.5);
    for (final input in ['', '0', '-5', 'NaN', 'Infinity', '10001', 'abc']) {
      expect(parsePortion(input), isNull);
    }
  });
  test('reference scaling', () {
    final item = estimate('pizza', 150);
    expect(item['kcal'], closeTo(399, 0.0001));
    expect(item['protein'], closeTo(17.085, 0.0001));
    expect(item['carbs'], closeTo(49.995, 0.0001));
    expect(item['fat'], closeTo(14.535, 0.0001));
    expect(item['fdc'], 173292);
  });
  test('mixed meal totals and missing fibre', () {
    final items = [estimate('waffles', 100), estimate('ice_cream', 50)];
    expect(sumNutrient(items, 'kcal'), closeTo(394.5, 0.0001));
    expect(sumNutrient(items, 'protein'), closeTo(9.65, 0.0001));
    expect(sumNutrient(items, 'carbs'), closeTo(44.7, 0.0001));
    expect(sumNutrient(items, 'fat'), closeTo(19.6, 0.0001));
    expect(totalFiber(items), isNull);
  });
  test('known total fibre and invalid direct calculation', () {
    expect(totalFiber([estimate('pizza', 100), estimate('ice_cream', 100)]), closeTo(3, 0.0001));
    expect(() => estimate('pizza', 0), throwsArgumentError);
    expect(() => estimate('pizza', double.infinity), throwsArgumentError);
  });
}
