import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';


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

/// Measures the real layout of the TextPainters used by ordinary rendering.
/// Each grapheme may invoke font fallback and report a different alphabetic
/// baseline; preserve that vertical extent in the logical text box.
({double height, double baseline, double width}) originalTextMetrics(
  Iterable<String> parts, TextStyle style, {
  double spacing = 0,
  TextDirection direction = TextDirection.ltr,
}) {
  var width = 0.0, advance = 0.0, baseline = 0.0;
  final heights = <double>[];
  final baselines = <double>[];
  for (final text in parts) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
    );
    try {
      painter.layout();
      final b = painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      heights.add(painter.height);
      baselines.add(b);
      baseline = math.max(baseline, b);
      width = math.max(width, advance + painter.width);
      advance += painter.width + spacing;
    } finally {
      painter.dispose();
    }
  }
  var height = 0.0;
  for (var i = 0; i < heights.length; i++) {
    height = math.max(height, baseline - baselines[i] + heights[i]);
  }
  return (height: height, baseline: baseline, width: width);
}

/// Supersampling changes only raster quality. Restore the pixel mask to the
/// same logical line box / alphabetic baseline as the ordinary TextPainter.
/// Any padding used while sampling is unrelated to the logical baseline.
FontRaster alignToTextLayout(
  FontRaster raster, Iterable<String> parts, TextStyle style,
  double spacing, {
  TextDirection direction = TextDirection.ltr,
}) {
  try {
    final metrics = originalTextMetrics(parts, style,
        spacing: spacing, direction: direction);
    return raster.alignVertical(metrics.baseline, metrics.height,
        layoutWidth: metrics.width, restoreHorizontalOrigin: true);
  } catch (_) {
    raster.dispose();
    rethrow;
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

