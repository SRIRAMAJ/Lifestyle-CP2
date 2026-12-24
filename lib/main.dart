import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_litert/flutter_litert.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const LifestyleApp());

const labels = ['french_fries', 'ice_cream', 'pizza', 'sushi', 'waffles'];
const accent = Color(0xFFA8DEAD);
const threshold = 0.70; // Preliminary warning threshold, not calibrated.
String nameOf(String s) => s.split('_').map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');

// RGB, TensorFlow-style half-pixel bilinear resize, truncate to uint8,
// then use float32 values in 0–255. Model contains its own rescaling.
List<List<List<List<double>>>> preprocess(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw FormatException('Unsupported or damaged image.');
  final source = img.bakeOrientation(decoded);
  const size = 160;
  List<double> pixel(int row, int col) {
    final y = ((row + 0.5) * source.height / size - 0.5)
        .clamp(0.0, (source.height - 1).toDouble()).toDouble();
    final x = ((col + 0.5) * source.width / size - 0.5)
        .clamp(0.0, (source.width - 1).toDouble()).toDouble();
    final y0 = y.floor(), x0 = x.floor();
    final y1 = (y0 + 1).clamp(0, source.height - 1).toInt();
    final x1 = (x0 + 1).clamp(0, source.width - 1).toInt();
    final dy = y - y0, dx = x - x0;
    final a = source.getPixel(x0, y0), b = source.getPixel(x1, y0);
    final c = source.getPixel(x0, y1), d = source.getPixel(x1, y1);
    double blend(num av, num bv, num cv, num dv) {
      final top = av + (bv - av) * dx;
      final bottom = cv + (dv - cv) * dx;
      return ((top + (bottom - top) * dy) * 255)
          .clamp(0.0, 255.0).toInt().toDouble();
    }
    return [
      blend(a.rNormalized, b.rNormalized, c.rNormalized, d.rNormalized),
      blend(a.gNormalized, b.gNormalized, c.gNormalized, d.gNormalized),
      blend(a.bNormalized, b.bNormalized, c.bNormalized, d.bNormalized),
    ];
  }
  return [List.generate(size, (r) => List.generate(size, (c) => pixel(r, c)))];
}

// Reference food composition per 100 g edible portion, not measured from the photo.
// USDA FoodData Central record IDs. Values transcribed from public data mirrors.
class FoodReference {
  final String description;
  final int fdc;
  final double kcal, protein, carbs, fat;
  final double? fiber;
  const FoodReference(this.description, this.fdc, this.kcal, this.protein,
      this.carbs, this.fat, this.fiber);
}
const references = <String, FoodReference>{
  'french_fries': FoodReference('Fast-food potatoes, fried in vegetable oil', 170698, 312, 3.43, 41.44, 14.73, 3.8),
  'ice_cream': FoodReference('Vanilla ice cream', 167575, 207, 3.5, 23.6, 11, 0.7),
  'pizza': FoodReference('Cheese pizza, regular crust', 173292, 266, 11.39, 33.33, 9.69, 2.3),
  'sushi': FoodReference('California sushi roll', 2708961, 94, 2.9, 18.4, 0.7, 1),
  'waffles': FoodReference('Plain waffles, prepared from recipe', 175039, 291, 7.9, 32.9, 14.1, null),
};
// Food-specific, non-personalized suggestions. Each alternative corresponds to
// a real USDA reference, not an invented recipe or the photographed food.
class FoodAlternative {
  final String title, reason, caveat;
  final FoodReference reference;
  const FoodAlternative(this.title, this.reason, this.caveat, this.reference);
}
const foodAlternatives = <String, FoodAlternative>{
  'french_fries': FoodAlternative(
    'Baked potato with skin',
    'A potato-based option prepared by baking instead of deep-frying.',
    'The baked reference has less total fat but also less fibre per 100 g than the fries reference. Added oil and toppings change the comparison.',
    FoodReference('Potatoes, baked, flesh and skin, without salt', 170093, 93, 2.5, 21.2, 0.13, 2.2)),
  'ice_cream': FoodAlternative(
    'Plain Greek yoghurt',
    'A different dairy dessert option with more protein in this reference.',
    'Fruit or other toppings may be added to taste; they are not included in this reference. Choose foods that suit your preferences and dietary needs.',
    FoodReference('Yogurt, Greek, plain, whole milk', 171304, 97, 9, 3.98, 5, 0)),
  'pizza': FoodAlternative(
    'Pizza with extra vegetables',
    'A comparable pizza preparation with additional vegetable toppings.',
    'This reference is a medium-crust cheese and vegetable pizza, not a whole-wheat or pepperoni recipe. Its fibre value is slightly lower than the cheese pizza reference.',
    FoodReference('Pizza with cheese and extra vegetables, medium crust', 2708630, 221, 9.29, 27.63, 8.22, 2.1)),
  'sushi': FoodAlternative(
    'Vegetable sushi roll',
    'A sushi option with vegetable fillings and slightly more fibre in this reference.',
    'The vegetable roll also has less protein and more total fat per 100 g. Fillings, sauces and preparation affect the result.',
    FoodReference('Sushi roll, vegetable', 2708966, 93, 1.8, 17.6, 1.5, 1.4)),
  'waffles': FoodAlternative(
    'Whole-wheat waffles',
    'A waffle preparation made with whole wheat, offering a different grain choice.',
    'This is a specific frozen, ready-to-heat reference. Fibre is unavailable for the original plain waffle, so a fibre increase cannot be verified.',
    FoodReference('Waffles, whole wheat, lowfat, frozen, ready-to-heat', 174085, 257, 7.14, 49.2, 3.57, 4.3)),
};
List<String> alternativeLabelsFor(Iterable<String> confirmedFoods) =>
    confirmedFoods.toSet().where(foodAlternatives.containsKey).toList();

