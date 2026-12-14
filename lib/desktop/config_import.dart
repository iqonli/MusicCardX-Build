import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const desktopJsonLimit = 8 * 1024 * 1024;

Map<String, dynamic> decodeDesktopJson(Uint8List bytes) {
  if (bytes.length > desktopJsonLimit) {
    throw const FormatException('配置文件过大');
  }
  final String text;
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xff && bytes[1] == 0xfe) ||
          (bytes[0] == 0xfe && bytes[1] == 0xff))) {
    if (bytes.length.isOdd) throw const FormatException('UTF-16 JSON 长度无效');
    final little = bytes.first == 0xff;
    text = String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2)
        little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
    ]);
  } else {
    final decoded = utf8.decode(bytes);
    text = decoded.startsWith('\ufeff') ? decoded.substring(1) : decoded;
  }
  final json = jsonDecode(text);
  if (json is! Map<String, dynamic>) {
    throw const FormatException('配置须为 JSON 对象');
  }
  return json;
}

/// Omitted or unavailable machine-specific values don't displace local values.
/// An explicit empty cover/output path still means "clear".
Map<String, dynamic> prepareDesktopConfiguration(
  Map<String, dynamic> raw,
  Map<String, dynamic> current, {
  bool Function(String)? pathExists,
  String? sourceDirectory,
}) {
  final out = Map<String, dynamic>.of(raw);
  for (final key in ['fields', 'desktopUiFontName']) {
    out.putIfAbsent(key, () => current[key]);
  }
  String? localPath(String key, bool Function(String) exists) {
    final path = raw[key];
    if (path is! String) return null;
    if (path.isEmpty) return '';
    final absolute =
        File(path).isAbsolute || RegExp(r'^(?:[/\\]|[A-Za-z]:)').hasMatch(path);
    final candidate = absolute
        ? path
        : sourceDirectory == null
        ? null
        : '$sourceDirectory/${path.replaceAll('\\', '/')}';
    return candidate != null && exists(candidate) ? candidate : null;
  }

  out['imageFolder'] =
      localPath(
        'imageFolder',
        pathExists ?? (p) => Directory(p).existsSync(),
      ) ??
      current['imageFolder'];
  final cover = localPath(
    'coverPath',
    pathExists ?? (p) => File(p).existsSync(),
  );
  if (cover == null) {
    out['coverPath'] = current['coverPath'];
    out['coverSource'] = current['coverSource'];
  } else {
    out['coverPath'] = cover;
    final source = raw['coverSource'];
    out['coverSource'] =
        cover.isNotEmpty && source is Map && source['path'] == raw['coverPath']
        ? <String, dynamic>{...Map<String, dynamic>.from(source), 'path': cover}
        : <String, dynamic>{'path': '', 'album': '', 'artist': ''};
  }
  return out;
}
