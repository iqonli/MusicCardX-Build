import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'music_input.dart';
import 'storage.dart';

const _magic = [77, 67, 88, 70, 66, 49, 0, 0]; // MCXFB1\0\0
const foobarMaxMetadata = 256 * 1024;
const foobarMaxCover = 20 * 1024 * 1024;
final _request = RegExp(r'^[0-9a-f]{32}$');
const _fields = {
  'title',
  'artist',
  'album artist',
  'album',
  'date',
  'discnumber',
  'totaldiscs',
  'tracknumber',
  'totaltracks',
};

/// Transport contains validated values only, never filesystem paths, URLs or
/// commands. Validation is repeated here; writing a packet isn't trusted.
DesktopMusicInput decodeFoobarPacket(String request, Uint8List raw) {
  if (!_request.hasMatch(request) ||
      raw.length < 16 ||
      raw.length > 16 + foobarMaxMetadata + foobarMaxCover) {
    throw const FormatException('无效的 foobar 桥请求');
  }
  for (var i = 0; i < _magic.length; i++) {
    if (raw[i] != _magic[i]) throw const FormatException('未知的桥接协议');
  }
  final bytes = ByteData.sublistView(raw);
  final jsonLen = bytes.getUint32(8, Endian.little);
  final coverLen = bytes.getUint32(12, Endian.little);
  if (jsonLen == 0 ||
      jsonLen > foobarMaxMetadata ||
      coverLen > foobarMaxCover ||
      16 + jsonLen + coverLen != raw.length) {
    throw const FormatException('元数据或封面长度不匹配');
  }
  final decoded = jsonDecode(
    utf8
        .decode(Uint8List.sublistView(raw, 16, 16 + jsonLen))
        .replaceFirst('\uFEFF', ''),
  );
  if (decoded is! Map<String, dynamic> ||
      decoded['v'] != 1 ||
      decoded['request'] != request ||
      decoded['source'] != 'foobar2000' ||
      !const {'selection', 'playback'}.contains(decoded['event']) ||
      decoded['cover'] != (coverLen > 0)) {
    throw const FormatException('受支持的来源和版本不匹配');
  }
  if (decoded.keys.any(
    (k) => !const {
      'v',
      'request',
      'source',
      'event',
      'fields',
      'lyrics',
      'cover',
    }.contains(k),
  )) {
    throw const FormatException('元数据含不受支持的字段');
  }
  final fields = decoded['fields'];
  if (fields is! Map<String, dynamic> ||
      fields.entries.any(
        (e) =>
            !_fields.contains(e.key) ||
            e.value is! String ||
            (e.value as String).length > 4096,
      )) {
    throw const FormatException('歌曲字段无效');
  }
  final lyrics = decoded['lyrics'];
  if (lyrics != null && (lyrics is! String || lyrics.length > 24576)) {
    throw const FormatException('歌词字段无效或超长');
  }
  final cover = coverLen == 0 ? null : Uint8List.sublistView(raw, 16 + jsonLen);
  if (cover != null) _checkCover(cover);
  final input = DesktopMusicInput(
    source: 'foobar2000',
    fields: fields,
    lyrics: lyrics is String && lyrics.trim().isNotEmpty ? lyrics : null,
    cover: cover,
    event: decoded['event'] == 'playback'
        ? DesktopMusicEvent.playback
        : DesktopMusicEvent.selection,
  );
  if (input.fields.isEmpty && input.lyrics == null && input.cover == null) {
    throw const FormatException('桥没有收到任何歌曲资料');
  }
  return input;
}

void _checkCover(Uint8List png) {
  const tag = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
  if (png.length < 45) throw const FormatException('封面不是有效 PNG');
  for (var i = 0; i < tag.length; i++) {
    if (png[i] != tag[i]) throw const FormatException('封面不是有效 PNG');
  }
  final b = ByteData.sublistView(png);
  final w = b.getUint32(16), h = b.getUint32(20);
  if (w == 0 || h == 0 || w > 2048 || h > 2048) {
    throw const FormatException('封面尺寸超过2048×2048');
  }
}

final class FoobarInbox {
  FoobarInbox(Directory appData)
    : root = Directory('${appData.path}/FoobarBridgeV1');
  final Directory root;
  bool _polling = false;
  Directory get _inbox => Directory('${root.path}/inbox');
  Directory get _receipts => Directory('${root.path}/receipts');

  Future<bool> _isDirectory(Directory dir) async =>
      await FileSystemEntity.type(dir.path, followLinks: false) ==
      FileSystemEntityType.directory;

  /// Envelopes are atomically renamed into the inbox by the bridge and claimed
  /// once per instance. A crashed instance won't make a request silently apply.
  Future<void> poll(Future<bool> Function(DesktopMusicInput) review) async {
    if (_polling) return;
    _polling = true;
    try {
      if (!await _isDirectory(root) ||
          !await _isDirectory(_inbox) ||
          !await _isDirectory(_receipts)) {
        return;
      }
      final entries = <File>[];
      await for (final entry in _inbox.list(followLinks: false)) {
        if (entry is! File) continue;
        final name = entry.uri.pathSegments.last;
        if (name.endsWith('.mcxb') &&
            _request.hasMatch(name.substring(0, name.length - 5))) {
          entries.add(entry);
        }
        if (entries.length >= 12) break;
      }
      if (entries.isEmpty) return;
      entries.sort((a, b) => a.path.compareTo(b.path));
      final original = entries.first;
      final basename = original.uri.pathSegments.last;
      final id = basename.substring(0, basename.length - 5);
      final lock = await _inbox.createTemp('.mcx-claim-');
      File? claimed;
      try {
        try {
          claimed = await original.rename('${lock.path}/offer');
        } on FileSystemException {
          return; // Another local instance processed the same offer.
        }
        String result;
        try {
          final length = await claimed.length();
          if (length < 16 || length > foobarMaxMetadata + foobarMaxCover + 16) {
            throw const FormatException('桥请求过大');
          }
          final input = decodeFoobarPacket(id, await claimed.readAsBytes());
          result = await review(input) ? 'applied' : 'declined';
        } catch (_) {
          result = 'rejected';
        }
        await WindowsStore.write(File('${_receipts.path}/$id.txt'), result);
      } finally {
        await lock.delete(recursive: true);
      }
    } finally {
      _polling = false;
    }
  }
}