double? parsePortion(String? text) {
  final value = double.tryParse((text ?? '').trim());
  if (value == null || !value.isFinite || value <= 0 || value > 10000) return null;
  return value;
}
Map<String, dynamic> estimate(String label, double grams) {
  if (!grams.isFinite || grams <= 0 || grams > 10000) throw ArgumentError('Invalid portion');
  final ref = references[label]!;
  final scale = grams / 100;
  return {'food': label, 'grams': grams, 'reference': ref.description, 'fdc': ref.fdc,
    'kcal': ref.kcal * scale, 'protein': ref.protein * scale,
    'carbs': ref.carbs * scale, 'fat': ref.fat * scale,
    'fiber': ref.fiber == null ? null : ref.fiber! * scale};
}
double sumNutrient(List<Map<String, dynamic>> items, String key) =>
    items.fold<double>(0, (total, item) => total + (item[key] as num).toDouble());
double? totalFiber(List<Map<String, dynamic>> items) =>
    items.any((item) => item['fiber'] == null) ? null : sumNutrient(items, 'fiber');
String f1(num n) => n.toStringAsFixed(1);

// Subtle botanical artwork drawn locally; no network or extra assets required.
class BotanicalPainter extends CustomPainter {
  const BotanicalPainter();

  void branch(Canvas canvas, Offset origin, double scale, double tilt, bool flip) {
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.rotate(tilt);
    canvas.scale(flip ? -scale : scale, scale);
    final stemPaint = Paint()
      ..color = const Color(0x236BAF7E)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final leafPaint = Paint()..color = const Color(0x246BAF7E);
    final stem = Path()..moveTo(0, 0)..cubicTo(10, -60, -12, -125, 18, -205);
    canvas.drawPath(stem, stemPaint);
    for (var i = 0; i < 6; i++) {
      final y = -22.0 - i * 30;
      final side = i.isEven ? 1.0 : -1.0;
      final x = i < 3 ? 4.0 : 10.0;
      final leaf = Path()
        ..moveTo(x, y)
        ..quadraticBezierTo(x + side * 13, y - 30, x + side * 43, y - 34)
        ..quadraticBezierTo(x + side * 38, y - 5, x, y)
        ..close();
      canvas.drawPath(leaf, leafPaint);
      canvas.drawLine(Offset(x, y), Offset(x + side * 34, y - 26), stemPaint);
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    branch(canvas, Offset(size.width - 2, size.height * .62), 1.35, -.12, true);
    branch(canvas, Offset(4, size.height - 8), 1.50, .12, false);
    branch(canvas, Offset(5, size.height * .26), .8, .2, false);
  }

  @override
  bool shouldRepaint(covariant BotanicalPainter oldDelegate) => false;
}

class BotanicalBackdrop extends StatelessWidget {
  final Widget child;
  const BotanicalBackdrop({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xFF101B16), Color(0xFF18291E), Color(0xFF101B16)]))),
      const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: BotanicalPainter()))),
      child,
    ],
  );
}

