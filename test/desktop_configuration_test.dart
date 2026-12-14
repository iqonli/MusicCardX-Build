import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/desktop/config_import.dart';
import 'package:musiccardx/export_filename.dart';
import 'package:musiccardx/image_export.dart';
import 'package:musiccardx/model.dart';

Uint8List _utf16WithBom(String text, Endian order) {
  final bytes = ByteData(2 + text.length * 2)..setUint16(0, 0xfeff, order);
  for (var i = 0; i < text.length; i++) {
    bytes.setUint16(2 + i * 2, text.codeUnitAt(i), order);
  }
  return bytes.buffer.asUint8List();
}

// Deliberately independent of fresh() so an upstream default change cannot
// rewrite the legacy input under the test.
Map<String, dynamic> _legacy() => {
  'musicCardXVersion': '1.5.1',
  'styleSchemaVersion': 16,
  'musicCardXSchemaVersion': 1,
  'desktopUiFontName': 'Microsoft YaHei UI',
  'displayFontName': 'mobile-font-id',
  'textAlignMode': 'center',
  'backgroundStyle': 'mist',
  'backgroundBlurStrengths': {'mist': 42, 'fusionClassic': 87},
  'seed': '00011002',
  'imageFormat': 'jpg',
  'jpegQuality': 82,
  'exportScale': 1.75,
  'imageFilename': '%title%-%seed%',
  'coverShape': 'individual',
  'coverShapeParameters': {
    'individual': {
      'cornerTL': 17,
      'cornerTR': 25,
      'cornerBR': 8,
      'cornerBL': 0,
    },
    'quadratic': {'coverCornerRadius': 24, 'cornerTension': .72},
  },
  'fields': {
    'title': '旧档 🎵',
    'artist': ['A', 'B'],
    'tracknumber': '7',
    'custom': 'XYZ',
  },
  'disabledSongFields': ['tracknumber'],
  'style': {
    'titleValue': {
      'font': 'SimSun',
      'weight': 600,
      'italic': true,
      'letterSpacing': -1,
      'colorHex': '#ABCDEF',
      'text': '%title%',
    },
  },
  'lyrics': {
    'enabled': true,
    'text': '第一行\n第二行',
    'weight': 450,
    'letterSpacing': '',
    'dividerEnabled': true,
    'dividerTopOpacity': 112,
    'dividerMiddleHex': '#FFCC99',
  },
  'fontPreferences': {
    'mode': 'ezcd',
    'tree': 'content://tree/shared',
    'previewSize': 76,
    'sample': '预览ABC',
  },
};

