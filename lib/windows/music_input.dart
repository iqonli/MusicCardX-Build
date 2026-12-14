import 'dart:typed_data';

import '../song_fields.dart';

/// Data-only boundary for a future Windows music bridge. No listeners, IPC
/// assumptions, implicit commits or on-disk config access.
final class DesktopMusicInput {
  DesktopMusicInput({
    required String source,
    required Map<String, dynamic> fields,
    this.lyrics,
    Uint8List? cover,
    this.coverReference,
    this.event = DesktopMusicEvent.selection,
    DateTime? receivedAt,
  }) : source = source.trim(),
       fields = Map.unmodifiable(
         normalizeSongFields(fields).map(
           (key, value) =>
               MapEntry(key, value is List ? List.unmodifiable(value) : value),
         ),
       ),
       cover = cover == null
           ? null
           : Uint8List.fromList(cover).asUnmodifiableView(),
       receivedAt = (receivedAt ?? DateTime.now()).toUtc() {
    if (this.source.isEmpty) throw const FormatException('缺少歌曲来源');
    if (cover != null && cover.length > 32 * 1024 * 1024) {
      throw const FormatException('桥接封面超过32MiB');
    }
    if (cover != null && coverReference != null) {
      throw const FormatException('只提供一种封面来源');
    }
  }
  final String source;
  final Map<String, dynamic> fields;
  final String? lyrics;
  final Uint8List? cover;
  final Uri? coverReference;
  final DesktopMusicEvent event;
  final DateTime receivedAt;
}

enum DesktopMusicEvent { selection, playback, manual }
