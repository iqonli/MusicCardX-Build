import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Windows adapter for the shared Android channel. Native window commands are separate.
class PlatformIO extends MethodChannel {
  const PlatformIO() : super('com.iqonli.musiccardx/platform');

  static const native = MethodChannel('com.iqonli.musiccardx/platform');
  static const desktop = MethodChannel('com.iqonli.musiccardx/windows');

  @visibleForTesting
  static bool? debugWindows;
  static bool get windows =>
      debugWindows ??
      (Platform.isWindows && !const bool.fromEnvironment('MCX_MOBILE_TEST'));

  static String systemUiFont = 'Segoe UI';
  static Directory? _root, _portable, _appData;
  static String? startupNotice;
  // Reserved in-process queue; no player observer or external IPC transport.
  static final List<Map<String, dynamic>> pending = [];
  static Future<void> _writes = Future.value();

  static Future<T> _serialize<T>(Future<T> Function() operation) {
    final next = _writes.then((_) => operation());
    _writes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  static Future<Map<String, dynamic>?> _nativeLocations() async {
    // The Windows runner starts Dart on a separate UI thread before installing
    // its native handlers. Retry only while that host channel is not registered.
    final waiting = Stopwatch()..start();
    while (true) {
      try {
        return await desktop.invokeMapMethod<String, dynamic>('locations');
      } on MissingPluginException {
        if (waiting.elapsed >= const Duration(seconds: 5)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  static Future<void> initialize() async {
    if (!windows) return;
    final locations = await _nativeLocations();
    if (locations == null ||
        locations['exe'] is! String ||
        locations['appData'] is! String) {
      throw const FileSystemException('无法读取 Windows 配置目录');
    }
    final family = locations['uiFontFamily'];
    systemUiFont = family is String && family.isNotEmpty ? family : 'Segoe UI';
    final portable = _portable = Directory('${locations['exe']}/Config');
    final app = _appData = Directory(
      '${locations['appData']}/IQ Online Studio/MusicCardX',
    );
    final marker = File('${app.path}/location.json');
    final preference = await _readObject(marker);
    _root = preference?['mode'] == 'appData' ? app : portable;
    startupNotice = null;
    try {
      await _root!.create(recursive: true);
      final probe = await _root!.createTemp('.write-check-');
      await probe.delete();
    } catch (_) {
      if (_root == app) rethrow;
      await app.create(recursive: true);
      await atomic(marker, jsonEncode({'mode': 'appData'}));
      _root = app;
      startupNotice = '程序目录不可写，已使用 LocalAppData 保存配置。';
    }
  }

  static Future<Map<String, dynamic>?> _readObject(File file) async {
    try {
      final data = jsonDecode(await file.readAsString());
      return data is Map<String, dynamic> ? data : null;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _readState(File state) async {
    for (final file in [state, File('${state.path}.bak')]) {
      final data = await _readObject(file);
      if (data?['style'] is Map) return data;
    }
    return null;
  }

  static Future<void> atomic(File file, String content) =>
      _serialize(() => _atomic(file, content));

  static Future<void> _replace(File from, File to) => desktop
      .invokeMethod<void>('replaceFile', {'from': from.path, 'to': to.path});

  static Future<void> _atomic(
    File file,
    String content, {
    bool state = false,
  }) async {
    final data = jsonDecode(content);
    if (data is! Map || (state && data['style'] is! Map)) {
      throw const FormatException('配置文件无效');
    }
    await file.parent.create(recursive: true);
    final scratch = await file.parent.createTemp('.write-');
    try {
      final staged = File('${scratch.path}/next.json');
      await staged.writeAsString(content, flush: true);
      final previous = await _readObject(file);
      if (previous != null && (!state || previous['style'] is Map)) {
        final stagedBackup = await file.copy('${scratch.path}/backup.json');
        await _replace(stagedBackup, File('${file.path}.bak'));
      }
      await _replace(staged, file);
    } finally {
      try {
        await scratch.delete(recursive: true);
      } on FileSystemException {
        /* Best effort. */
      }
    }
  }

  static String _slashed(String path) => path.replaceAll('\\', '/');
  static String? relativeTo(String path, String root) {
    final normalized = _slashed(path);
    final prefix = '${_slashed(root)}/';
    if (!normalized.toLowerCase().startsWith(prefix.toLowerCase())) return null;
    return normalized.substring(prefix.length);
  }

  static bool _managedCover(String path) {
    final segments = path.split('/');
    return segments.length >= 2 &&
        segments.first.toLowerCase() == 'covers' &&
        segments.every(
          (s) => s.isNotEmpty && s != '.' && s != '..' && !s.contains(':'),
        );
  }

  static void mapCoverPaths(
    Map<String, dynamic> data,
    String Function(String) map,
  ) {
    final path = data['coverPath'];
    if (path is String) data['coverPath'] = map(path);
    final source = data['coverSource'];
    if (source is Map<String, dynamic> && source['path'] is String) {
      data['coverSource'] = {...source, 'path': map(source['path'] as String)};
    }
  }

  static void _expandPaths(Map<String, dynamic> state, Directory root) {
    mapCoverPaths(state, (path) {
      final normalized = _slashed(path);
      return _managedCover(normalized) ? '${root.path}/$normalized' : path;
    });
  }

  static void _makePortable(Map<String, dynamic> state, Directory root) {
    mapCoverPaths(state, (path) {
      final relative = relativeTo(path, root.path);
      return relative != null && _managedCover(relative) ? relative : path;
    });
  }

  static Future<String> migrate(bool toAppData) => _serialize(() async {
    final from = _root!;
    final target = (toAppData ? _appData : _portable)!;
    if (from.path.toLowerCase() == target.path.toLowerCase()) {
      return target.path;
    }
    await target.create(recursive: true);
    final staging = await target.createTemp('.migration-');
    final applied = <(File target, File? rollback)>[];

    try {
      final files = <(File copy, File target)>[];
      await for (final entry in from.list(
        recursive: true,
        followLinks: false,
      )) {
        final relative = relativeTo(entry.path, from.path)!;
        if (entry is! File ||
            const {
              'location.json',
              'location.json.bak',
              'state.json',
              'state.json.bak',
            }.contains(relative) ||
            relative
                .split('/')
                .any(
                  (s) =>
                      s == 'cache' ||
                      s.startsWith('.migration-') ||
                      s.startsWith('.write-'),
                )) {
          continue;
        }
        final copy = File('${staging.path}/files/$relative');
        await copy.parent.create(recursive: true);
        await entry.copy(copy.path);
        if (await sha256.bind(entry.openRead()).first !=
            await sha256.bind(copy.openRead()).first) {
          throw const FileSystemException('迁移校验失败');
        }
        files.add((copy, File('${target.path}/$relative')));
      }

      final previous = File('${from.path}/state.json');
      final state = await _readState(previous);
      final backup = await _readState(File('${previous.path}.bak'));
      for (final (data, name) in [
        (state, 'state.json'),
        (backup ?? state, 'state.json.bak'),
      ]) {
        if (data == null) continue;
        _makePortable(data, from);
        final copy = File('${staging.path}/$name');
        await copy.writeAsString(jsonEncode(data), flush: true);
        files.add((copy, File('${target.path}/$name')));
      }

      for (final (copy, dest) in files) {
        await dest.parent.create(recursive: true);
        final rollback = await dest.exists()
            ? await dest.copy('${staging.path}/rollback-${applied.length}')
            : null;
        await _replace(copy, dest);
        applied.add((dest, rollback));
      }
      await _atomic(
        File('${_appData!.path}/location.json'),
        jsonEncode({'mode': toAppData ? 'appData' : 'portable'}),
      );
      _root = target;
      return target.path;
    } catch (_) {
      for (final (dest, rollback) in applied.reversed) {
        try {
          if (rollback == null) {
            if (await dest.exists()) await dest.delete();
          } else {
            await _replace(rollback, dest);
          }
        } catch (_) {
          // The active directory remains the original even if a rollback fails.
        }
      }
      rethrow;
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        /* Best effort. */
      }
    }
  });

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (!windows) return native.invokeMethod<T>(method, arguments);
    final a = arguments is Map ? arguments : const <String, dynamic>{};
    File preset(Directory root, Object? name) {
      final n = '$name';
      if (name is! String ||
          n.isEmpty ||
          n.endsWith('.') ||
          n.endsWith(' ') ||
          n.contains(RegExp(r'[\\/:*?"<>|\x00-\x1f]')) ||
          RegExp(
            r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
            caseSensitive: false,
          ).hasMatch(n)) {
        throw const FormatException('配置名称无效');
      }
      return File('${root.path}/presets/$n.json');
    }

    Future<dynamic> storage(Directory root) async {
      final state = File('${root.path}/state.json');
      switch (method) {
        case 'loadState':
          final data = await _readState(state);
          if (data == null) return null;
          _expandPaths(data, root);
          return jsonEncode(data);
        case 'saveState':
          final data = jsonDecode(a['json'] as String) as Map<String, dynamic>;
          _makePortable(data, root);
          await _atomic(state, jsonEncode(data), state: true);
          return null;
        case 'listPresets':
          final dir = Directory('${root.path}/presets');
          await dir.create(recursive: true);
          final items = await dir
              .list(followLinks: false)
              .where((e) => e is File && e.path.endsWith('.json'))
              .map(
                (e) => e.uri.pathSegments.last.replaceFirst(
                  RegExp(r'\.json$'),
                  '',
                ),
              )
              .toList();
          return items..sort();
        case 'savePreset':
          final data = jsonDecode(a['json'] as String) as Map<String, dynamic>;
          _makePortable(data, root);
          await _atomic(preset(root, a['name']), jsonEncode(data));
          return null;
        case 'loadPreset':
          final data = await _readObject(preset(root, a['name']));
          if (data == null) throw const FormatException('配置文件无效');
          _expandPaths(data, root);
          return jsonEncode(data);
        case 'deletePreset':
          await preset(root, a['name']).delete();
          return null;
        case 'renamePreset':
          final target = preset(root, a['newName']);
          if (await target.exists()) throw const FormatException('配置已存在');
          await preset(root, a['name']).rename(target.path);
          return null;
        case 'maintainStorage':
          final cache = Directory('${root.path}/cache');
          if (await cache.exists()) {
            await for (final entry in cache.list(
              recursive: true,
              followLinks: false,
            )) {
              if (entry is File &&
                  DateTime.now()
                          .difference(await entry.lastModified())
                          .inMinutes >
                      15) {
                await entry.delete();
              }
            }
          }
          return null;
      }
      return null;
    }

    switch (method) {
      case 'storageRoot':
        return _root!.path as T?;
      case 'loadState':
      case 'saveState':
      case 'listPresets':
      case 'savePreset':
      case 'loadPreset':
      case 'deletePreset':
      case 'renamePreset':
      case 'maintainStorage':
        return (await _serialize(() => storage(_root!))) as T?;
      case 'takeIncoming':
        return (pending.isEmpty ? null : pending.removeAt(0)) as T?;
      case 'requestStorage':
        return true as T?;
      case 'scanImage':
      case 'releaseIncoming':
        return null;
      default:
        return desktop.invokeMethod<T>(method, arguments);
    }
  }

  @override
  Future<List<T>?> invokeListMethod<T>(
    String method, [
    dynamic arguments,
  ]) async => (await invokeMethod<List<dynamic>>(method, arguments))?.cast<T>();
  @override
  Future<Map<K, V>?> invokeMapMethod<K, V>(
    String method, [
    dynamic arguments,
  ]) async => (await invokeMethod<Map<dynamic, dynamic>>(
    method,
    arguments,
  ))?.cast<K, V>();
  @override
  void setMethodCallHandler(Future<dynamic> Function(MethodCall)? handler) {
    if (windows) {
      desktop.setMethodCallHandler(handler);
    } else {
      native.setMethodCallHandler(handler);
    }
  }
}