class LifestyleLaunch extends StatelessWidget {
  const LifestyleLaunch({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(
    body: BotanicalBackdrop(child: SafeArea(child: Center(child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.eco_outlined, color: accent, size: 66),
        SizedBox(height: 20),
        Text('Lifestyle', style: TextStyle(color: Colors.white, fontSize: 48,
          fontWeight: FontWeight.w600, letterSpacing: 1.0)),
      ],
    )))),
  );
}

class LifestyleApp extends StatelessWidget {
  const LifestyleApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Lifestyle',
    debugShowCheckedModeBanner: false,
    scrollBehavior: const MaterialScrollBehavior().copyWith(overscroll: false, scrollbars: false),
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF101B16),
    ),
    home: const FoodScanner(),
  );
}

class FoodScanner extends StatefulWidget {
  const FoodScanner({super.key});
  @override
  State<FoodScanner> createState() => _FoodScannerState();
}

class _FoodScannerState extends State<FoodScanner> {
  Interpreter? model;
  final picker = ImagePicker();
  bool busy = false, confirmed = false, saving = false, historyReady = false;
  bool rejected = false, saved = false, starting = true;
  final scannerScroll = ScrollController();
  final historyScroll = ScrollController();
  int tab = 0, scanRevision = 0;
  final chosen = <String>{};
  final weights = <String, String>{};
  List<Map<String, dynamic>> history = [];
  String? error, historyError;
  static const historyKey = 'lifestyle_meals_v1';
  Uint8List? photo;
  List<double>? scores;
  double? runMs;

  @override
  void initState() {
    super.initState();
    initialize();
  }

  Future<void> initialize() async {
    // Minimum display time for a recognizable static launch screen. If model
    // or history initialization takes longer, wait until it has finished.
    await Future.wait<void>([
      loadModel(),
      loadHistory(),
      Future<void>.delayed(const Duration(milliseconds: 900)),
    ]);
    if (mounted) setState(() => starting = false);
  }

  Future<void> loadModel() async {
    if (busy) return;
    setState(() { busy = true; error = null; });
    Interpreter? candidate;
    try {
      final actualLabels = (jsonDecode(await rootBundle.loadString('assets/classes.json')) as List).cast<String>();
      if (!listEquals(actualLabels, labels)) throw StateError('Incorrect model class order.');
      candidate = await Interpreter.fromAsset('assets/mobilenetv3.tflite',
        options: InterpreterOptions()..threads = 2);
      if (!listEquals(candidate.getInputTensor(0).shape, [1,160,160,3]) ||
          !listEquals(candidate.getOutputTensor(0).shape, [1,5])) {
        throw StateError('Unexpected model tensor shape.');
      }
      if (!mounted) return;
      model?.close();
      model = candidate;
      candidate = null;
      debugPrint('LIFESTYLE: model loaded; input [1,160,160,3], output [1,5]');
    } catch (e) {
      if (mounted) setState(() => error = 'Model loading failed: $e');
      debugPrint('LIFESTYLE: model error: $e');
    } finally {
      candidate?.close();
      if (mounted) setState(() => busy = false);
    }
    if (mounted && model != null) {
      try {
        final lost = await picker.retrieveLostData();
        if (mounted && !busy && lost.files?.isNotEmpty == true) {
          await classify(lost.files!.first);
        }
      } catch (e) { debugPrint('LIFESTYLE: image recovery error: $e'); }
    }
  }

