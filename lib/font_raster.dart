import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'font_style.dart';

const _channel = MethodChannel('com.iqonli.musiccardx/platform');
const _maxSamples = 32 * 1024 * 1024;

class FontRaster {
  final ui.Image? image;
  final Rect rect;
  final Size size;
  final double baseline;
  final List<ui.Path> paths;
  FontRaster(this.image, this.rect, this.size, this.baseline, {this.paths = const []});
  void dispose() => image?.dispose();
  void paint(Canvas canvas, Offset origin, Color color) {
    if (paths.isNotEmpty) {
      canvas.save();
      canvas.translate(origin.dx, origin.dy);
      final paint = Paint()
        ..color = color
        ..isAntiAlias = true;
      for (final path in paths) {
        canvas.drawPath(path, paint);
      }
      canvas.restore();
      return;
    }
    final bitmap = image;
    if (bitmap == null) return;
    canvas.drawImageRect(
      bitmap,
      Rect.fromLTWH(0, 0, bitmap.width.toDouble(), bitmap.height.toDouble()),
      rect.shift(origin),
      Paint()..colorFilter = ColorFilter.mode(color, BlendMode.srcIn)
        ..filterQuality = FilterQuality.low,
    );
  }
}

/// Input is premultiplied RGBA. The mask is white, so only alpha is needed.
Uint8List averageAlpha4x(Uint8List src, int width, int height) {
  if (width <= 0 || height <= 0 ||
      src.length != width * height * 64) {
    throw ArgumentError('Invalid 4x raster dimensions');
  }
  final out = Uint8List(width * height * 4);
  final stride = width * 16;
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      var sum = 0;
      for (var dy = 0; dy < 4; dy++) {
        for (var dx = 0; dx < 4; dx++) {
          sum += src[(y * 4 + dy) * stride + (x * 4 + dx) * 4 + 3];
        }
      }
      final a = (sum + 8) ~/ 16;
      final i = (y * width + x) * 4;
      out[i] = out[i + 1] = out[i + 2] = out[i + 3] = a;
    }
  }
  return out;
}

Future<ui.Image> _rgba(Uint8List pixels, int w, int h) {
  final result = Completer<ui.Image>();
  ui.decodeImageFromPixels(pixels, w, h, ui.PixelFormat.rgba8888,
      result.complete);
  return result.future;
}

Future<FontRaster> oversampleFont(
  String text, TextStyle style, double scale,
) async {
  if (!scale.isFinite || scale <= 0) throw ArgumentError('无效输出倍率');
  final s = scale * 4;
  final p = TextPainter(
    text: TextSpan(text: text, style: style.copyWith(
      fontSize: style.fontSize! * s,
      letterSpacing: (style.letterSpacing ?? 0) * s,
      foreground: Paint()..color = Colors.white,
    )),
    textDirection: TextDirection.ltr,
  )..layout();
  try {
    final pad = math.max(1, (style.fontSize! * scale).ceil());
    final w = math.max(1, (p.width / 4).ceil() + pad * 2);
    final h = math.max(1, (p.height / 4).ceil() + pad * 2);
    if (w * h * 16 > _maxSamples || w * 4 > 32768 || h * 4 > 32768) {
      throw StateError('4×超采样文字过大，请降低输出倍率或字号');
    }
    final recorder = ui.PictureRecorder();
    p.paint(Canvas(recorder), Offset(pad * 4.0, pad * 4.0));
    final picture = recorder.endRecording();
    try {
      final large = await picture.toImage(w * 4, h * 4);
      try {
        final data = await large.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null) throw StateError('超采样像素读取失败');
        final bytes = averageAlpha4x(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), w, h);
        var l = w, t = h, r = 0, b = 0;
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            if (bytes[(y * w + x) * 4 + 3] == 0) continue;
            l = math.min(l, x); t = math.min(t, y);
            r = math.max(r, x + 1); b = math.max(b, y + 1);
          }
        }
        final advance = p.width / s, height = p.height / s;
        final baseline = p.computeDistanceToActualBaseline(TextBaseline.alphabetic) / s;
        if (r == 0) return FontRaster(null, Rect.zero, Size(advance, height), baseline);
        if (l == 0 || t == 0 || r == w || b == h) {
          throw StateError('超采样字形超出预留边界');
        }
        final left = (l - pad) / scale, right = (r - pad) / scale;
        final top = (t - pad) / scale, bottom = (b - pad) / scale;
        final minX = math.min(0.0, left), minY = math.min(0.0, top);
        final cropped = Uint8List((r-l)*(b-t)*4);
        for (var y = t; y < b; y++) {
          cropped.setRange((y-t)*(r-l)*4, (y-t+1)*(r-l)*4,
              bytes, (y*w+l)*4);
        }
        final image = await _rgba(cropped, r-l, b-t);
        return FontRaster(image, Rect.fromLTRB(left-minX, top-minY, right-minX, bottom-minY),
          Size(math.max(advance, right)-minX, math.max(height, bottom)-minY),
          baseline-minY);
      } finally { large.dispose(); }
    } finally { picture.dispose(); }
  } finally { p.dispose(); }
}

