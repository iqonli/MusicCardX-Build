import 'dart:async';
import 'dart:io';

import 'dialog_buttons.dart';
import 'font_raster.dart';

import 'package:flutter/material.dart';

import 'fonts.dart';
import 'font_style.dart';
import 'weight_dialog.dart';

class FontPreviewPage extends StatefulWidget {
  final Map<String, dynamic> row;
  final bool selecting;
  final int? initialWeight;
  final String overlapMode;
  final bool unifiedBaseline;
  const FontPreviewPage({super.key, required this.row, this.selecting = false, this.initialWeight, this.overlapMode = 'off', this.unifiedBaseline = true});
  @override
  State<FontPreviewPage> createState() => _FontPreviewPageState();
}

class _FontPreviewPageState extends State<FontPreviewPage> {
  final repo = FontRepository.instance;
  late String sample = repo.sample;
  late double size = repo.previewSize;
  late int weight = fontAxes(widget.row).any((a) => a['tag'] == 'wght')
      ? (widget.initialWeight ?? effectiveWeight(widget.row))
      : effectiveWeight(widget.row);
  late Future<LoadedFont> loaded = repo.resolve(
    '${widget.row['id']}',
    weight: weight,
    overlapMode: widget.overlapMode,
  );
  void setWeight(int n) {
    setState(() {
      weight = n;
      loaded = repo.resolve('${widget.row['id']}', weight: n, overlapMode: widget.overlapMode);
    });
  }

  Widget weightControl() {
    final group = repo.rows
        .where((r) => r['familyKey'] == widget.row['familyKey'])
        .toList();
    final axes = group
        .expand(fontAxes)
        .where((a) => a['tag'] == 'wght')
        .toList();
    final choices = group.map(effectiveWeight).toSet().toList()..sort();
    if (choices.isEmpty) choices.add(weight);
    return WeightControl(
      value: weight.toDouble(),
      min: axes.isEmpty ? 1 : (axes.first['min'] as num).toDouble(),
      max: axes.isEmpty ? 1000 : (axes.first['max'] as num).toDouble(),
      variable: axes.isNotEmpty,
      family: group,
      choices: choices,
      onChanged: setWeight,
    );
  }

  final _source = _PreviewFontSource();

  @override
  void dispose() {
    _source.close();
    super.dispose();
  }

  Widget preview(LoadedFont font, double size) {
    final text = sample.replaceAll('\n', ' ');
    final mode = widget.overlapMode;
    final scaledSize = MediaQuery.textScalerOf(context).scale(size);
    final referenceStyle = DefaultTextStyle.of(context).style
        .merge(font.style(size))
        .copyWith(fontSize: scaledSize, color: Colors.black);
    final useRaster = font.variable &&
        (mode == 'oversample' || mode == 'android' || mode == 'outline');
    return Container(
      width: double.infinity,
      color: const Color(0xffffffff),
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: useRaster
            ? _RasterPreview(
                source: _source,
                font: font,
                text: text,
                size: scaledSize,
                referenceStyle: referenceStyle,
                unifiedBaseline: widget.unifiedBaseline,
                scale: MediaQuery.devicePixelRatioOf(context),
                mode: mode,
              )
            : widget.unifiedBaseline
                ? _unifiedPreview(text, referenceStyle, scaledSize)
                : Text(text, style: font.style(size).copyWith(color: const Color(0xff000000))),
      ),
    );
  }
  Widget _unifiedPreview(String text, TextStyle style, double size) {
    final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr);
    try {
      painter.layout();
      return CustomPaint(
        size: Size(painter.width, unifiedTextHeight(size)),
        painter: _UnifiedPreviewPainter(text, style),
      );
    } finally {
      painter.dispose();
    }
  }

  Future<void> information() async {
    final bytes = await repo.bytes(widget.row);
    final meta = Sfnt.inspect(
      bytes,
      '${widget.row['fileName']}',
    ).firstWhere((r) => r['faceIndex'] == widget.row['faceIndex']);
    if (!mounted) return;
    final names = Map<String, dynamic>.from(meta['names'] ?? {});
    await showCardDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('字体信息'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in {
                  '4': 'Full Name',
                  '1': 'Font Family',
                  '2': 'Font Subfamily',
                  '3': 'Unique Subfamily Identification',
                  '5': 'Version',
                  '6': 'PostScript',
                  '9': 'Designer',
                  '0': 'Copyright',
                  '13': 'License',
                  '14': 'License URL',
                  '16': 'Typographic Family',
                  '17': 'Typographic Subfamily',
                }.entries) ...[
                  Text(
                    e.value,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  SelectableText('${names[e.key] ?? '-'}'),
                  const SizedBox(height: 12),
                ],
                Text('字重 ${meta['weight']}  面 ${meta['faceIndex']}'),
                for (final axis in fontAxes(meta))
                  Text(
                    '${axis['tag']}: ${axis['min']} – ${axis['max']} (${axis['default']})',
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void persist() {
    repo.sample = sample;
    repo.previewSize = size;
    repo.save();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${widget.row['fullName']}'),
      actions: [
        IconButton(
          tooltip: '字体信息',
          onPressed: information,
          icon: const Icon(Icons.info_outline),
        ),
        if (widget.selecting)
          IconButton(
            tooltip: '选择字体',
            onPressed: () => Navigator.pop(context, '${widget.row['id']}'),
            icon: const Icon(Icons.check),
          ),
      ],
    ),
    body: FutureBuilder<LoadedFont>(
      future: loaded,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('字体加载失败：${snapshot.error}'));
        }
        if (snapshot.connectionState != ConnectionState.done || !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final font = snapshot.data!;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              '${widget.row['family']}  ${widget.row['subfamily']}\n${widget.row['fileName']}\n字重 ${widget.row['weight']}',
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: sample,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '预览文本'),
              onChanged: (s) {
                setState(() => sample = s);
                persist();
              },
            ),
            const SizedBox(height: 12),
            const Text('字重'),
            weightControl(),
            for (final n in [12, 18, 24, 36, 48, 60, 72, 80, 88, 96])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(width: 30, child: Text('$n')),
                    Expanded(child: preview(font, n.toDouble())),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            TextFormField(
              initialValue: size.toInt().toString(),
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '自定义字号 1–512'),
              onChanged: (s) {
                final n = double.tryParse(s);
                if (n != null && n >= 1 && n <= 512) {
                  setState(() => size = n);
                  persist();
                }
              },
            ),
            const SizedBox(height: 12),
            preview(font, size),
            const SizedBox(height: 40),
          ],
        );
      },
    ),
  );
}


