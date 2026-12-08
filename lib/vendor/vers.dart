/*
MIT License

Copyright (c) 2026 IQ Online Studio

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
// by IQ Online Studio, github.com/iqonli/vers

library libiqonlivers;

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

const int schemaVersion = 1;
const List<String> defaultSources = [];

class VersException implements Exception {
  final String message;
  VersException(this.message);
  @override
  String toString() => message;
}

bool validApp(String app) {
  const allowed = r"abcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()+,;=@";
  if (app.isEmpty || app == '.' || app == '..' || app == 'all' || app.endsWith('.')) return false;
  if (app.runes.any((r) => r > 127 || !allowed.contains(String.fromCharCode(r)))) return false;
  const reserved = {'con', 'prn', 'aux', 'nul', r'conin$', r'conout$'};
  final base = app.split('.').first;
  if (reserved.contains(base)) return false;
  for (var i = 1; i <= 9; i++) {
    if (base == 'com$i' || base == 'lpt$i') return false;
  }
  return true;
}

Map<String, dynamic> _parseObject(String raw) {
  final value = jsonDecode(raw);
  if (value is! Map<String, dynamic>) throw VersException('JSON root must be an object');
  return value;
}

Map<String, dynamic> _validateApp(String raw, String? expected) {
  final value = _parseObject(raw);
  if (value['schemaVer'] is! int || value['schemaVer'] != schemaVersion) {
    throw VersException('unsupported or missing schemaVer');
  }
  final app = value['app'];
  if (app is! String || !validApp(app) || (expected != null && app != expected)) {
    throw VersException('invalid or mismatched app');
  }
  return value;
}

Map<String, dynamic> _validateAll(String raw) {
  final value = _parseObject(raw);
  if (value['schemaVer'] is! int || value['schemaVer'] != schemaVersion ||
      value['apps'] is! Map<String, dynamic>) {
    throw VersException('invalid all.json');
  }
  final apps = value['apps'] as Map<String, dynamic>;
  for (final entry in apps.entries) {
    if (!validApp(entry.key) || entry.value is! Map<String, dynamic> ||
        (entry.value as Map<String, dynamic>)['app'] is! String ||
        (entry.value as Map<String, dynamic>)['app'] != entry.key) {
      throw VersException('invalid app entry in all.json');
    }
  }
  return value;
}

String _normalizeDecimal(String value) {
  final result = value.replaceFirst(RegExp(r'^0+'), '');
  return result.isEmpty ? '0' : result;
}

int _decimalCompare(String a, String b) {
  a = _normalizeDecimal(a);
  b = _normalizeDecimal(b);
  if (a.length != b.length) return a.length > b.length ? 1 : -1;
  return a.compareTo(b).sign;
}

List<String> _separatorOrder(String value) {
  final result = <String>[];
  for (final char in value.split('')) {
    if ('.+-_'.contains(char) && !result.contains(char)) result.add(char);
  }
  return result;
}

int _unicodeCompare(String a, String b) {
  final left = a.runes.toList();
  final right = b.runes.toList();
  for (var i = 0; i < left.length && i < right.length; i++) {
    if (left[i] != right[i]) return left[i] > right[i] ? 1 : -1;
  }
  return left.length.compareTo(right.length).sign;
}

// Returns the local version compared with the remote version.
int? _versionCompare(String a, String b) {
  final disallowed = RegExp(r'[^0-9.+_-]');
  if (disallowed.hasMatch(a) || disallowed.hasMatch(b)) return _unicodeCompare(a, b);
  final leftOrder = _separatorOrder(a);
  final rightOrder = _separatorOrder(b);
  if (leftOrder.where(rightOrder.contains).join() !=
      rightOrder.where(leftOrder.contains).join()) return null;
  final left = a.split(RegExp(r'[.+_-]'));
  final right = b.split(RegExp(r'[.+_-]'));
  final count = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < count; i++) {
    final result = _decimalCompare(i < left.length ? left[i] : '0',
        i < right.length ? right[i] : '0');
    if (result != 0) return result;
  }
  return 0;
}

int? _dateValue(dynamic value) {
  if (value is! String || value.contains('\n') || value.contains('\r')) return null;
  final dateOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (dateOnly != null) {
    try {
      final year = int.parse(dateOnly.group(1)!);
      final month = int.parse(dateOnly.group(2)!);
      final day = int.parse(dateOnly.group(3)!);
      final date = DateTime.utc(year, month, day);
      if (date.year != year || date.month != month || date.day != day) return null;
      return date.millisecondsSinceEpoch ~/ 1000;
    } catch (_) {
      return null;
    }
  }
  final match = RegExp(
    r'^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2}):(\d{2})(Z|([+-])(\d{2}):(\d{2}))$',
  ).firstMatch(value);
  if (match == null) return null;
  try {
    final parts = match.group(1)!.split('-').map(int.parse).toList();
    final hour = int.parse(match.group(2)!);
    final minute = int.parse(match.group(3)!);
    final second = int.parse(match.group(4)!);
    if (hour > 23 || minute > 59 || second > 59) return null;
    final local = DateTime.utc(parts[0], parts[1], parts[2], hour, minute, second);
    if (local.year != parts[0] || local.month != parts[1] || local.day != parts[2]) return null;
    var offset = 0;
    if (match.group(5) != 'Z') {
      final offsetHour = int.parse(match.group(7)!);
      final offsetMinute = int.parse(match.group(8)!);
      if (offsetHour > 23 || offsetMinute > 59) return null;
      offset = (offsetHour * 60 + offsetMinute) * 60;
      if (match.group(6) == '-') offset = -offset;
    }
    return local.millisecondsSinceEpoch ~/ 1000 - offset;
  } catch (_) {
    return null;
  }
}

class VersResult {
  final String status;
  final String? comparedBy;
  final String? source;
  final Map<String, dynamic>? remote;
  final String? error;
  const VersResult(this.status, this.comparedBy, this.source, this.remote, this.error);
}

class _FetchedApp {
  final Map<String, dynamic> value;
  final String source;
  const _FetchedApp(this.value, this.source);
}

class VersClient {
  final List<String> sources;
  final Duration timeout;
  final http.Client _http;

  VersClient({
    List<String>? sources,
    this.timeout = const Duration(seconds: 5),
    http.Client? client,
  }) : sources = (sources ?? defaultSources)
            .map((source) => source.replaceFirst(RegExp(r'/+$'), ''))
            .toList(),
       _http = client ?? http.Client();

  void setSources(List<String> values) {
    final clean = values.map((s) => s.replaceFirst(RegExp(r'/+$'), '')).toList();
    sources..clear()..addAll(clean);
  }

  void addSources(List<String> values) {
    setSources([...sources, ...values]);
  }

  Future<String> _request(String address) async {
    final response = await _http.get(
      Uri.parse(address),
      headers: {
        'Accept': 'application/json, text/plain, */*',
        'Cache-Control': 'no-cache',
      },
    ).timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw VersException('HTTP ' + response.statusCode.toString());
    }
    return utf8.decode(response.bodyBytes);
  }

  Future<T> _fetch<T>(String path, T Function(String raw) validator) async {
    if (sources.isEmpty) throw VersException('no data sources configured');
    final errors = <String>[];
    for (final source in sources) {
      try {
        final raw = await _request('$source/$path');
        return validator(raw);
      } catch (error) {
        errors.add('$source: $error');
      }
    }
    throw VersException('all data sources failed: ' + errors.join(' | '));
  }

  Future<Map<String, dynamic>> _fetchApp(String app, {String? requiredField}) {
    if (!validApp(app)) return Future.error(VersException('invalid app identifier'));
    return _fetch(app + '.json', (raw) {
      final value = _validateApp(raw, app);
      if (requiredField != null && !value.containsKey(requiredField)) {
        throw VersException('field not found');
      }
      return value;
    });
  }

  Future<_FetchedApp> _fetchAppWithSource(String app) async {
    if (!validApp(app)) throw VersException('invalid app identifier');
    if (sources.isEmpty) throw VersException('no data sources configured');
    final errors = <String>[];
    for (final source in sources) {
      try {
        final raw = await _request('$source/$app.json');
        return _FetchedApp(_validateApp(raw, app), source);
      } catch (error) {
        errors.add('$source: $error');
      }
    }
    throw VersException('all data sources failed: ' + errors.join(' | '));
  }

  Future<String> getRawApp(String app) {
    if (!validApp(app)) return Future.error(VersException('invalid app identifier'));
    return _fetch(app + '.json', (raw) {
      _validateApp(raw, app);
      return raw;
    });
  }

  Future<Map<String, dynamic>> getApp(String app) => _fetchApp(app);

  Future<dynamic> getField(String app, String field) async {
    final value = await _fetchApp(app, requiredField: field);
    return value[field];
  }

  Future<String> getFieldText(String app, String field) {
    if (!validApp(app) || field.isEmpty || field.contains('/') || field.contains(r'\')) {
      return Future.error(VersException('invalid app or field name'));
    }
    final path = app + '/' + Uri.encodeComponent(field) + '.txt';
    return _fetch(path, (raw) => raw);
  }

  Future<String> getRawAll() => _fetch('all.json', (raw) {
    _validateAll(raw);
    return raw;
  });

  Future<Map<String, dynamic>> getAll() => _fetch('all.json', _validateAll);

  Future<VersResult> check(String localJson) async {
    String? source;
    Map<String, dynamic>? remote;
    try {
      final local = _validateApp(localJson, null);
      final fetched = await _fetchAppWithSource(local['app'] as String);
      source = fetched.source;
      remote = fetched.value;
      final compared = _compare(local, remote);
      return VersResult(
        compared.$1 > 0 ? 'UPDATE' : compared.$1 < 0 ? 'OLDER' : 'SAME',
        compared.$2, source, remote, null,
      );
    } catch (error) {
      return VersResult('ERROR', null, source, remote, error.toString());
    }
  }

  (int, String) _compare(Map<String, dynamic> local, Map<String, dynamic> remote) {
    for (final field in ['verCode', 'verDate', 'verName', 'verFull']) {
      final a = local[field], b = remote[field];
      if (a == null || b == null) continue;
      if (field == 'verCode') {
        if (a is int && b is int && a >= 0 && b >= 0 &&
            a <= 9007199254740991 && b <= 9007199254740991) {
          return (b.compareTo(a).sign, field);
        }
      } else if (field == 'verDate') {
        final da = _dateValue(a), db = _dateValue(b);
        if (da != null && db != null) return (db.compareTo(da).sign, field);
      } else if (a is String && b is String) {
        final cmp = _versionCompare(a, b);
        if (cmp != null) return (-cmp, field);
      }
    }
    throw VersException('no comparable version field');
  }

  /// Reports the first valid comparison immediately, but finishes every source
  /// once so the caller can retain latency history without extra requests.
  Future<void> checkAndSurvey(
    String localJson, {
    required void Function(VersResult) onResult,
    required Future<void> Function(String, int, bool) onLatency,
  }) async {
    var reported = false;
    final errors = <String>[];
    try {
      final local = _validateApp(localJson, null);
      for (final source in List<String>.of(sources)) {
        final timer = Stopwatch()..start();
        var valid = false;
        try {
          final raw = await _request('$source/${local['app']}.json');
          final remote = _validateApp(raw, local['app'] as String);
          valid = true;
          if (!reported) {
            VersResult result;
            try {
              final compared = _compare(local, remote);
              result = VersResult(
                compared.$1 > 0 ? 'UPDATE' : compared.$1 < 0 ? 'OLDER' : 'SAME',
                compared.$2, source, remote, null,
              );
            } catch (error) {
              result = VersResult('ERROR', null, source, remote, '$error');
            }
            reported = true;
            onResult(result);
          }
        } catch (error) {
          errors.add('$source: $error');
        } finally {
          timer.stop();
          await onLatency(source, timer.elapsedMilliseconds, valid);
        }
      }
      if (!reported) {
        reported = true;
        onResult(VersResult('ERROR', null, null, null,
            errors.isEmpty ? 'no data sources configured' : errors.join(' | ')));
      }
    } catch (error) {
      if (!reported) onResult(VersResult('ERROR', null, null, null, '$error'));
    }
  }

  void close() => _http.close();
}