Map<String, dynamic> _current() => {
  'fields': {
    'title': '正在编辑',
    'artist': ['甲', '乙'],
  },
  'imageFolder': r'D:\音乐\输出',
  'coverPath': r'D:\音乐\唱片.jpg',
  'coverSource': {'path': r'D:\音乐\唱片.jpg', 'album': '本机专辑', 'artist': '本机艺人'},
  'desktopUiFontName': 'Local UI',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(CardDocument.initialize);

  group('desktop import byte boundary', () {
    test(
      'UTF-8 and both UTF-16 BOM orders preserve CJK and surrogate pairs',
      () {
        final expected = _legacy();
        final text = jsonEncode(expected);
        final bytes = utf8.encode(text);
        for (final input in [
          Uint8List.fromList(bytes),
          Uint8List.fromList([0xef, 0xbb, 0xbf, ...bytes]),
          _utf16WithBom(text, Endian.little),
          _utf16WithBom(text, Endian.big),
        ]) {
          expect(decodeDesktopJson(input), expected);
        }
      },
    );

    test(
      'rejects malformed or non-object JSON rather than resetting a card',
      () {
        for (final input in [
          Uint8List(0),
          Uint8List.fromList([0xff]),
          Uint8List.fromList(utf8.encode('{"style":')),
          Uint8List.fromList(utf8.encode('null')),
          Uint8List.fromList(utf8.encode('[{"style":{}}]')),
        ]) {
          expect(() => decodeDesktopJson(input), throwsFormatException);
        }
      },
    );

    test('8 MiB limit is inclusive, measured in bytes before parsing', () {
      const limit = 8 * 1024 * 1024;
      final bytes = Uint8List(limit + 1)..fillRange(0, limit + 1, 0x20);
      bytes.setRange(0, 2, const [0x7b, 0x7d]);
      expect(
        decodeDesktopJson(Uint8List.sublistView(bytes, 0, limit)),
        isEmpty,
      );
      expect(() => decodeDesktopJson(bytes), throwsFormatException);
    });
  });

  group('1.5.1 Windows to shared 1.5.3 schema', () {
    test('legacy desktop values survive migration and a second save/load', () {
      final raw = _legacy();
      final doc = CardDocument.fromJson(
        prepareDesktopConfiguration(raw, _current(), pathExists: (_) => false),
      );
      expect(doc.text('musicCardXVersion'), '1.5.3');
      expect(doc.text('desktopUiFontName'), 'Microsoft YaHei UI');
      expect(doc.text('displayFontName'), 'mobile-font-id');
      expect(doc.data['fontPreferences'], raw['fontPreferences']);
      expect(doc.text('textAlignMode'), 'middle');
      expect(doc.text('fontOverlapMode'), 'off');
      expect(doc.data['style'].keys, containsAll(styleLabels.keys));
      final row = doc.styles['titleValue'] as Map;
      expect(row['weight'], 600);
      expect(row['font'], 'SimSun');
      expect(row['letterSpacing'], -1);
      expect(row['italic'], isTrue);
      expect(row['colorHex'], '#abcdef');
      expect(doc.lyrics['weight'], 450);
      expect(doc.lyrics['letterSpacing'], '');
      expect(doc.lyrics['dividerMiddleHex'], '#ffcc99');
      expect(doc.lyrics['dividerTopOpacity'], 112);
      expect(doc.data['coverShapeParameters'], raw['coverShapeParameters']);
      expect(doc.data['blurStrength'], 42);
      expect(doc.fields['artist'], ['A', 'B']);
      expect(doc.fields['custom'], 'XYZ');
      expect(doc.fields.containsKey('tracknumber'), isFalse);
      expect(doc.n('exportScale'), 1.75);
      final options = ImageExportOptions.fromMap(doc.data);
      expect(options.quality, 82);
      expect(exportFilename(doc, options.format), '旧档 🎵-00011002.jpg');
      final again = CardDocument.fromJson(
        decodeDesktopJson(
          Uint8List.fromList(utf8.encode(jsonEncode(doc.data))),
        ),
      );
      expect(again.data, doc.data);
      again.setBackground('fusionClassic');
      expect(again.n('blurStrength'), 87);
    });

    test(
      'version alone does not select an old alignment or admit extra keys',
      () {
        final raw = _legacy()
          ..remove('textAlignMode')
          ..['desktopUiFontName'] = 7
          ..['fontOverlapMode'] = 'unknown'
          ..['unknownDesktopFlag'] = true;
        final doc = CardDocument.fromJson(raw);
        expect(doc.text('textAlignMode'), 'baseline');
        expect(doc.text('fontOverlapMode'), 'off');
        expect(doc.text('desktopUiFontName'), isEmpty);
        expect(doc.data.containsKey('unknownDesktopFlag'), isFalse);
        expect(
          () => CardDocument.fromJson({'noStyle': 1}),
          throwsFormatException,
        );
      },
    );

    test(
      'four alignments and all historical correction aliases are stable',
      () {
        for (final alignment in ['baseline', 'top', 'middle', 'bottom']) {
          for (final mode in [
            'flags',
            'android',
            'outline',
            'oversample',
            'off',
          ]) {
            final raw = _legacy()
              ..['musicCardXVersion'] = '1.5.3'
              ..['textAlignMode'] = alignment
              ..['fontOverlapMode'] = mode;
            final doc = CardDocument.fromJson(raw);
            expect(doc.text('textAlignMode'), alignment);
            expect(
              doc.text('fontOverlapMode'),
              mode == 'off' ? 'off' : 'oversample',
            );
          }
        }
      },
    );
  });

  group('desktop configuration versus machine-local state', () {
    test('missing fields are preserved without mutating either source', () {
      final raw = <String, dynamic>{'style': <String, dynamic>{}};
      final current = _current();
      final before = deepCopy(current);
      final prepared = prepareDesktopConfiguration(
        raw,
        current,
        pathExists: (_) => false,
      );
      expect(raw, {'style': <String, dynamic>{}});
      expect(current, before);
      final doc = CardDocument.fromJson(prepared);
      for (final key in before.keys) {
        expect(doc.data[key], before[key], reason: key);
      }
    });

    test('unavailable foreign paths keep local cover metadata and output', () {
      final raw = _legacy()
        ..remove('desktopUiFontName')
        ..['imageFolder'] = '/storage/emulated/0/Pictures'
        ..['coverPath'] = '/data/user/0/files/covers/import.image'
        ..['coverSource'] = {
          'path': '/data/user/0/files/covers/import.image',
          'artist': '来自手机',
          'album': '手机专辑',
        };
      final current = _current();
      final doc = CardDocument.fromJson(
        prepareDesktopConfiguration(raw, current, pathExists: (_) => false),
      );
      for (final key in [
        'coverPath',
        'coverSource',
        'imageFolder',
        'desktopUiFontName',
      ]) {
        expect(doc.data[key], current[key], reason: key);
      }
      expect(doc.fields['title'], '旧档 🎵');
    });

    test('explicit clears are not mistaken for absent fields', () {
      final raw = _legacy()
        ..['fields'] = <String, dynamic>{}
        ..['coverPath'] = ''
        ..['imageFolder'] = ''
        ..['desktopUiFontName'] = '';
      final doc = CardDocument.fromJson(
        prepareDesktopConfiguration(raw, _current(), pathExists: (_) => false),
      );
      expect(doc.fields, isEmpty);
      expect(doc.text('coverPath'), isEmpty);
      expect(doc.text('imageFolder'), isEmpty);
      expect(doc.text('desktopUiFontName'), isEmpty);
      expect(mapv(doc.data['coverSource'])['album'] ?? '', isEmpty);
    });

    test(
      'portable relative cover and matching source follow the JSON parent',
      () {
        final dir = Directory.systemTemp.createTempSync('mcx json 配置 ');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File.fromUri(dir.uri.resolve('covers/card.image'));
        file.parent.createSync();
        file.writeAsBytesSync([0, 1, 2]);
        final raw = _legacy()
          ..['coverPath'] = 'covers/card.image'
          ..['coverSource'] = {
            'path': 'covers/card.image',
            'album': '新专辑',
            'artist': '新艺人',
          };
        final prepared = prepareDesktopConfiguration(
          raw,
          _current(),
          sourceDirectory: dir.path,
          pathExists: (path) => File(path).existsSync(),
        );
        final doc = CardDocument.fromJson(prepared);
        expect(File(doc.text('coverPath')).absolute.uri, file.absolute.uri);
        final source = mapv(doc.data['coverSource']);
        expect(source['path'], doc.text('coverPath'));
        expect(source['album'], '新专辑');
        expect(source['artist'], '新艺人');
        expect(raw['coverPath'], 'covers/card.image');
        expect((raw['coverSource'] as Map)['path'], 'covers/card.image');
      },
    );
  });
}
