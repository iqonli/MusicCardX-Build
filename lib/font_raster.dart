import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'font_style.dart';

const _channel = MethodChannel('com.iqonli.musiccardx/platform');
const _sampleTile = 512;

class RasterTile {
  final ui.Image image;
  final Rect rect;
  final Rect clip;
  RasterTile(this.image, this.rect, this.clip);
}

class FontRaster {
  final ui.Image? image;
  final Rect rect;
  final Size size;
  final double baseline;
  // Translation applied when packing negative horizontal bearings.
  final double horizontalOriginShift;
  final List<ui.Path> paths;
  final List<RasterTile> tiles;
  FontRaster(this.image, this.rect, this.size, this.baseline,
      {this.paths = const [], this.tiles = const [], this.horizontalOriginShift = 0});
  /// Retain the original line metrics while moving all ink to its baseline.
  /// Ownership of image/tiles is transferred to the returned raster.
  FontRaster alignVertical(double targetBaseline, double lineHeight, {
    double? layoutWidth, bool restoreHorizontalOrigin = false,
  }) {
    final shift = Offset(restoreHorizontalOrigin ? -horizontalOriginShift : 0,
        targetBaseline - baseline);
    return FontRaster(image, rect.shift(shift), Size(layoutWidth ?? size.width, lineHeight),
      targetBaseline,
      horizontalOriginShift: restoreHorizontalOrigin ? 0 : horizontalOriginShift,
      paths: paths.map((p) => p.shift(shift)).toList(),
      tiles: tiles.map((t) => RasterTile(t.image, t.rect.shift(shift),
          t.clip.shift(shift))).toList());
  }

  void dispose() {
    image?.dispose();
    for (final tile in tiles) {
      tile.image.dispose();
    }
  }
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
    final maskPaint = Paint()
      ..colorFilter = ColorFilter.mode(color, BlendMode.srcIn)
      ..filterQuality = FilterQuality.low;
    for (final tile in tiles) {
      canvas.save();
      canvas.clipRect(tile.clip.shift(origin), doAntiAlias: false);
      canvas.drawImageRect(tile.image,
        Rect.fromLTWH(0, 0, tile.image.width.toDouble(), tile.image.height.toDouble()),
        tile.rect.shift(origin), maskPaint);
      canvas.restore();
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

/// Logical vertical metrics are independent of a font's native line box.
double unifiedTextHeight(double size) => size * 1.2;
double unifiedTextBaseline(double size) => size * 0.98;

/// Preserve the reference horizontal advance, but use only the native
/// baseline to translate the raster. No reference ink is rendered/scanned.
FontRaster alignToUnifiedBaseline(
  FontRaster raster, Iterable<String> parts, TextStyle style, double spacing, {
  TextDirection direction = TextDirection.ltr,
}) {
  try {
    final size = style.fontSize!;
    var x = 0.0, width = 0.0;
    for (final part in parts) {
      final p = TextPainter(
        text: TextSpan(text: part, style: style),
        textDirection: direction,
      );
      try {
        p.layout();
        width = math.max(width, x + p.width);
        x += p.width + spacing;
      } finally {
        p.dispose();
      }
    }
    return raster.alignVertical(unifiedTextBaseline(size),
        unifiedTextHeight(size), layoutWidth: width, restoreHorizontalOrigin: true);
  } catch (_) {
    raster.dispose();
    rethrow;
  }
}

/// Measure with the original Flutter layout at logical output size, not
/// with the enlarged sampling size or Android's different line metrics.
({double height, double baseline}) originalTextMetrics(
  Iterable<String> parts, TextStyle style, {
  TextDirection direction = TextDirection.ltr,
}) {
  var height = 0.0, baseline = 0.0;
  for (final text in parts) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
    );
    try {
      painter.layout();
      height = math.max(height, painter.height);
      baseline = math.max(baseline,
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic));
    } finally {
      painter.dispose();
    }
  }
  return (height: height, baseline: baseline);
}

/// The actual ink can differ from the reported baseline (hinting, line
/// metrics, or path extraction). Use the center of the painted ink in the
/// same output-pixel coordinate system, rather than a font-specific offset.
double verticalInkShift(Rect? reference, Rect? actual, double fallback) {
  if (reference == null || actual == null || reference.isEmpty || actual.isEmpty) {
    return fallback;
  }
  return reference.center.dy - actual.center.dy;
}

