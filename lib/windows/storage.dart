import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

enum WindowsStorageMode { portable, appData }

/// Owns the Win desktop state. Never scans outside the two managed roots.
final class WindowsStore {
  WindowsStore(this.program, this.appData);
  factory WindowsStore.forExecutable() {
    final program = File(Platform.resolvedExecutable).parent;
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null || local.isEmpty) {
      throw const FileSystemException('Windows本地应用数据目录不可用');
    }
    return WindowsStore(
      program,
      Directory('$local/IQ Online Studio/MusicCardX'),
    );
  }
  final Directory program, appData;
  Directory get portable => Directory('${program.path}/Config');
  String get _installation => sha256
      .convert(utf8.encode(program.absolute.path.toLowerCase()))
      .toString()
      .substring(0, 24);
  File get _marker => File('${appData.path}/locations/$_installation.txt');
  WindowsStorageMode mode = WindowsStorageMode.portable;
  String? notice;
  Future<void> _tail = Future.value();
  Future<void>? _started;
  Directory get root =>
      mode == WindowsStorageMode.portable ? portable : appData;

  Future<void> init() => _started ??= _initialize();
  Future<void> _initialize() async {
    if (await _marker.exists() &&
        (await _marker.readAsString()).trim() == 'appData') {
      mode = WindowsStorageMode.appData;
    }
    try {
      await _verifyWritable(root);
    } on FileSystemException {
      if (mode == WindowsStorageMode.appData) rethrow;
      mode = WindowsStorageMode.appData;
      await _verifyWritable(root);
      notice = '程序目录不可写，本次使用 AppData。可在配置存储设置中切换。';
    }
  }

  static Future<void> _verifyWritable(Directory destination) async {
    await destination.create(recursive: true);
    final probe = await destination.createTemp('.mcx-write-');
    await probe.delete();
  }

  Future<T> _exclusive<T>(Future<T> Function() run) {
    final result = _tail.then((_) async {
      await init();
      return run();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static Map<String, dynamic> parseObject(String text) {
    final raw = jsonDecode(text);
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('配置须为 JSON 对象');
    }
    return raw;
  }

  static Future<void> write(File file, String text) async {
    await file.parent.create(recursive: true);
    final staging = await file.parent.createTemp('.mcx-save-');
    final next = File('${staging.path}/payload');
    try {
      await next.writeAsString(text, flush: true);
      await next.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  String _encodeManaged(String path) {
    final normalized = path.replaceAll('\\', '/');
    final anchor = '${root.absolute.path.replaceAll('\\', '/')}/covers/';
    if (!normalized.toLowerCase().startsWith(anchor.toLowerCase())) return path;
    final base = normalized.substring(anchor.length);
    return _safeBasename(base) ? '@MCX/covers/$base' : path;
  }

  String _decodeManaged(String path) {
    const prefix = '@MCX/covers/';
    if (!path.startsWith(prefix)) return path;
    final base = path.substring(prefix.length);
    return _safeBasename(base) ? '${root.path}/covers/$base' : '';
  }

  static bool _safeBasename(String s) =>
      s.isNotEmpty &&
      s != '.' &&
      s != '..' &&
      !s.contains(RegExp(r'[\\/:\x00-\x1f]'));

  String _document(String input, String Function(String) path) {
    final doc = parseObject(input);
    if (doc['coverPath'] case final String value) {
      doc['coverPath'] = path(value);
    }
    if (doc['coverSource'] case final Map source) {
      if (source['path'] case final String value) source['path'] = path(value);
    }
    return jsonEncode(doc);
  }

  File get _state => File('${root.path}/state.json');
  File get _presets => File('${root.path}/presets.json');
  Future<Map<String, dynamic>> _catalog() async =>
      await _presets.exists() ? parseObject(await _presets.readAsString()) : {};
  Future<String?> loadState() => _exclusive(
    () async => await _state.exists()
        ? _document(await _state.readAsString(), _decodeManaged)
        : null,
  );
  Future<void> saveState(String json) =>
      _exclusive(() => write(_state, _document(json, _encodeManaged)));
  Future<List<String>> listPresets() =>
      _exclusive(() async => (await _catalog()).keys.toList()..sort());
  Future<String?> loadPreset(String name) => _exclusive(() async {
    final raw = (await _catalog())[name];
    return raw is String ? _document(raw, _decodeManaged) : null;
  });
  Future<void> savePreset(String name, String json) => _exclusive(() async {
    final catalog = await _catalog();
    catalog[name] = _document(json, _encodeManaged);
    await write(_presets, jsonEncode(catalog));
  });
  Future<void> renamePreset(String from, String to) => _exclusive(() async {
    final catalog = await _catalog();
    if (catalog.containsKey(to)) throw const FormatException('已存在同名配置');
    if (!catalog.containsKey(from)) throw const FormatException('来源配置不存在');
    catalog[to] = catalog.remove(from);
    await write(_presets, jsonEncode(catalog));
  });
  Future<void> deletePreset(String name) => _exclusive(() async {
    final catalog = await _catalog();
    catalog.remove(name);
    await write(_presets, jsonEncode(catalog));
  });

  static const _managed = [
    'state.json',
    'presets.json',
    'covers',
    'update-source-history.json',
  ];
  Future<void> switchTo(WindowsStorageMode next, String latestState) =>
      _exclusive(() async {
        if (next == mode) return;
        final source = root;
        final destination = next == WindowsStorageMode.portable
            ? portable
            : appData;
        final state = _document(latestState, _encodeManaged);
        final catalog = await _catalog();
        final normalizedCatalog = {
          for (final e in catalog.entries)
            e.key: _document(e.value as String, _encodeManaged),
        };
        await _verifyWritable(destination);
        final staging = await destination.createTemp('.mcx-stage-');
        final backup = await destination.createTemp('migration-backup-');
        final installed = <String>[], backed = <String>[];
        try {
          await write(File('${staging.path}/state.json'), state);
          await write(
            File('${staging.path}/presets.json'),
            jsonEncode(normalizedCatalog),
          );
          final copy = Directory('${staging.path}/covers');
          await copy.create();
          final originals = Directory('${source.path}/covers');
          if (await originals.exists()) {
            await for (final item in originals.list(followLinks: false)) {
              if (item is! File) continue;
              final base = item.uri.pathSegments.last;
              if (!_safeBasename(base)) continue;
              final replica = await item.copy('${copy.path}/$base');
              if (await sha256.bind(item.openRead()).first !=
                  await sha256.bind(replica.openRead()).first) {
                throw const FileSystemException('封面迁移校验失败');
              }
            }
          }
          final history = File('${source.path}/update-source-history.json');
          if (await history.exists()) {
            await history.copy('${staging.path}/update-source-history.json');
          }
          if (await File('${staging.path}/state.json').readAsString() !=
              state) {
            throw const FileSystemException('配置迁移校验失败');
          }
          for (final entry in _managed) {
            final existing = _entry(destination, entry);
            if (await existing.exists()) {
              await existing.rename('${backup.path}/$entry');
              backed.add(entry);
            }
            final candidate = _entry(staging, entry);
            if (await candidate.exists()) {
              await candidate.rename('${destination.path}/$entry');
              installed.add(entry);
            }
          }
          await write(_marker, next.name);
          mode = next;
          notice = null;
        } catch (_) {
          for (final entry in installed.reversed) {
            await _entry(destination, entry).rename('${staging.path}/$entry');
          }
          for (final entry in backed.reversed) {
            await _entry(backup, entry).rename('${destination.path}/$entry');
          }
          rethrow;
        } finally {
          await staging.delete(recursive: true);
          if (backed.isEmpty) await backup.delete();
        }
      });

  static FileSystemEntity _entry(Directory base, String name) =>
      name == 'covers'
      ? Directory('${base.path}/$name')
      : File('${base.path}/$name');
}