  Future<void> pick(ImageSource source) async {
    if (busy || saving || model == null) return;
    setState(() { busy = true; error = null; });
    try {
      final file = await picker.pickImage(source: source);
      if (file != null && mounted) await classify(file);
    } catch (e) {
      if (mounted) setState(() => error = 'Image selection failed: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> classify(XFile file) async {
    if (!mounted) return;
    setState(() {
      busy = true; scores = null; photo = null; scanRevision++;
      chosen.clear(); weights.clear(); rejected = false; saved = false;
      confirmed = false; runMs = null; error = null;
    });
    try {
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      setState(() => photo = bytes);
      final input = await compute(preprocess, bytes);
      if (!mounted || model == null) return;
      final output = [List<double>.filled(labels.length, 0)];
      final timer = Stopwatch()..start();
      model!.run(input, output);
      timer.stop();
      final result = output.first;
      if (result.any((p) => !p.isFinite || p < 0 || p > 1.001) ||
          (result.fold<double>(0, (a,b) => a+b) - 1).abs() > .02) {
        throw StateError('Invalid model probability vector.');
      }
      var best = 0;
      for (var i=1; i<result.length; i++) {
        if (result[i] > result[best]) best = i;
      }
      final ms = timer.elapsedMicroseconds / 1000;
      debugPrint('LIFESTYLE: ' + jsonEncode({'scores':result,'label':labels[best],'run_ms':ms}));
      if (mounted) setState(() {
        scores = result; runMs = ms;
        if (result[best] >= threshold) chosen.add(labels[best]);
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Recognition failed: $e');
      debugPrint('LIFESTYLE: recognition error: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(historyKey);
      final loaded = raw == null ? <Map<String, dynamic>>[] :
          (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      // Validate before allowing overwrites of existing data.
      for (final entry in loaded) {
        DateTime.parse(entry['time'] as String);
        if (entry['id'] is! String) throw const FormatException('Invalid meal ID');
        final items = (entry['items'] as List).map((e) => Map<String,dynamic>.from(e as Map)).toList();
        if (items.isEmpty) throw const FormatException('Empty meal');
        for (final item in items) {
          if (!labels.contains(item['food']) || item['reference'] is! String ||
              item['fdc'] is! int || parsePortion(item['grams'].toString()) == null) {
            throw const FormatException('Invalid meal item');
          }
          for (final key in ['kcal', 'protein', 'carbs', 'fat', 'fiber']) {
            final value = item[key];
            if (key == 'fiber' && value == null) continue;
            if (value is! num || !value.isFinite || value < 0) throw const FormatException('Invalid nutrient');
          }
        }
      }
      if (mounted) setState(() {history = loaded; historyReady = true; historyError = null;});
    } catch (e) {
      if (mounted) setState(() { historyError = 'Could not read saved meals. Existing data has not been overwritten.'; historyReady = false;});
    }
  }

  Future<void> saveMeal() async {
    if (saving || saved || !historyReady || !confirmed || rejected || chosen.isEmpty) return;
    if (chosen.any((label) => parsePortion(weights[label]) == null)) return;
    final items = chosen.map((label) => estimate(label, parsePortion(weights[label])!)).toList();
    final now = DateTime.now();
    final entry = <String, dynamic>{'id': now.microsecondsSinceEpoch.toString(),
      'time': now.toIso8601String(), 'items': items,
      'model': 'MobileNetV3-Small single-label',
      'scores': scores, 'run_ms': runMs};
    setState(() {saving = true; historyError = null;});
    try {
      final prefs = await SharedPreferences.getInstance();
      final next = [entry, ...history];
      if (!await prefs.setString(historyKey, jsonEncode(next))) throw StateError('Save failed');
      if (mounted) {
        setState(() {history = next; saved = true;});
        debugPrint('LIFESTYLE_MEAL: ${jsonEncode(entry)}');
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Meal saved on this device.')));
      }
    } catch (e) {
      if (mounted) setState(() => historyError = 'Unable to save meal. Please retry.');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> deleteMeal(String id) async {
    if (saving || !historyReady) return;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Delete this meal?'),
      content: const Text('This removes the local history entry.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ));
    if (ok != true || !mounted || saving) return;
    setState(() { saving = true; historyError = null; });
    try {
      final prefs = await SharedPreferences.getInstance();
      final next = history.where((meal) => meal['id'] != id).toList();
      if (!await prefs.setString(historyKey, jsonEncode(next))) throw StateError('Delete failed');
      if (mounted) setState(() => history = next);
    } catch (e) {
      if (mounted) setState(() => historyError = 'Unable to delete meal. Please retry.');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget totals(List<Map<String, dynamic>> items) {
    final fiber = totalFiber(items);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${f1(sumNutrient(items, 'kcal'))} kcal', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: accent)),
      Text('Protein ${f1(sumNutrient(items, 'protein'))} g  •  Carbs ${f1(sumNutrient(items, 'carbs'))} g  •  Fat ${f1(sumNutrient(items, 'fat'))} g'),
      Text(fiber == null ? 'Fibre: total unavailable (missing reference value)' : 'Fibre ${f1(fiber)} g'),
    ]);
  }

  Widget alternativePanel(String label) {
    final base = references[label]!;
    final suggestion = foodAlternatives[label]!;
    final other = suggestion.reference;
    Widget nutrientRow(String name, double? left, double? right, String unit) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(flex: 2, child: Text(name)),
        Expanded(child: Text(left == null ? 'N/A' : '${f1(left)} $unit', textAlign: TextAlign.end)),
        Expanded(child: Text(right == null ? 'N/A' : '${f1(right)} $unit', textAlign: TextAlign.end)),
      ]),
    );
    return ExpansionTile(
      key: PageStorageKey<String>('alternative_${scanRevision}_$label'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 10),
      leading: const Icon(Icons.eco_outlined, color: accent),
      title: Text(suggestion.title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('Alternative for ${nameOf(label)}'),
      children: [
        Text(suggestion.reason),
        const SizedBox(height: 10),
        Text('Reference comparison per 100 g', style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        const Row(children: [
          Expanded(flex: 2, child: Text('Nutrient', style: TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Text('Original', textAlign: TextAlign.end)),
          Expanded(child: Text('Option', textAlign: TextAlign.end)),
        ]),
        const Divider(),
        nutrientRow('Energy', base.kcal, other.kcal, 'kcal'),
        nutrientRow('Protein', base.protein, other.protein, 'g'),
        nutrientRow('Carbohydrate', base.carbs, other.carbs, 'g'),
        nutrientRow('Fat', base.fat, other.fat, 'g'),
        nutrientRow('Fibre', base.fiber, other.fiber, 'g'),
        const SizedBox(height: 8),
        Text('Original: ${base.description} (USDA FDC ${base.fdc}).'),
        Text('Option: ${other.description} (USDA FDC ${other.fdc}).'),
        const SizedBox(height: 8),
        Text(suggestion.caveat),
      ],
    );
  }

  Widget alternativesPanel() => panel(Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Row(children: [
        Icon(Icons.eco_outlined, color: accent),
        SizedBox(width: 8),
        Expanded(child: Text('Food alternatives', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
      ]),
      const SizedBox(height: 8),
      const Text('Explore different preparations of your confirmed foods. These are optional, non-personalized suggestions based on reference foods, not requirements or calorie targets.'),
      const SizedBox(height: 4),
      for (final label in alternativeLabelsFor(chosen)) alternativePanel(label),
      const Text('Recipes, portion sizes, allergies and individual nutrition needs vary. No option is universally healthier. The saved meal remains the food you confirmed.', style: TextStyle(color: Colors.white70)),
    ],
  ));

  Widget nutritionPanel() {
    final valid = chosen.isNotEmpty && chosen.every((label) => parsePortion(weights[label]) != null);
    final items = valid ? chosen.map((label) => estimate(label, parsePortion(weights[label])!)).toList() : <Map<String, dynamic>>[];
    return panel(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Nutrition estimate', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('Enter the actual or estimated edible weight for each food. A photo does not provide reliable portion weight or exact ingredients. The values are generic reference estimates, not measurements.'),
      for (final label in chosen) ...[
        const SizedBox(height: 12),
        Text(nameOf(label), style: const TextStyle(fontWeight: FontWeight.bold)),
        Text('Reference: ${references[label]!.description} (USDA FDC ${references[label]!.fdc})'),
        TextFormField(
          key: ValueKey('portion_${scanRevision}_$label'),
          initialValue: weights[label] ?? '',
          enabled: !saving && !saved,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Portion weight (g)', hintText: 'Enter grams'),
          onChanged: (text) => setState(() => weights[label] = text),
          autovalidateMode: AutovalidateMode.onUserInteraction,
          validator: (text) => parsePortion(text) == null ? 'Enter a positive weight (up to 10000 g)' : null,
        ),
      ],
      const SizedBox(height: 12),
      if (valid) ...[
        const Divider(),
        for (final item in items) Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('${nameOf(item['food'] as String)}: ${f1(item['kcal'] as num)} kcal; protein ${f1(item['protein'] as num)} g; carbs ${f1(item['carbs'] as num)} g; fat ${f1(item['fat'] as num)} g')),
        const Text('Estimated meal total', style: TextStyle(fontWeight: FontWeight.bold)),
        totals(items),
      ],
      const SizedBox(height: 12),
      const Text('Unselected ingredients are not included. If the reference recipe differs from your meal, estimates may be inaccurate.'),
      if (historyError != null) Text(historyError!, style: const TextStyle(color: Color(0xFFFFB4AB))),
      FilledButton.icon(
        onPressed: valid && historyReady && !saving && !saved ? saveMeal : null,
        icon: const Icon(Icons.save_outlined),
        label: Text(saved ? 'Saved to meal history' : saving ? 'Saving…' : 'Save meal')),
      if (!historyReady && historyError == null) const Text('Loading meal history…'),
    ]));
  }

  Widget historyView() => scrollPage(historyScroll, const PageStorageKey<String>('history'), [
      const Text('Meal history', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('Saved on this device. Nutrition values are reference estimates. No photo is stored in the journal.'),
      if (historyError != null) ...[
        Text(historyError!, style: const TextStyle(color: Color(0xFFFFB4AB))),
        if (!historyReady) TextButton(onPressed: loadHistory, child: const Text('Retry')),
      ],
      if (!historyReady && historyError == null) const LinearProgressIndicator(),
      if (historyReady && history.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No meals recorded yet.'))),
      for (final meal in history) panel(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text((meal['time'] as String).replaceFirst('T', ' ').split('.').first, style: const TextStyle(fontWeight: FontWeight.bold))),
          IconButton(onPressed: saving ? null : () => deleteMeal(meal['id'] as String), icon: const Icon(Icons.delete_outline), tooltip: 'Delete meal'),
        ]),
        for (final raw in (meal['items'] as List)) ...[
          Text('${nameOf(raw['food'] as String)} — ${f1(raw['grams'] as num)} g'),
          Text('${raw['reference']} (FDC ${raw['fdc']})', style: const TextStyle(fontSize: 12)),
        ],
        const Divider(),
        totals((meal['items'] as List).map((e) => Map<String,dynamic>.from(e as Map)).toList()),
      ])),
    ],
  );

  @override
  void dispose() {
    model?.close();
    scannerScroll.dispose();
    historyScroll.dispose();
    super.dispose();
  }

  Widget panel(Widget child) => Card(
    margin: const EdgeInsets.only(bottom: 16),
    color: const Color(0xF21B2B23),
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );

  Widget scrollPage(ScrollController controller, PageStorageKey<String> key, List<Widget> children) =>
    BotanicalBackdrop(child: SafeArea(child: RawScrollbar(
      controller: controller,
      thumbVisibility: true,
      interactive: true,
      thumbColor: const Color(0x99A8DEAD),
      thickness: 8,
      radius: const Radius.circular(6),
      crossAxisMargin: 3,
      scrollbarOrientation: ScrollbarOrientation.right,
      child: ListView(
        key: key,
        controller: controller,
        primary: false,
        physics: const ClampingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 8, 23, 24),
        children: children,
      ),
    )));

  @override
  Widget build(BuildContext context) {
    if (starting) return const LifestyleLaunch();
    final predictions = scores;
    final order = List<int>.generate(labels.length, (i) => i);
    if (predictions != null) order.sort((a,b) => predictions[b].compareTo(predictions[a]));
    final enabled = !busy && !saving && model != null;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF101B16),
        title: const Text('Lifestyle', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) { if (!busy && !saving) setState(() => tab = i); },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.document_scanner_outlined), label: 'Scanner'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Meal history'),
        ],
      ),
      body: tab == 1 ? historyView() : scrollPage(scannerScroll, const PageStorageKey<String>('scanner'), [
          const Text('Food scanner', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Row(children: [
            Icon(model != null ? Icons.check_circle_outline : Icons.info_outline, color: accent, size: 18),
            const SizedBox(width:8),
            Expanded(child: Text(model != null ? 'MobileNetV3-Small ready'
                : busy ? 'Loading recognition model…' : 'Model unavailable')),
            if (model == null && !busy) TextButton(onPressed: loadModel, child: const Text('Retry')),
          ]),
          const SizedBox(height:16),
          panel(const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Photo tips', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
            SizedBox(height: 8),
            Text('• Use good lighting and avoid heavy shadows.\n• Keep the actual food clearly visible.\n• Focus on one item where possible; add other foods manually.\n• Avoid blurry images and distracting backgrounds.'),
          ])),
          panel(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ClipRRect(borderRadius: BorderRadius.circular(14), child:
              AspectRatio(aspectRatio:4/3, child: photo == null
                ? const ColoredBox(color: Color(0xFF101B16), child: Center(child: Column(
                    mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.restaurant_menu, size:54, color:accent),
                      SizedBox(height:12), Text('Choose a clear food photo'),
                    ],
                  )))
                : Image.memory(photo!, fit:BoxFit.contain))),
            const SizedBox(height:14),
            FilledButton.icon(onPressed:enabled ? () => pick(ImageSource.camera) : null,
              icon:const Icon(Icons.camera_alt_outlined), label:const Text('Take photo')),
            OutlinedButton.icon(onPressed:enabled ? () => pick(ImageSource.gallery) : null,
              icon:const Icon(Icons.photo_library_outlined),label:const Text('Upload from gallery')),
            if (busy) ...[const SizedBox(height:14),const LinearProgressIndicator()],
          ])),
          if (error != null) panel(Text(error!,style:const TextStyle(color:Color(0xFFFFB4AB)))),
          if (predictions != null) panel(Column(crossAxisAlignment:CrossAxisAlignment.start, children:[
            Text(predictions[order.first]>=threshold ? 'Suggested food: '+nameOf(labels[order.first])
                : 'Unable to identify confidently',
              style:const TextStyle(fontSize:20,fontWeight:FontWeight.bold)),
            const SizedBox(height:6),
            Text('Top score: '+(predictions[order.first]*100).toStringAsFixed(1)+'%'),
            const Text('Prototype threshold: 70%. High scores do not guarantee correctness.'),
            const SizedBox(height:14),
            for (final i in order) ...[
              Row(children:[Expanded(child:Text(nameOf(labels[i]))),
                Text((predictions[i]*100).toStringAsFixed(1)+'%')]),
              const SizedBox(height:4),
              LinearProgressIndicator(value:predictions[i].clamp(0.0,1.0).toDouble()),
              const SizedBox(height:12),
            ],
            Text('Model run: '+runMs!.toStringAsFixed(2)+' ms'),
            const Divider(height:28),
            if (predictions[order[1]] >= 0.20) ...[
              const Text('Several class scores are substantial. Check whether more than one food is visible. Scores do not establish multiple foods.',
                style: TextStyle(color: Color(0xFFFFD38A))),
              const SizedBox(height: 8),
            ],
            const Text('Confirm all supported foods visible in the meal',
              style: TextStyle(fontWeight: FontWeight.bold)),
            const Text('Only select foods you actually recognise. Do not infer ingredients from model scores.'),
            for (final label in labels)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(nameOf(label)),
                value: chosen.contains(label),
                onChanged: saving || saved || rejected ? null : (value) => setState(() {
                  if (value == true) { chosen.add(label); } else { chosen.remove(label); weights.remove(label); }
                  confirmed = false;
                }),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('None of these foods / cannot identify'),
              value: rejected,
              onChanged: saving || saved ? null : (value) => setState(() {
                rejected = value == true;
                if (rejected) { chosen.clear(); weights.clear(); confirmed = false; }
              }),
            ),
            FilledButton(
              onPressed: chosen.isEmpty || rejected || saving || saved ? null : () => setState(() => confirmed = true),
              child: const Text('Confirm selected foods')),
            if (rejected) const Text('No nutrition estimate will be made. Choose a new photo to try again.'),
            if (confirmed) Text('Confirmed: ${chosen.map(nameOf).join(', ')}'),
          ])),
          if (confirmed && !rejected) ...[nutritionPanel(), alternativesPanel()],
          const Text('Supported foods: French fries, ice cream, pizza, sushi and waffles.',
            style:TextStyle(color:Colors.white70)),
      ]),
    );
  }
}