/// Scan the actual painted alpha, without keeping an extra full-size bitmap.
/// Coordinates are output pixels, including negative bearings.
Future<Rect?> _measurePaintedInk(ui.Picture picture, Rect area) async {
  final left = area.left.floor(), top = area.top.floor();
  final right = area.right.ceil(), bottom = area.bottom.ceil();
  Rect? ink;
  for (var y = top; y < bottom; y += _sampleTile) {
    for (var x = left; x < right; x += _sampleTile) {
      final w = math.min(_sampleTile, right - x);
      final h = math.min(_sampleTile, bottom - y);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..translate(-x.toDouble(), -y.toDouble());
      canvas.drawPicture(picture);
      final tile = recorder.endRecording();
      final ui.Image image;
      try { image = await tile.toImage(w, h); }
      finally { tile.dispose(); }
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null) throw StateError('文字位置校正像素读取失败');
        final rgba = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        var l = w, t = h, r = 0, b = 0;
        for (var yy = 0; yy < h; yy++) {
          for (var xx = 0; xx < w; xx++) {
            if (rgba[(yy*w+xx)*4+3] == 0) continue;
            l = math.min(l, xx); t = math.min(t, yy);
            r = math.max(r, xx+1); b = math.max(b, yy+1);
          }
        }
        if (l < r && t < b) {
          final rect = Rect.fromLTRB((x+l).toDouble(), (y+t).toDouble(),
              (x+r).toDouble(), (y+b).toDouble());
          ink = ink == null ? rect : ink.expandToInclude(rect);
        }
      } finally { image.dispose(); }
    }
  }
  return ink;
}

