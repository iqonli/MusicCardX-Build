import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/fonts.dart';
import 'package:musiccardx/model.dart';
import 'package:musiccardx/renderer.dart';
import 'package:musiccardx/windows/font_family_dialog.dart';
import 'package:musiccardx/windows/foobar_inbox.dart';
import 'package:musiccardx/windows/native.dart';

const id = '0123456789abcdef0123456789abcdef';

Uint8List packet(Map<String, Object?> raw, {List<int> cover = const []}) {
  final json = utf8.encode(jsonEncode(raw));
  final out = Uint8List(16 + json.length + cover.length);
  out.setRange(0, 8, [77, 67, 88, 70, 66, 49, 0, 0]);
  ByteData.sublistView(out)
    ..setUint32(8, json.length, Endian.little)
    ..setUint32(12, cover.length, Endian.little);
  out.setRange(16, 16 + json.length, json);
  out.setRange(16 + json.length, out.length, cover);
  return out;
}

Map<String, Object?> offer({
  String request = id,
  Map<String, Object?> fields = const {'title': '会飞的猫', 'artist': '测试作者'},
}) => {
  'v': 1,
  'request': request,
  'source': 'foobar2000',
  'event': 'selection',
  'fields': fields,
  'lyrics': '第一行\n第二行',
  'cover': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'family picker preloads the current family and does not select weight',
    (t) async {
      final style = <String, dynamic>{
        'font': 'Font A',
        'weight': 575,
        'italic': true,
      };
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => TextButton(
              onPressed: () async {
                final choice = await showDialog<String>(
                  context: c,
                  builder: (_) => const WindowsFontFamilyDialog(
                    families: ['', 'Font A', 'Font B'],
                    initial: 'Font A',
                  ),
                );
                if (choice != null) applyWindowsFamily(style, choice);
              },
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await t.tap(find.text('打开'));
      await t.pumpAndSettle();
      final field = t.widget<TextField>(
        find.byKey(const ValueKey('desktop-font-family-filter')),
      );
      expect(field.controller!.text, 'Font A');
      expect(find.byType(Slider), findsNothing);
      expect(find.text('字重'), findsNothing);
      await t.enterText(find.byType(TextField), 'Font B');
      await t.pumpAndSettle();
      await t.tap(find.text('Font B').last);
      await t.tap(find.text('确定'));
      await t.pumpAndSettle();
      expect(style, {'font': 'Font B', 'weight': 575, 'italic': true});
    },
  );

  test(
    'same TTF bytes, face, weight and dimensions match both resolver paths',
    () async {
      await CardDocument.initialize();
      final chinese = ChineseConverter();
      await chinese.load();
      final file = File('test/fixtures/fonts/WeightVariable.ttf').absolute;
      final data = await file.readAsBytes();
      final face = Sfnt.inspect(data, 'WeightVariable.ttf').first;
      final hash = sha256.convert(data).toString();
      final repo = FontRepository.instance;
      final priorRoot = repo.root;
      final priorLocal = repo.local;
      final priorMode = repo.mode;
      final tmp = await Directory.systemTemp.createTemp('mcx-font-compare-');
      repo.root = tmp;
      repo.mode = 'local';
      repo.local = [
        {
          ...face,
          'id': 'fixture-android',
          'sha256': hash,
          'localPath': file.path,
        },
      ];
      final config = CardDocument.fresh();
      config.data['backgroundStyle'] = 'solid';
      config.data['solidHex'] = '#abcdef';
      config.data['exportScale'] = 1.25;
      config.data['fontOverlapMode'] = 'oversample';
      for (final style in config.styles.values) {
        style['font'] = 'fixture-android';
        style['weight'] = 575;
        style['size'] = 31;
        style['text'] = 'AAAA AAA';
        style['colorHex'] = '#000000';
      }
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(windows, (call) async {
        if (call.method == 'uiFont') return 'Segoe UI';
        if (call.method == 'fontFamilies') return ['MCX Windows Fixture'];
        if (call.method == 'fontFaces') {
          return [
            {'sourceFile': file.path, 'faceIndex': face['faceIndex']},
          ];
        }
        return null;
      });
      try {
        final androidFont = await repo.resolve(
          'fixture-android',
          weight: 575,
          italic: false,
        );
        final android = await CardRenderer(
          chinese,
          FontRegistry(),
        ).render(config);
        final androidPixels = await android.png();
        final androidSize = android.size;
        android.image.dispose();
        windowsDesktop = true;
        for (final style in config.styles.values) {
          style['font'] = 'MCX Windows Fixture';
        }
        final desktopFont = await repo.resolve(
          'MCX Windows Fixture',
          weight: 575,
          italic: false,
        );
        expect(desktopFont.source?['sha256'], hash);
        expect(desktopFont.family, androidFont.family);
        expect(desktopFont.weight, androidFont.weight);
        expect(desktopFont.variations, androidFont.variations);
        final desktop = await CardRenderer(
          chinese,
          FontRegistry(),
        ).render(config);
        expect(desktop.size, androidSize);
        expect(desktop.image.height, 500);
        expect(
          sha256.convert(await desktop.png()),
          sha256.convert(androidPixels),
        );
        desktop.image.dispose();
      } finally {
        windowsDesktop = false;
        repo.root = priorRoot;
        repo.mode = priorMode;
        repo.local = priorLocal;
        messenger.setMockMethodCallHandler(windows, null);
        await tmp.delete(recursive: true);
      }
    },
  );

  test('bridge rejects inconsistent protocol, unapproved paths and oversize bounds', () {
    expect(decodeFoobarPacket(id, packet(offer())).fields['title'], '会飞的猫');
    expect(
      () => decodeFoobarPacket(id, packet(offer(request: 'something'))),
      throwsFormatException,
    );
    expect(
      () => decodeFoobarPacket(id, packet(offer(fields: {'path': 'C:\\test'}))),
      throwsFormatException,
    );
    expect(
      () => decodeFoobarPacket(
        id,
        packet({...offer(), 'cover': true}, cover: [0, 1, 2]),
      ),
      throwsFormatException,
    );
    final invalid = packet(offer());
    ByteData.sublistView(invalid)
        .setUint32(8, foobarMaxMetadata + 1, Endian.little);
    expect(() => decodeFoobarPacket(id, invalid), throwsFormatException);
  });

  test('bridge requires acceptance and leaves an explicit receipt', () async {
    final temp = await Directory.systemTemp.createTemp('mcx-bridge-');
    addTearDown(() => temp.delete(recursive: true));
    final inbox = FoobarInbox(temp);
    final base = inbox.root.path;
    await Directory('$base/inbox').create(recursive: true);
    await Directory('$base/receipts').create();
    await File('$base/inbox/$id.mcxb').writeAsBytes(packet(offer()));
    await inbox.poll((input) async => false);
    expect(await File('$base/receipts/$id.txt').readAsString(), 'declined');
    expect(await File('$base/inbox/$id.mcxb').exists(), false);
    expect(await Directory('$base/inbox').list().length, 0);
  });
}
