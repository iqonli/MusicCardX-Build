import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/fonts.dart';
import 'package:musiccardx/font_raster.dart';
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
  test('large font sizes survive config and preview restoration', () {
    final doc = CardDocument.fresh();
    doc.styles['titleValue']['size'] = 24000.0;
    doc.lyrics['size'] = 8000.0;
    doc.data['fontPreferences']['previewSize'] = 6000.0;
    final restored = CardDocument.fromJson(doc.data);
    expect(restored.styles['titleValue']['size'], 24000.0);
    expect(restored.lyrics['size'], 8000.0);
    expect(restored.data['fontPreferences']['previewSize'], 6000.0);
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
