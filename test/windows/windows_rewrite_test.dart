import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/model.dart';
import 'package:musiccardx/renderer.dart';
import 'package:musiccardx/windows/music_input.dart';
import 'package:musiccardx/windows/native.dart';
import 'package:musiccardx/windows/render_budget.dart';
import 'package:musiccardx/windows/storage.dart';
import 'package:musiccardx/windows/workbench.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows reserved filenames and Unicode', () {
    expect(windowsSafeFilename('爱/来:自.png', 'png'), '爱_来_自.png');
    expect(windowsSafeFilename('NUL.other.jpg', 'jpg'), '_NUL.other.jpg');
    expect(windowsSafeFilename(' .png', 'png'), 'MusicCardX.png');
  });
  test(
    'portable/AppData migration preserves data and original copies',
    () async {
      final temp = await Directory.systemTemp.createTemp('mcx-store');
      addTearDown(() => temp.delete(recursive: true));
      final bin = Directory('${temp.path}/中文 路径');
      final data = Directory('${temp.path}/Local App Data');
      final s = WindowsStore(bin, data);
      await s.init();
      final cover = File('${s.root.path}/covers/封面.png');
      await cover.parent.create();
      await cover.writeAsBytes([1, 2, 3]);
      final state = jsonEncode({
        'coverPath': cover.path,
        'coverSource': {'path': cover.path},
        'textAlignMode': 'baseline',
        'fontOverlapMode': 'oversample',
        'exportScale': 1.25,
        'styles': {
          'titleValue': {'weight': 544},
        },
      });
      await s.saveState(state);
      await s.savePreset('带 / 斜线的名字', state);
      await s.renamePreset('带 / 斜线的名字', '第二个配置');
      await s.switchTo(WindowsStorageMode.appData, state);
      final recovered = WindowsStore(bin, data);
      await recovered.init();
      expect(recovered.mode, WindowsStorageMode.appData);
      final result = jsonDecode((await recovered.loadState())!) as Map;
      expect(result['coverPath'], contains('Local App Data'));
      expect(result['coverSource']['path'], result['coverPath']);
      expect(await File(result['coverPath']).readAsBytes(), [1, 2, 3]);
      expect(await cover.exists(), isTrue);
      expect(result['textAlignMode'], 'baseline');
      expect(result['fontOverlapMode'], 'oversample');
      expect(result['styles']['titleValue']['weight'], 544);
      expect(await s.listPresets(), ['第二个配置']);
      expect(await s.loadPreset('第二个配置'), contains('Local App Data'));
      await s.switchTo(WindowsStorageMode.portable, (await s.loadState())!);
      expect(jsonDecode((await s.loadState())!)['coverPath'], cover.path);
    },
  );
  test('failed migration and invalid save preserve original state', () async {
    final t = await Directory.systemTemp.createTemp('mcx-store');
    addTearDown(() => t.delete(recursive: true));
    final s = WindowsStore(
      Directory('${t.path}/Program'),
      Directory('${t.path}/Destination'),
    );
    await s.init();
    await s.saveState('{"lyrics":{"text":"原样"}}');
    await File(s.appData.path).writeAsString('unavailable');
    await expectLater(
      s.switchTo(WindowsStorageMode.appData, '{}'),
      throwsA(isA<FileSystemException>()),
    );
    expect(s.mode, WindowsStorageMode.portable);
    await expectLater(s.saveState('[]'), throwsFormatException);
    expect(await s.loadState(), '{"lyrics":{"text":"原样"}}');
  });
  test('well-bounded Bridge input and immutable normalized data', () {
    final raw = Uint8List.fromList([8, 1]);
    final value = DesktopMusicInput(
      source: ' foo ',
      fields: {'TItLe': '测试', 'fake': 'no'},
      cover: raw,
    );
    raw[0] = 0;
    expect(value.cover!.first, 8);
    expect(value.source, 'foo');
    expect(value.fields['title'], '测试');
    expect(value.fields['fake'], 'no');
    expect(() => value.fields['title'] = 'tampered', throwsUnsupportedError);
  });
  test(
    'Win32 native background budget prioritizes edits over queued gallery work',
    () async {
      final budget = WindowsRenderBudget(1);
      final log = <String>[];
      final release = Completer<void>();
      final first = budget.run((threads) async {
        expect(threads, 1);
        log.add('active');
        await release.future;
      }, background: true);
      final gallery = budget.run((_) async {
        log.add('queued gallery');
      }, background: true);
      final editor = budget.run((_) async {
        log.add('foreground');
      }, background: false);
      expect(log, ['active']);
      release.complete();
      await Future.wait([first, gallery, editor]);
      expect(log, ['active', 'foreground', 'queued gallery']);
    },
  );
  testWidgets('wheel interpolates without jumping or drifting', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: WindowsWheelScroll(
          storageKey: 'test',
          children: List.generate(
            75,
            (i) => SizedBox(height: 64, child: Text('第$i行')),
          ),
        ),
      ),
    );
    final state = tester.state<ScrollableState>(find.byType(Scrollable));
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(300, 200),
        scrollDelta: Offset(0, 120),
      ),
    );
    expect(state.position.pixels, 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(state.position.pixels, inExclusiveRange(0, 120));
    await tester.pumpAndSettle();
    expect(state.position.pixels, 120);
    await tester.pump(const Duration(milliseconds: 250));
    expect(state.position.pixels, 120);
  });
  test(
    'bounded preview retains full-size metadata, export stays full',
    () async {
      await CardDocument.initialize();
      final doc = CardDocument.fresh();
      doc.data['exportScale'] = 1.25;
      doc.data['backgroundStyle'] = 'solid';
      final chinese = ChineseConverter();
      await chinese.load();
      final renderer = CardRenderer(chinese, FontRegistry());
      final small = await renderer.render(doc, previewSide: 280);
      final full = await renderer.render(doc);
      expect(small.image.width, lessThanOrEqualTo(280));
      expect(small.image.height, lessThanOrEqualTo(280));
      expect(small.fullSize, full.size);
      expect(small.isDownsampled, isTrue);
      expect(full.image.height, 500);
      small.image.dispose();
      full.image.dispose();
      renderer.clearBackgroundCache();
    },
  );
}
