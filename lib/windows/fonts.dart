import 'package:flutter/services.dart';

import 'native.dart';

final class WindowsFonts {
  WindowsFonts._();
  static final WindowsFonts instance = WindowsFonts._();
  final _names = <String, String>{};
  final _metadata = <String, Future<List<Map<String, dynamic>>>>{};
  Future<void>? _load;
  String uiFamily = 'Segoe UI';

  Future<void> init() => _load ??= _initialize();
  Future<void> _initialize() async {
    try {
      uiFamily = await windows.invokeMethod<String>('uiFont') ?? uiFamily;
      final list = await windows.invokeListMethod<String>('fontFamilies') ?? [];
      for (final name in list) {
        _names[name.trim().toLowerCase()] = name;
      }
    } on MissingPluginException {
      _load = null;
      rethrow;
    }
  }

  static const fallbacks = [
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
  ];
  String? find(String input) {
    final name = input.trim().toLowerCase();
    return _names[name] ??
        _names[name.replaceFirst(RegExp(r'\s+(regular|normal|book)$'), '')];
  }

  Future<List<Map<String, dynamic>>> faces(String name) {
    final family = find(name);
    if (family == null) return Future.value([]);
    if (!_metadata.containsKey(family) && _metadata.length >= 64) {
      _metadata.remove(_metadata.keys.first);
    }
    return _metadata.putIfAbsent(family, () async {
      final rows =
          await windows.invokeListMethod<Map>('fontFaces', {'font': family}) ??
          [];
      return [for (final row in rows) Map<String, dynamic>.from(row)];
    });
  }

  List<String> get families =>
      _names.values.toSet().toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}
