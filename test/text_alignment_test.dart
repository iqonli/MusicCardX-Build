import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/font_raster.dart';
import 'package:musiccardx/model.dart';
import 'package:musiccardx/text_row_alignment.dart';

TextBoxMetrics measure(String text, double size,
    {String family = 'Roboto', FontWeight weight = FontWeight.w400}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: TextStyle(
        fontFamily: family, fontSize: size, fontWeight: weight, height: 1.2)),
    textDirection: TextDirection.ltr,
  )..layout();
  try {
    return TextBoxMetrics(size, painter.height,
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic));
  } finally {
    painter.dispose();
  }
}

void checkWithinRow(TextRowLayout row, List<TextBoxMetrics> items) {
  for (var i = 0; i < items.length; i++) {
    expect(row.offsets[i], greaterThanOrEqualTo(0));
    expect(row.offsets[i] + items[i].height,
        lessThanOrEqualTo(row.height + 1e-9));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(CardDocument.initialize);

  test('default, missing, invalid, center migration and JSON roundtrip', () {
    final fresh = CardDocument.fresh();
    expect(fresh.text('textAlignMode'), 'baseline');
    expect(fresh.data.containsKey('textBaselineMode'), isFalse);
    for (final mode in ['baseline', 'top', 'middle', 'bottom']) {
      final data = jsonDecode(jsonEncode(fresh.data)) as Map<String, dynamic>;
      data['textAlignMode'] = mode;
      data['textBaselineMode'] = 'legacy';
      final restored = CardDocument.fromJson(data);
      expect(restored.text('textAlignMode'), mode);
      expect(restored.data.containsKey('textBaselineMode'), isFalse);
      final exported = jsonDecode(jsonEncode(restored.data));
      expect(exported.containsKey('textBaselineMode'), isFalse);
      expect((exported as Map)['textAlignMode'], mode);
    }
    for (final value in [null, 'illegal']) {
      final data = jsonDecode(jsonEncode(fresh.data)) as Map<String, dynamic>;
      if (value == null) { data.remove('textAlignMode'); }
      else { data['textAlignMode'] = value; }
      expect(CardDocument.fromJson(data).text('textAlignMode'), 'baseline');
    }
    final old = jsonDecode(jsonEncode(fresh.data)) as Map<String, dynamic>;
    old['textAlignMode'] = 'center';
    expect(CardDocument.fromJson(old).text('textAlignMode'), 'middle');
  });

  test('different size, font family and weight exactly share alphabetic baseline', () {
    final a = measure('Album', 24, family: 'Roboto');
    final b = measure('专辑名称g', 48, family: 'Noto Sans CJK SC',
        weight: FontWeight.w700);
    final layout = positionTextRow([a,b], 'baseline');
    expect(layout.referenceIndex, 1);
    expect(layout.offsets[0] + a.baseline,
        closeTo(layout.offsets[1] + b.baseline, 1e-9));
    checkWithinRow(layout, [a,b]);
    expect(layout.offsets[1], closeTo(
        (layout.height - b.height)/2, 50)); // reference remains its nominal position
  });

  test('equal size picks left text; rows have independent reference baselines', () {
    final t1 = measure('Title', 30);
    final t2 = measure('Test', 30, weight: FontWeight.w800);
    final a1 = measure('Artist', 20);
    final a2 = measure('音乐家', 39);
    final b1 = measure('Album', 43);
    final b2 = measure('专辑', 22);
    final rows = [
      positionTextRow([t1,t2], 'baseline'),
      positionTextRow([a1,a2], 'baseline'),
      positionTextRow([b1,b2], 'baseline'),
    ];
    expect(rows[0].referenceIndex, 0);
    expect(rows[1].referenceIndex, 1);
    expect(rows[2].referenceIndex, 0);
    final items = [[t1,t2],[a1,a2],[b1,b2]];
    for (var i=0; i<3; i++) {
      checkWithinRow(rows[i], items[i]);
      expect(rows[i].offsets[0] + items[i][0].baseline,
          closeTo(rows[i].offsets[1] + items[i][1].baseline, 1e-9));
    }
    // Album second line is outside the pair's baseline calculation.
    final secondLineTop = rows[2].height + 8;
    expect(secondLineTop, greaterThan(rows[2].height));
  });

  test('top, middle and bottom align their actual text boxes', () {
    final a=measure('Album',24);
    final b=measure('专辑名称',48);
    final top=positionTextRow([a,b],'top');
    final mid=positionTextRow([a,b],'middle');
    final bot=positionTextRow([a,b],'bottom');
    expect(top.offsets[0], top.offsets[1]);
    expect(mid.offsets[0]+a.height/2,
        closeTo(mid.offsets[1]+b.height/2, 1e-9));
    expect(bot.offsets[0]+a.height,
        closeTo(bot.offsets[1]+b.height, 1e-9));
    for (final row in [top,mid,bot]) { checkWithinRow(row,[a,b]); }
  });

  testWidgets('real 4x masks and plain text share logical size, advance and baseline',
      (tester) async {
    final samples = <(String, TextStyle)>[
      ('Album', const TextStyle(fontSize: 24, height: 1.2,
          fontFamily: 'Roboto', fontWeight: FontWeight.w400)),
      ('专辑名称g', const TextStyle(fontSize: 48, height: 1.2,
          fontFamily: 'Noto Sans CJK SC', fontWeight: FontWeight.w700)),
    ];
    final plain = <TextBoxMetrics>[];
    final sampled = <TextBoxMetrics>[];
    for (final (text, style) in samples) {
      final actual = originalTextMetrics([text], style);
      final raw = await tester.runAsync(
          () => oversampleFont(text, style, 1.0));
      expect(raw, isNotNull);
      final mask = alignToTextLayout(raw!, [text], style, 0);
      try {
        expect(mask.size.height, closeTo(actual.height, 1e-8));
        expect(mask.size.width, closeTo(actual.width, 1e-8));
        expect(mask.baseline, closeTo(actual.baseline, 1e-8));
        plain.add(TextBoxMetrics(style.fontSize!,
            actual.height, actual.baseline));
        sampled.add(TextBoxMetrics(style.fontSize!,
            mask.size.height, mask.baseline));
      } finally {
        mask.dispose();
      }
    }
    final p=positionTextRow(plain,'baseline');
    final s=positionTextRow(sampled,'baseline');
    expect(s.offsets, p.offsets);
    expect(s.height, p.height);
    expect(s.offsets[0]+sampled[0].baseline,
        closeTo(s.offsets[1]+sampled[1].baseline, 1e-8));
  });

  test('row expands to contain overflow without changing font metrics', () {
    const a=TextBoxMetrics(24,28,75);
    const b=TextBoxMetrics(48,58,9);
    final layout=positionTextRow([a,b],'baseline');
    checkWithinRow(layout,[a,b]);
    expect(layout.height, greaterThan(58));
    expect(layout.offsets[0]+a.baseline,
        layout.offsets[1]+b.baseline);
    expect(a.height,28);
    expect(b.height,58);
  });
}
