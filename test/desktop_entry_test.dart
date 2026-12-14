import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/desktop/platform_io.dart';
import 'package:musiccardx/main.dart' as app;

void main() {
  testWidgets(
    'Windows entry reads 1.5.1 state and exports from the workbench',
    (tester) async {
      final sandbox = Directory.systemTemp.createTempSync('mcx-entry-');
      final portable = Directory('${sandbox.path}/app/Config')
        ..createSync(recursive: true);
      final images = Directory('${sandbox.path}/images')..createSync();
      final state = File('${portable.path}/state.json');
      state.writeAsStringSync(
        jsonEncode({
          'style': {},
          'musicCardXVersion': '1.5.1',
          'textAlignMode': 'center',
          'fontOverlapMode': 'outline',
          'fields': {'title': '启动回归'},
          'imageFolder': images.path,
          'exportScale': 1.25,
          'backgroundStyle': 'solid',
        }),
      );

      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      PlatformIO.debugWindows = true;
      messenger.setMockMethodCallHandler(PlatformIO.desktop, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'locations':
            return {
              'exe': portable.parent.path,
              'appData': '${sandbox.path}/local',
            };
          case 'getRenderer':
            return 'Skia';
          case 'getGpuPreference':
            return true;
          case 'systemFontFiles':
            return <String>[];
          case 'replaceFile':
            final args = call.arguments as Map;
            final dest = File(args['to'] as String);
            if (await dest.exists()) await dest.delete();
            await File(args['from'] as String).rename(dest.path);
        }
        return null;
      });
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        messenger.setMockMethodCallHandler(PlatformIO.desktop, null);
        PlatformIO.debugWindows = null;
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });

      // Give the real file I/O, Flutter image encoding and engine callbacks time to
      // finish outside the widget test's fake clock; pump the frames in order.
      Future<void> until(bool Function() condition, String label) async {
        for (var i = 0; !condition() && i < 160; i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump(const Duration(milliseconds: 25));
        }
        expect(condition(), isTrue, reason: label);
      }

      app.main();
      await tester.pump();
      await until(
        () => calls.any((c) => c.method == 'editorReady'),
        'native readiness handshake',
      );
      final preview = calls.firstWhere((c) => c.method == 'preview');
      expect((preview.arguments as Map)['show'], true);
      expect((preview.arguments as Map)['height'], 500);
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.text('快速保存'), findsOneWidget);
      await tester.tap(find.text('快速保存'));
      await tester.pump();
      File? output;
      await until(() {
        output = images
            .listSync()
            .whereType<File>()
            .where((f) => f.lengthSync() > 24)
            .firstOrNull;
        return output != null &&
            find.textContaining('已保存').evaluate().isNotEmpty;
      }, 'PNG saved by actual workbench action');
      final png = output!.readAsBytesSync();
      final header = ByteData.sublistView(png);
      expect(png.take(8), orderedEquals([137, 80, 78, 71, 13, 10, 26, 10]));
      expect(header.getUint32(20), 500);

      final channel = PlatformIO.desktop.name;
      const codec = StandardMethodCodec();
      var closeAcknowledged = false;
      await tester.runAsync(() async {
        await messenger.handlePlatformMessage(
          channel,
          codec.encodeMethodCall(const MethodCall('closing')),
          (data) {
            if (data != null) codec.decodeEnvelope(data);
            closeAcknowledged = true;
          },
        );
      });
      expect(closeAcknowledged, isTrue);
      final saved = jsonDecode(state.readAsStringSync()) as Map;
      expect(saved['musicCardXVersion'], '1.5.3');
      expect(saved['textAlignMode'], 'middle');
      expect(saved['fontOverlapMode'], 'oversample');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
