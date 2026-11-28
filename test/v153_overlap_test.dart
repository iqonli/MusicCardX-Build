import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:musiccardx/fonts.dart';
import 'package:musiccardx/font_raster.dart';
import 'package:musiccardx/font_overlap.dart';
import 'package:musiccardx/font_style.dart';
import 'package:musiccardx/model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(CardDocument.initialize);
  test('all overlap modes survive configuration normalization', () {
    for (final mode in fontOverlapModes.keys) {
      final doc = CardDocument.fresh();
      expect(doc.text('fontOverlapMode'), 'off');
      doc.data['fontOverlapMode'] = mode;
      expect(CardDocument.fromJson(doc.data).text('fontOverlapMode'), mode);
    }
    final invalid = CardDocument.fresh()..data['fontOverlapMode'] = 'unknown';
    expect(CardDocument.fromJson(invalid.data).text('fontOverlapMode'), 'off');
  });
  test('baseline mode defaults, import and invalid values', () {
    final doc = CardDocument.fresh();
    expect(doc.text('textBaselineMode'), 'unified');
    doc.data['textBaselineMode'] = 'legacy';
    expect(CardDocument.fromJson(doc.data).text('textBaselineMode'), 'legacy');
    doc.data.remove('textBaselineMode');
    expect(CardDocument.fromJson(doc.data).text('textBaselineMode'), 'unified');
    doc.data['textBaselineMode'] = 'invalid';
    expect(CardDocument.fromJson(doc.data).text('textBaselineMode'), 'unified');
  });
  test('unified line box retains native shape and allows overflow', () {
    for (final size in [0.001, 28.0, 100.0, 1000.0]) {
      expect(unifiedTextHeight(size), closeTo(size * 1.2, 1e-8));
      expect(unifiedTextBaseline(size), closeTo(size * 0.98, 1e-8));
    }
    final path = ui.Path()..addRect(const ui.Rect.fromLTWH(1, -120, 15, 310));
    final source = FontRaster(null, path.getBounds(), const ui.Size(30, 200),
        150, paths: [path]);
    final aligned = alignToUnifiedBaseline(source, ['Ag了'],
        const TextStyle(fontSize: 100, height: 1.2), 0);
    expect(aligned.size.height, 120);
    expect(aligned.baseline, 98);
    expect(aligned.rect.top, -172);
    expect(aligned.paths.single.getBounds().height, 310);
    expect(aligned.rect.bottom, greaterThan(120));
  });
  test('unified mode restores negative horizontal bearings only in new layout', () {
    final path = ui.Path()..addRect(const ui.Rect.fromLTWH(0, 5, 20, 40));
    final source = FontRaster(null, path.getBounds(), const ui.Size(40, 80),
        60, paths: [path], horizontalOriginShift: 7);
    final legacy = source.alignVertical(60, 80);
    expect(legacy.rect.left, 0);
    expect(legacy.horizontalOriginShift, 7);
    final aligned = alignToUnifiedBaseline(source, ['A'],
        const TextStyle(fontSize: 50, height: 1.2), 0);
    expect(aligned.rect.left, -7);
    expect(aligned.paths.single.getBounds().left, -7);
    expect(aligned.horizontalOriginShift, 0);
    expect(aligned.baseline, 49);
    expect(aligned.size.height, 60);
  });
  test('overlap flag detection excludes non-glyf OpenType fonts', () {
    final header = Uint8List(28);
    final bytes = ByteData.sublistView(header);
    bytes.setUint16(4, 1);
    bytes.setUint32(12, 0x43464620); // CFF tag
    expect(hasTrueTypeOverlapFlags(header), false);
    final glyf = File('test/fixtures/fonts/Regular.ttf').readAsBytesSync();
    expect(hasTrueTypeOverlapFlags(Sfnt.face(glyf, 0)), true);
  });
  test('static TrueType can receive overlap flags with valid checksum', () {
    final input = File('test/fixtures/fonts/Regular.ttf').readAsBytesSync();
    final row = Sfnt.inspect(input, 'Regular.ttf').first;
    final result = Sfnt.runtimeFace(input, 0, row, markOverlaps: true);
    expect(result, isNotEmpty);
    final sum = ByteData.sublistView(result);
    var checksum = 0;
    for (var i = 0; i < result.length; i += 4) {
      var word = 0;
      for (var j = 0; j < 4; j++) {
        word = (word << 8) | (i + j < result.length ? sum.getUint8(i + j) : 0);
      }
      checksum = (checksum + word) & 0xffffffff;
    }
    expect(checksum, 0xb1b0afba);
  });
  test('new raster modes retain original line height and baseline', () {
    final metrics = originalTextMetrics(['Ab了'], const TextStyle(fontSize: 32, height: 1.2));
    final path = ui.Path()..addRect(const ui.Rect.fromLTWH(2, 9, 10, 20));
    final source = FontRaster(null, path.getBounds(), const ui.Size(20, 50),
        metrics.baseline + 3, paths: [path]);
    final aligned = source.alignVertical(metrics.baseline, metrics.height);
    expect(aligned.baseline, metrics.baseline);
    expect(aligned.size.height, metrics.height);
    expect(aligned.size.width, 20);
    expect(aligned.rect.top, closeTo(6, 1e-8));
    expect(aligned.paths.single.getBounds().top, closeTo(6, 1e-8));
  });
  test('alignment preserves reference layout width as well as height', () {
    final path = ui.Path()..addRect(const ui.Rect.fromLTWH(1, 5, 10, 15));
    final source = FontRaster(null, path.getBounds(), const ui.Size(40, 60),
      30, paths: [path]);
    final aligned = source.alignVertical(25, 45, layoutWidth: 37);
    expect(aligned.size, const ui.Size(37, 45));
    expect(aligned.baseline, 25);
    expect(aligned.paths.single.getBounds().top, 0);
  });
  test('visible ink alignment corrects residual offset even with equal baselines', () {
    const reference = ui.Rect.fromLTRB(4, 8, 24, 30);
    const moved = ui.Rect.fromLTRB(4, 10, 24, 32);
    expect(verticalInkShift(reference, moved, 0), -2);
    expect(verticalInkShift(moved, reference, 0), 2);
    expect(verticalInkShift(reference, null, -3), -3);
    expect(verticalInkShift(reference, reference, 4), 0);
  });
  test('4x area average uses all 16 samples', () {
    final src = Uint8List(64);
    for (var i=0; i<5; i++) { src[i*4+3]=255; }
    expect(averageAlpha4x(src, 1, 1), [80,80,80,80]);
    expect(() => averageAlpha4x(src, 2, 1), throwsArgumentError);
  });
  test('real wght fixture overlap marking keeps variation metadata and checksums', () {
    final input = File('test/fixtures/fonts/WeightVariable.ttf').readAsBytesSync();
    final original = Uint8List.fromList(input);
    final row = Sfnt.inspect(input, 'WeightVariable.ttf').first;
    final result = Sfnt.runtimeFace(input, 0, row, markOverlaps: true);
    expect(input, original);
    expect(fontAxes(Sfnt.inspect(result, 'WeightVariable.ttf').first), fontAxes(row));
    var sum = 0;
    for (var i=0; i<result.length; i+=4) {
      var v = 0;
      for (var j=0; j<4; j++) { v = (v<<8) | (i+j<result.length ? result[i+j] : 0); }
      sum = (sum+v)&0xffffffff;
    }
    expect(sum, 0xb1b0afba);
  });
  test('outline union remains valid at very different sizes and skew', () {
    final data = Float32List.fromList([
      0, 0,0,0, 1,2,0, 1,2,2, 1,0,2, 4,
      0,1,0, 1,3,0, 1,3,2, 1,1,2, 4,
    ]);
    for (final size in [0.001, 1.0, 100.0, 10000.0]) {
      final path = mergeGlyphOutline(data, size, -0.2);
      expect(path.contains(ui.Offset(size * 1.3, size)), true);
      expect(path.contains(ui.Offset(size * 3.5, size)), false);
    }
  });
  test('nonzero outline merge retains overlapping fill and inner hole', () {
    final path = mergeGlyphOutline(Float32List.fromList([
      0, 0,0,0, 1,2,0, 1,2,2, 1,0,2, 4,
      0,1,0, 1,3,0, 1,3,2, 1,1,2, 4,
      0,.2,.2, 1,.2,.8, 1,.8,.8, 1,.8,.2, 4,
    ]), 100, 0);
    expect(path.contains(const ui.Offset(150,100)), true);
    expect(path.contains(const ui.Offset(50,50)), false);
    expect(path.contains(const ui.Offset(250,100)), true);
  });
}