/// One shared-library copy per preview page and font identity. Active native
/// calls retain their source until completion, including after navigation.
class _PreviewFontSource {
  Future<Directory>? _directory;
  final _paths = <String, Future<String>>{};
  int _active = 0;
  bool _closed = false;

  Future<String> _path(LoadedFont font) {
    final row = font.source!;
    final local = row['localPath'];
    if (local is String) return Future.value(local);
    final hash = '${row['sha256']}';
    return _paths.putIfAbsent(hash, () async {
      final directory = await (_directory ??= Directory.systemTemp.createTemp('mcx-font-preview-'));
      final file = File('${directory.path}/$hash.font');
      await file.writeAsBytes(await FontRepository.instance.bytes(row));
      return file.path;
    });
  }

  Future<FontRaster> render(LoadedFont font, String text, double size,
      double scale, String mode, TextStyle referenceStyle, bool unifiedBaseline) async {
    if (_closed) throw StateError('字体预览已关闭');
    _active++;
    try {
      final raster = mode == 'oversample'
          ? await oversampleFont(text, referenceStyle, scale)
          : await nativeFontRaster(text, font, await _path(font),
              size, 0, scale, mode);
      return unifiedBaseline
          ? alignToUnifiedBaseline(raster, [text], referenceStyle, 0)
          : await alignToOriginalInk(raster, [text], referenceStyle, 0, scale);
    } finally {
      _active--;
      _cleanup();
    }
  }

  void close() {
    _closed = true;
    _cleanup();
  }

  void _cleanup() {
    if (!_closed || _active != 0 || _directory == null) return;
    final directory = _directory!;
    _directory = null;
    _paths.clear();
    unawaited(directory.then<void>((dir) async {
      if (await dir.exists()) await dir.delete(recursive: true);
    }).catchError((Object _) {}));
  }
}

class _RasterPreview extends StatefulWidget {
  final _PreviewFontSource source;
  final LoadedFont font;
  final String text, mode;
  final double size, scale;
  final TextStyle referenceStyle;
  final bool unifiedBaseline;
  const _RasterPreview({
    required this.source, required this.font, required this.text,
    required this.size, required this.scale, required this.mode,
    required this.referenceStyle, required this.unifiedBaseline,
  });
  @override
  State<_RasterPreview> createState() => _RasterPreviewState();
}

class _RasterPreviewState extends State<_RasterPreview> {
  FontRaster? _raster;
  String? _error;
  Timer? _timer;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _RasterPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.font != widget.font || oldWidget.text != widget.text ||
        oldWidget.mode != widget.mode || oldWidget.size != widget.size ||
        oldWidget.scale != widget.scale ||
        oldWidget.referenceStyle != widget.referenceStyle ||
        oldWidget.unifiedBaseline != widget.unifiedBaseline) {
      _schedule();
    }
  }

  void _releaseRaster() {
    final old = _raster;
    _raster = null;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _schedule() {
    _timer?.cancel();
    final revision = ++_revision;
    _releaseRaster();
    _error = null;
    _timer = Timer(const Duration(milliseconds: 120), () async {
      try {
        final result = await widget.source.render(widget.font, widget.text,
            widget.size, widget.scale, widget.mode, widget.referenceStyle,
            widget.unifiedBaseline);
        if (!mounted || revision != _revision) {
          result.dispose();
          return;
        }
        setState(() => _raster = result);
      } catch (error) {
        if (mounted && revision == _revision) {
          setState(() => _error = '字体预览失败：$error');
        }
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _revision++;
    _raster?.dispose();
    _raster = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final raster = _raster;
    if (_error != null) {
      return SizedBox(width: 260, child: Text(_error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error)));
    }
    if (raster == null) {
      return const Padding(padding: EdgeInsets.all(8),
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    return CustomPaint(size: raster.size, painter: _PreviewPainter(raster));
  }
}

class _PreviewPainter extends CustomPainter {
  final FontRaster raster;
  _PreviewPainter(this.raster);
  @override
  void paint(Canvas canvas, Size size) => raster.paint(canvas, Offset.zero, Colors.black);
  @override
  bool shouldRepaint(covariant _PreviewPainter oldDelegate) => oldDelegate.raster != raster;
}


class _UnifiedPreviewPainter extends CustomPainter {
  final String text;
  final TextStyle style;
  _UnifiedPreviewPainter(this.text, this.style);
  @override
  void paint(Canvas canvas, Size size) {
    final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr);
    try {
      painter.layout();
      final y = unifiedTextBaseline(style.fontSize!) -
          painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      painter.paint(canvas, Offset(0, y));
    } finally {
      painter.dispose();
    }
  }
  @override
  bool shouldRepaint(covariant _UnifiedPreviewPainter oldDelegate) =>
      oldDelegate.text != text || oldDelegate.style != style;
}
