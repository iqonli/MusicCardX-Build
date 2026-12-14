import 'package:flutter/services.dart';

import 'storage.dart';

bool windowsDesktop = false;
const windows = MethodChannel('com.iqonli.musiccardx/windows2');
const defaultChannel = MethodChannel('com.iqonli.musiccardx/platform');
WindowsStore? _store;
WindowsStore get windowsStore => _store ??= WindowsStore.forExecutable();

/// Android's public channel contract is unchanged. Win32 handles native UI and
/// clipboard; Dart handles disk I/O so window messages stay responsive.
final class EditorPlatform extends MethodChannel {
  const EditorPlatform() : super('com.iqonli.musiccardx/platform');
  MethodChannel get _active => windowsDesktop ? windows : defaultChannel;
  @override
  void setMethodCallHandler(Future<dynamic> Function(MethodCall)? handler) {
    _active.setMethodCallHandler(handler);
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (!windowsDesktop) return _active.invokeMethod<T>(method, arguments);
    final args = arguments is Map ? arguments : const {};
    final store = windowsStore;
    String string(String key) => args[key] as String;
    switch (method) {
      case 'storageRoot':
        await store.init();
        return store.root.path as T;
      case 'loadState':
        return await store.loadState() as T?;
      case 'saveState':
        await store.saveState(string('json'));
        return null;
      case 'loadPreset':
        return await store.loadPreset(string('name')) as T?;
      case 'savePreset':
        await store.savePreset(string('name'), string('json'));
        return null;
      case 'renamePreset':
        await store.renamePreset(string('name'), string('newName'));
        return null;
      case 'deletePreset':
        await store.deletePreset(string('name'));
        return null;
      case 'maintainStorage':
      case 'scanImage':
      case 'releaseIncoming':
      case 'takeIncoming':
        return null; // Android-only media index, share intent queue and cleanup.
      default:
        return windows.invokeMethod<T>(method, arguments);
    }
  }

  @override
  Future<List<T>?> invokeListMethod<T>(
    String method, [
    dynamic arguments,
  ]) async {
    if (windowsDesktop && method == 'listPresets') {
      return (await windowsStore.listPresets()).cast<T>();
    }
    return _active.invokeListMethod<T>(method, arguments);
  }

  @override
  Future<Map<K, V>?> invokeMapMethod<K, V>(
    String method, [
    dynamic arguments,
  ]) async => method == 'takeIncoming' && windowsDesktop
      ? null
      : _active.invokeMapMethod<K, V>(method, arguments);
}

Future<String?> windowsSaveDialog(String suggested, {String? initial}) =>
    windows.invokeMethod<String>('saveDialog', {
      'name': suggested,
      'initial': initial,
    });

String windowsSafeFilename(String value, String extension) {
  String stem = value.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  final suffix = '.$extension';
  if (stem.toLowerCase().endsWith(suffix)) {
    stem = stem.substring(0, stem.length - suffix.length);
  }
  stem = stem.replaceFirst(RegExp(r'[. ]+$'), '');
  if (stem.isEmpty) stem = 'MusicCardX';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])([.]|$)',
    caseSensitive: false,
  ).hasMatch(stem)) {
    stem = '_$stem';
  }
  return stem + suffix;
}