/// Preserve the original Flutter line height and align the visible ink.
/// The reference uses exactly the ordinary TextPainter layout and paint
/// transform, including explicit grapheme spacing. It is never exported.
/// Consumes [raster], including on failure.
Future<FontRaster> alignToOriginalInk(
    FontRaster raster, Iterable<String> parts, TextStyle style,
    double spacing, double scale, {
    TextDirection direction = TextDirection.ltr,
}) async {
  final painters = <TextPainter>[];
  ui.Picture? referencePicture, actualPicture;
  try {
    final white = style.copyWith(foreground: Paint()..color = Colors.white);
    var height = 0.0, baseline = 0.0, x = 0.0;
    var left = 0.0, right = 0.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(scale);
    try {
      for (final part in parts) {
        final p = TextPainter(text: TextSpan(text: part, style: white),
          textDirection: direction);
        painters.add(p);
        p.layout();
        height = math.max(height, p.height);
        baseline = math.max(baseline,
          p.computeDistanceToActualBaseline(TextBaseline.alphabetic));
        left = math.min(left, x);
        right = math.max(right, x+p.width);
        p.paint(canvas, Offset(x,0));
        x += p.width + spacing;
      }
    } finally {
      referencePicture = recorder.endRecording();
    }
    final fallback = baseline - raster.baseline;
    if (raster.rect.isEmpty || painters.isEmpty) {
      return raster.alignVertical(baseline, height, layoutWidth: right);
    }
    // Reference bounds include bearings and expand if actual ink touches
    // the scan boundary. All scanning happens on the final output grid.
    var pad = math.max(2, ((style.fontSize ?? height)*scale).ceil());
    Rect? referenceInk;
    while (true) {
      final area = Rect.fromLTRB((left*scale).floorToDouble()-pad, -pad.toDouble(),
          (right*scale).ceilToDouble()+pad, (height*scale).ceilToDouble()+pad);
      referenceInk = await _measurePaintedInk(referencePicture, area);
      if (referenceInk == null ||
          (referenceInk.left > area.left && referenceInk.top > area.top &&
           referenceInk.right < area.right && referenceInk.bottom < area.bottom)) {
        break;
      }
      pad *= 2;
    }
    final actualRecorder = ui.PictureRecorder();
    try {
      final actualCanvas = Canvas(actualRecorder)..scale(scale);
      raster.paint(actualCanvas, Offset.zero, Colors.white);
    } finally {
      actualPicture = actualRecorder.endRecording();
    }
    final r = raster.rect;
    final actualInk = await _measurePaintedInk(actualPicture,
        Rect.fromLTRB(r.left*scale,r.top*scale,r.right*scale,r.bottom*scale).inflate(2));
    final shift = verticalInkShift(referenceInk, actualInk, fallback*scale)/scale;
    return raster.alignVertical(raster.baseline + shift, height, layoutWidth: right);
  } catch (_) {
    raster.dispose();
    rethrow;
  } finally {
    referencePicture?.dispose();
    actualPicture?.dispose();
    for (final p in painters) { p.dispose(); }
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

/// Record the complete shaped paragraph once. Rasterize tiles on the same
/// global 4x sample grid (one output-pixel halo for bilinear composition).
/// Peak temporary allocation is bounded by tile size, not text size.
Future<FontRaster> oversampleFont(
  String text, TextStyle style, double scale,
) async {
  if (!scale.isFinite || scale <= 0) throw ArgumentError('无效输出倍率');
  final s = scale * 4;
  final p = TextPainter(
    text: TextSpan(text: text, style: style.copyWith(
      foreground: Paint()..color = Colors.white,
    )),
    textDirection: TextDirection.ltr,
  )..layout();
  final tiles = <RasterTile>[];
  try {
    var pad = math.max(2, (style.fontSize! * scale).ceil());
    while (true) {
    final w = math.max(1, (p.width * scale).ceil() + pad * 2);
    final h = math.max(1, (p.height * scale).ceil() + pad * 2);
    final recorder = ui.PictureRecorder();
    final sampleCanvas = Canvas(recorder)
      ..translate(pad * 4.0, pad * 4.0)
      ..scale(s);
    p.paint(sampleCanvas, Offset.zero);
    final picture = recorder.endRecording();
    Rect? ink;
    try {
      for (var y=0; y<h; y+=_sampleTile) {
        for (var x=0; x<w; x+=_sampleTile) {
          final right = math.min(w, x+_sampleTile), bottom = math.min(h, y+_sampleTile);
          final sx=math.max(0,x-1), sy=math.max(0,y-1);
          final tw=math.min(w,right+1)-sx, th=math.min(h,bottom+1)-sy;
          final tileRecorder=ui.PictureRecorder();
          final canvas=Canvas(tileRecorder);
          canvas.translate(-sx*4.0,-sy*4.0);
          canvas.drawPicture(picture);
          final tilePicture=tileRecorder.endRecording();
          final ui.Image large;
          try { large=await tilePicture.toImage(tw*4,th*4); }
          finally { tilePicture.dispose(); }
          final Uint8List bytes;
          try {
            final data=await large.toByteData(format:ui.ImageByteFormat.rawRgba);
            if(data==null) throw StateError('超采样像素读取失败');
            bytes=averageAlpha4x(data.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes),tw,th);
          } finally { large.dispose(); }
          var l=right,t=bottom,r=x,b=y;
          for(var yy=y;yy<bottom;yy++){
            for(var xx=x;xx<right;xx++){
              if(bytes[((yy-sy)*tw+xx-sx)*4+3]==0) continue;
              l=math.min(l,xx);t=math.min(t,yy);r=math.max(r,xx+1);b=math.max(b,yy+1);
            }
          }
          if(r<=l||b<=t) continue;
          final extent=Rect.fromLTRB(l.toDouble(),t.toDouble(),r.toDouble(),b.toDouble());
          ink=ink==null?extent:ink.expandToInclude(extent);
          final image=await _rgba(bytes,tw,th);
          tiles.add(RasterTile(image,
            Rect.fromLTWH((sx-pad)/scale,(sy-pad)/scale,tw/scale,th/scale),
            Rect.fromLTRB((x-pad)/scale,(y-pad)/scale,(right-pad)/scale,(bottom-pad)/scale)));
        }
      }
    } finally { picture.dispose(); }
    final advance=p.width,height=p.height;
    final baseline=p.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    if(ink==null) return FontRaster(null,Rect.zero,Size(advance,height),baseline);
    if(ink.left==0||ink.top==0||ink.right==w||ink.bottom==h){
      for (final tile in tiles) { tile.image.dispose(); }
      tiles.clear();
      pad *= 2;
      continue;
    }
    final rect=Rect.fromLTRB((ink.left-pad)/scale,(ink.top-pad)/scale,
      (ink.right-pad)/scale,(ink.bottom-pad)/scale);
    final minX=math.min(0.0,rect.left),minY=math.min(0.0,rect.top);
    final shift=Offset(-minX,-minY);
    return FontRaster(null,rect.shift(shift),
      Size(math.max(advance,rect.right)-minX,math.max(height,rect.bottom)-minY),
      baseline-minY,horizontalOriginShift: shift.dx,
      tiles:tiles.map((t)=>RasterTile(t.image,t.rect.shift(shift),t.clip.shift(shift))).toList());
    }
  } catch (_) {
    for(final tile in tiles){tile.image.dispose();}
    rethrow;
  } finally { p.dispose(); }
}

Map<String, Object?> _nativeFontArgs(
  LoadedFont spec, String? path, double size, double spacing,
  double scale, String mode,
) => {
  'path': path,
  'family': spec.family ?? 'sans-serif',
  'face': spec.source?['faceIndex'] ?? 0,
  'size': size * scale,
  'spacing': spacing * scale,
  'weight': spec.weight,
  'italic': spec.italic,
  'faceItalic': spec.source == null ? false : effectiveItalic(spec.source!),
  'axes': {for (final v in spec.variations) v.axis: v.value},
  'mode': mode,
};

Future<FontRaster> nativeFontRaster(
  String text, LoadedFont spec, String? path, double size,
  double spacing, double scale, String mode,
) async {
  final result = await _channel.invokeMapMethod<String, dynamic>(
    'rasterFont',
    {..._nativeFontArgs(spec, path, size, spacing, scale, mode), 'text': text},
  );
  if (result == null) throw StateError('原生字体渲染未返回结果');
  return _decodeNativeFontRaster(result, scale, mode);
}

/// Batch independent graphemes without changing their shaping, raster size,
/// positions, alpha averaging, or Android renderer. Bounded channel payloads.
Future<List<FontRaster>> nativeFontRasterBatch(
  List<String> texts, LoadedFont spec, String? path, double size,
  double spacing, double scale, String mode,
) async {
  final output = <FontRaster>[];
  try {
    for (var i = 0; i < texts.length; i += 24) {
      final last = math.min(texts.length, i + 24);
      final response = await _channel.invokeListMethod<dynamic>(
        'rasterFonts',
        {
          ..._nativeFontArgs(spec, path, size, spacing, scale, mode),
          'texts': texts.sublist(i, last),
        },
      );
      if (response == null || response.length != last - i) {
        throw StateError('原生字体批量渲染返回数量不符');
      }
      for (final item in response) {
        output.add(await _decodeNativeFontRaster(
          Map<String, dynamic>.from(item as Map), scale, mode));
      }
    }
    return output;
  } catch (_) {
    for (final raster in output) {
      raster.dispose();
    }
    rethrow;
  }
}

Future<FontRaster> _decodeNativeFontRaster(
  Map<String, dynamic> result, double scale, String mode,
) async {
  double n(String key) => (result[key] as num).toDouble() / scale;
  if (mode == 'outline') return _outlineRaster(result, scale);
  final tiles = <RasterTile>[];
  final shift = Offset(n('shiftX'), n('shiftY'));
  try {
    for (final raw in result['tiles'] as List) {
      final tile = raw as Map;
      double v(String key) => (tile[key] as num).toDouble() / scale;
      final codec = await ui.instantiateImageCodec(tile['png'] as Uint8List);
      final ui.Image image;
      try { image = (await codec.getNextFrame()).image; }
      finally { codec.dispose(); }
      tiles.add(RasterTile(image,
        Rect.fromLTWH(v('x'),v('y'),v('width'),v('height')).shift(shift),
        Rect.fromLTWH(v('clipX'),v('clipY'),v('clipW'),v('clipH')).shift(shift)));
    }
    return FontRaster(null, Rect.fromLTWH(n('x'),n('y'),n('width'),n('height')),
      Size(n('advance'),n('lineHeight')),n('baseline'),tiles:tiles,
      horizontalOriginShift: shift.dx);
  } catch (_) {
    for (final tile in tiles) { tile.image.dispose(); }
    rethrow;
  }
}

ui.Path mergeGlyphOutline(Float32List commands, double size, double skew) {
  if (commands.isEmpty || !size.isFinite || size <= 0 || !skew.isFinite ||
      commands.any((x) => !x.isFinite)) {
    throw const FormatException('无效字形轮廓');
  }
  final path = ui.Path()
    ..fillType = commands[0] == 1 ? ui.PathFillType.evenOdd : ui.PathFillType.nonZero;
  var i = 1;
  // Perform PathOps in a stable em coordinate space, independently of size.
  const em = 1024.0;
  double x(int p) => commands[p] * em;
  double y(int p) => commands[p+1] * em;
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
  const epsilon = em * 0.0001;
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
  final factor = size / em;
  return merged.transform(Float64List.fromList([
    factor, 0, 0, 0,
    skew * factor, factor, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
  ]));
}

FontRaster _outlineRaster(Map<String, dynamic> result, double scale) {
  final paths = <ui.Path>[];
  final cache = <String, ui.Path>{};
  double n(String key) => (result[key] as num).toDouble() / scale;
  Rect? ink;
  final definitions = result['definitions'] as Map;
  for (final raw in result['glyphs'] as List) {
    final item = raw as Map;
    final id = item['key'] as String;
    final data = definitions[id] as Float32List;
    if (data.length == 1) continue;
    final size = (item['size'] as num).toDouble() / scale;
    final skew = (item['skew'] as num).toDouble();
    final key = '$id:$size:$skew';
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
      horizontalOriginShift: shift.dx,
      paths: paths.map((path) => path.shift(shift)).toList());
}
