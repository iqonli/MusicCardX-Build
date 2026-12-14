import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/font_raster.dart';
import 'package:musiccardx/font_style.dart';
import 'package:musiccardx/model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(CardDocument.initialize);

  test('overlap modes survive normalized configuration', () {
    for (final mode in fontOverlapModes.keys) {
      final doc = CardDocument.fresh();
      expect(doc.text('fontOverlapMode'), 'off');
      doc.data['fontOverlapMode'] = mode;
      expect(CardDocument.fromJson(doc.data).text('fontOverlapMode'), mode);
    }
    final invalid = CardDocument.fresh()..data['fontOverlapMode'] = 'unknown';
    expect(CardDocument.fromJson(invalid.data).text('fontOverlapMode'), 'off');
  });

  test('supersampling preserves real line metrics, advance and bearings', () {
    const style = TextStyle(fontSize: 32, height: 1.2);
    final metrics = originalTextMetrics(['Ab了'], style);
    final path = ui.Path()..addRect(const ui.Rect.fromLTWH(2, 9, 10, 20));
    final raster = FontRaster(null, path.getBounds(), const ui.Size(40, 80),
        metrics.baseline + 3, horizontalOriginShift: 7, paths: [path]);
    final aligned = alignToTextLayout(raster, ['Ab了'], style, 0);
    expect(aligned.baseline, metrics.baseline);
    expect(aligned.size.height, metrics.height);
    expect(aligned.size.width, metrics.width);
    expect(aligned.rect.left, -5);
    expect(aligned.horizontalOriginShift, 0);
    expect(aligned.rect.top, closeTo(6, 1e-8));
  });

  test('measuring explicit graphemes retains their horizontal advances', () {
    const style = TextStyle(fontSize: 30, height: 1.2);
    final a = originalTextMetrics(['A', 'g', '中'], style, spacing: 4);
    final b = originalTextMetrics(['A', 'g', '中'], style, spacing: 9);
    expect(b.width, closeTo(a.width + 10, 1e-8));
    expect(b.height, a.height);
    expect(b.baseline, a.baseline);
  });

  test('4x area average uses all 16 samples', () {
    final src = Uint8List(64);
    for (var i=0; i<5; i++) { src[i*4+3]=255; }
    expect(averageAlpha4x(src, 1, 1), [80,80,80,80]);
    expect(() => averageAlpha4x(src, 2, 1), throwsArgumentError);
  });

  test('only disabled and oversampling modes remain', () {
    expect(fontOverlapModes.keys.toList(), ['off', 'oversample']);
    for (final previous in ['flags', 'android', 'outline']) {
      final doc = CardDocument.fresh()..data['fontOverlapMode'] = previous;
      expect(CardDocument.fromJson(doc.data).text('fontOverlapMode'), 'oversample');
    }
    final other = CardDocument.fresh()..data['fontOverlapMode'] = 'unknown';
    expect(CardDocument.fromJson(other.data).text('fontOverlapMode'), 'off');
  });
}