Future<FontRaster> nativeFontRaster(
  String text, LoadedFont spec, String path, double size,
  double spacing, double scale, String mode,
) async {
  final result = await _channel.invokeMapMethod<String, dynamic>('rasterFont', {
    'text': text,
    'path': path,
    'face': spec.source!['faceIndex'],
    'size': size * scale,
    'spacing': spacing * scale,
    'weight': spec.weight,
    'italic': spec.italic,
    'faceItalic': effectiveItalic(spec.source!),
    'axes': {for (final v in spec.variations) v.axis: v.value},
    'mode': mode,
  });
  if (result == null) throw StateError('原生字体渲染未返回结果');
  double n(String key) => (result[key] as num).toDouble() / scale;
  if (mode == 'outline') return _outlineRaster(result, scale);
  final png = result['png'] as Uint8List?;
  ui.Image? image;
  if (png != null) {
    final codec = await ui.instantiateImageCodec(png);
    try { image = (await codec.getNextFrame()).image; }
    finally { codec.dispose(); }
  }
  return FontRaster(image, Rect.fromLTWH(n('x'), n('y'), n('width'), n('height')),
    Size(n('advance'), n('lineHeight')), n('baseline'));
}

ui.Path mergeGlyphOutline(Float32List commands, double size, double skew) {
  if (commands.isEmpty || !size.isFinite || size <= 0 || !skew.isFinite ||
      commands.any((x) => !x.isFinite)) {
    throw const FormatException('无效字形轮廓');
  }
  final path = ui.Path()
    ..fillType = commands[0] == 1 ? ui.PathFillType.evenOdd : ui.PathFillType.nonZero;
  var i = 1;
  double x(int p) => (commands[p] + skew * commands[p+1]) * size;
  double y(int p) => commands[p+1] * size;
  while (i < commands.length) {
    final op = commands[i++];
    final count = op == 0 || op == 1 ? 2 : op == 2 ? 4 : op == 3 ? 6 : op == 4 ? 0 : -1;
    if (count < 0 || i + count > commands.length) {
      throw const FormatException('无效轮廓路径指令');
    }
    if (op == 0) {
      path.moveTo(x(i), y(i));
    } else if (op == 1) {
      path.lineTo(x(i), y(i));
    } else if (op == 2) {
      path.quadraticBezierTo(x(i), y(i), x(i+2), y(i+2));
    } else if (op == 3) {
      path.cubicTo(x(i), y(i), x(i+2), y(i+2), x(i+4), y(i+4));
    } else {
      path.close();
    }
    i += count;
  }
  if (commands.length == 1) return path;
  // Union with an empty path invokes Skia's single-path Simplify route.
  // Keep the entire original fill rule, including inner contours.
  final merged = ui.Path.combine(ui.PathOperation.union, path, ui.Path());
  final bounds = path.getBounds();
  if (!bounds.isFinite || !merged.getBounds().isFinite) {
    throw StateError('字形轮廓合并产生无效边界');
  }
  // Sample inside the original outline. Ignore near-edge samples where
  // numerical rounding changes contains(); reject clear topology changes.
  final epsilon = math.max(size * 0.0001, 0.00001);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      final p = Offset(bounds.left + bounds.width*(x+.5)/8,
          bounds.top + bounds.height*(y+.5)/8);
      final inside = path.contains(p);
      if (inside == merged.contains(p)) continue;
      final stable = [Offset(epsilon,0),Offset(-epsilon,0),
          Offset(0,epsilon),Offset(0,-epsilon)].every((d) => path.contains(p+d) == inside);
      if (stable) throw StateError('字形轮廓合并失败：填充拓扑不一致');
    }
  }
  return merged;
}

FontRaster _outlineRaster(Map<String, dynamic> result, double scale) {
  final paths = <ui.Path>[];
  final cache = <String, ui.Path>{};
  double n(String key) => (result[key] as num).toDouble() / scale;
  Rect? ink;
  for (final raw in result['glyphs'] as List) {
    final item = raw as Map;
    final data = item['path'] as Float32List;
    if (data.length == 1) continue;
    final size = (item['size'] as num).toDouble() / scale;
    final skew = (item['skew'] as num).toDouble();
    final key = item['key'] as String;
    final local = cache.putIfAbsent(key, () => mergeGlyphOutline(data, size, skew));
    if (cache.length > 512) cache.remove(cache.keys.first);
    final path = local.shift(Offset((item['x'] as num).toDouble()/scale,
        (item['y'] as num).toDouble()/scale));
    paths.add(path);
    final rect = path.getBounds();
    ink = ink == null ? rect : ink.expandToInclude(rect);
  }
  final bounds = ink ?? Rect.zero;
  final minX = math.min(0.0, bounds.left), minY = math.min(0.0, bounds.top);
  final shift = Offset(-minX, -minY);
  return FontRaster(null, bounds.shift(shift),
      Size(math.max(n('advance'), bounds.right)-minX,
          math.max(n('lineHeight'), bounds.bottom)-minY),
      n('baseline')-minY,
      paths: paths.map((path) => path.shift(shift)).toList());
}
