import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/desktop/music_input.dart';
import 'package:musiccardx/desktop/platform_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bridge input normalizes without transport or editor mutation', () {
    final fields = <String, dynamic>{'TITLE': '测试', 'tracknumber': '3'};
    final input = MusicInput(source: 'unit', event: 'manual', fields: fields);
    expect(input.source, 'unit');
    expect(input.fields['title'], '测试');
    expect(fields.containsKey('TITLE'), true);
  });

  test(
    'Windows state, presets, cover metadata, migration and backup recovery',
    () async {
      final sandbox = await Directory.systemTemp.createTemp('MCX 中文路径 ');
      final exe = Directory('${sandbox.path}/绿色包')..createSync();
      final app = Directory('${sandbox.path}/用户')..createSync();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      PlatformIO.debugWindows = true;
      var failLocation = false;
      messenger.setMockMethodCallHandler(PlatformIO.desktop, (call) async {
        if (call.method == 'locations') {
          return {'exe': exe.path, 'appData': app.path};
        }
        if (call.method == 'replaceFile') {
          final a = call.arguments as Map;
          final dest = File(a['to'] as String);
          if (failLocation && dest.path.endsWith('location.json')) {
            throw PlatformException(code: 'test-injected-migration-failure');
          }
          if (await dest.exists()) await dest.delete();
          await File(a['from'] as String).rename(dest.path);
          return null;
        }
        throw MissingPluginException(call.method);
      });
      try {
        await PlatformIO.initialize();
        const io = PlatformIO();
        final root = (await io.invokeMethod<String>('storageRoot'))!;
        final image = File('$root/covers/test.image');
        await image.parent.create(recursive: true);
        await image.writeAsBytes([1, 2, 3]);
        Future<void> save(String title, {bool cover = false}) =>
            io.invokeMethod<void>('saveState', {
              'json': jsonEncode({
                'style': {},
                'fields': {'title': title},
                if (cover) 'coverPath': '$root/covers/test.image',
                if (cover)
                  'coverSource': {
                    'path': '$root/covers/test.image',
                    'album': '来源',
                  },
              }),
            });
        Future<dynamic> load() async =>
            jsonDecode((await io.invokeMethod<String>('loadState'))!);

        await save('中文', cover: true);
        final stored = jsonDecode(
          await File('$root/state.json').readAsString(),
        );
        expect(stored['coverPath'], 'covers/test.image');
        expect(stored['coverSource']['path'], 'covers/test.image');
        expect((await load())['coverPath'], '$root/covers/test.image');
        expect(
          (await load())['coverSource']['path'],
          '$root/covers/test.image',
        );

        await io.invokeMethod<void>('savePreset', {
          'name': '配置一',
          'json': '{"test":1}',
        });
        expect(
          await io.invokeListMethod<String>('listPresets'),
          contains('配置一'),
        );
        for (final name in ['../escape', 'NUL.data', '结尾.']) {
          await expectLater(
            io.invokeMethod<void>('savePreset', {'name': name, 'json': '{}'}),
            throwsFormatException,
          );
        }

        failLocation = true;
        await expectLater(
          PlatformIO.migrate(true),
          throwsA(isA<PlatformException>()),
        );
        expect(await io.invokeMethod<String>('storageRoot'), root);
        expect(await image.readAsBytes(), [1, 2, 3]);
        failLocation = false;
        final newRoot = await PlatformIO.migrate(true);
        expect(newRoot, contains('IQ Online Studio'));
        await PlatformIO.initialize();
        expect(await io.invokeMethod<String>('storageRoot'), newRoot);
        expect(
          await io.invokeMethod<String>('loadPreset', {'name': '配置一'}),
          '{"test":1}',
        );
        expect(
          (await load())['coverSource']['path'],
          '$newRoot/covers/test.image',
        );
        expect(await File('$newRoot/covers/test.image').readAsBytes(), [
          1,
          2,
          3,
        ]);

        // Well-formed but schema-invalid data must not shadow the good backup.
        await save('新值');
        await File('$newRoot/state.json').writeAsString('{}');
        await PlatformIO.initialize();
        expect((await load())['fields']['title'], '中文');
        await save('再写入');
        await File('$newRoot/state.json').writeAsString('broken');
        expect((await load())['fields']['title'], '中文');
      } finally {
        PlatformIO.debugWindows = null;
        messenger.setMockMethodCallHandler(PlatformIO.desktop, null);
        await sandbox.delete(recursive: true);
      }
    },
  );
}
