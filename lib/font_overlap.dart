import 'dart:typed_data';

/// CFF/CFF2 and system fonts without an accessible glyf table have no
/// OVERLAP_SIMPLE/OVERLAP_COMPOUND bits to modify.
bool hasTrueTypeOverlapFlags(Uint8List bytes) {
  if (bytes.length < 12) return false;
  final data = ByteData.sublistView(bytes);
  final count = data.getUint16(4);
  if (count > (bytes.length - 12) ~/ 16) return false;
  var glyf = false, loca = false;
  for (var i = 0; i < count; i++) {
    final tag = data.getUint32(12 + i * 16);
    if (tag == 0x676c7966) glyf = true;
    if (tag == 0x6c6f6361) loca = true;
  }
  return glyf && loca;
}

/// Conservatively mark potentially overlapping outlines, leaving coordinates
/// and variation data intact. Sfnt.runtimeFace updates all checksums afterwards.
void markTrueTypeOverlaps(Uint8List bytes) {
  final b = ByteData.sublistView(bytes);
  void need(bool ok) {
    if (!ok) throw const FormatException('可变字体 glyf/loca 表无效');
  }
  need(bytes.length >= 12);
  final n = b.getUint16(4);
  need(12 + n * 16 <= bytes.length);
  final tables = <int, (int, int)>{};
  for (var i = 0; i < n; i++) {
    final p = 12 + i * 16;
    final off = b.getUint32(p + 8), len = b.getUint32(p + 12);
    need(off <= bytes.length && len <= bytes.length - off);
    tables[b.getUint32(p)] = (off, len);
  }
  final glyf = tables[0x676c7966], loca = tables[0x6c6f6361],
      head = tables[0x68656164], maxp = tables[0x6d617870];
  if (glyf == null || loca == null) {
    throw const FormatException('补全字体标志仅支持包含 glyf/loca 的 TrueType 字体');
  }
  if (head == null || maxp == null || head.$2 < 54 || maxp.$2 < 6) {
    throw const FormatException('缺少有效 head/maxp 表');
  }
  final format = b.getInt16(head.$1 + 50), count = b.getUint16(maxp.$1 + 4);
  need(format == 0 || format == 1);
  final stride = format == 0 ? 2 : 4;
  need((count + 1) * stride <= loca.$2);
  int offset(int i) => format == 0
      ? b.getUint16(loca.$1 + i * 2) * 2
      : b.getUint32(loca.$1 + i * 4);
  final marks = <(int, int)>[];
  for (var g = 0; g < count; g++) {
    final start = offset(g), end = offset(g + 1);
    need(start <= end && end <= glyf.$2);
    if (start == end) continue;
    final p = glyf.$1 + start, limit = glyf.$1 + end;
    need(p + 10 <= limit);
    final contours = b.getInt16(p);
    var q = p + 10;
    if (contours >= 0) {
      if (contours == 0 && q == limit) continue;
      need(q + 2 * contours + 2 <= limit);
      var last = -1;
      for (var j = 0; j < contours; j++) {
        final next = b.getUint16(q + j * 2);
        need(next > last);
        last = next;
      }
      q += contours * 2;
      final instructions = b.getUint16(q);
      q += 2 + instructions;
      need(q <= limit);
      if (last < 0) continue;
      final first = q;
      var remaining = last + 1, coordinates = 0;
      while (remaining > 0) {
        need(q < limit);
        final f = b.getUint8(q++);
        var repeat = 1;
        if ((f & 8) != 0) {
          need(q < limit);
          repeat += b.getUint8(q++);
        }
        need(repeat <= remaining);
        coordinates += repeat *
            (((f & 2) != 0 ? 1 : (f & 16) != 0 ? 0 : 2) +
             ((f & 4) != 0 ? 1 : (f & 32) != 0 ? 0 : 2));
        remaining -= repeat;
      }
      need(coordinates <= limit - q);
      marks.add((first, 1));
    } else {
      need(contours == -1);
      final first = q;
      var more = true, instructions = false;
      while (more) {
        need(q + 4 <= limit);
        final flags = b.getUint16(q), glyph = b.getUint16(q + 2);
        need(glyph < count);
        q += 4 + ((flags & 1) != 0 ? 4 : 2);
        final transforms = [(flags & 8) != 0, (flags & 64) != 0, (flags & 128) != 0];
        need(transforms.where((v) => v).length <= 1);
        q += transforms[0] ? 2 : transforms[1] ? 4 : transforms[2] ? 8 : 0;
        need(q <= limit);
        more = (flags & 32) != 0;
        instructions = instructions || (flags & 256) != 0;
      }
      if (instructions) {
        need(q + 2 <= limit);
        need(q + 2 + b.getUint16(q) <= limit);
      }
      marks.add((first, 2));
    }
  }
  for (final (p, kind) in marks) {
    if (kind == 1) {
      b.setUint8(p, b.getUint8(p) | 0x40);
    } else {
      b.setUint16(p, b.getUint16(p) | 0x0400);
    }
  }
}
