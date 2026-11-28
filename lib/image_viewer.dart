import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';

class CardImageViewer extends StatelessWidget {
  final ui.Image image;
  const CardImageViewer({super.key, required this.image});
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: AppBar(title: Text('${image.width}×${image.height}')),
    // PhotoView's filterQuality switches its image-layout scaling path, which
    // does not apply to custom children. Bicubic is set on RawImage instead.
    body: PhotoView.customChild(
      childSize: Size(image.width.toDouble(), image.height.toDouble()),
      backgroundDecoration: const BoxDecoration(color: Colors.white),
      minScale: PhotoViewComputedScale.contained,
      maxScale: PhotoViewComputedScale.contained * 8,
      child: RawImage(image: image, filterQuality: FilterQuality.high),
    ),
  );
}

 
/// Owns the freshly rendered image, including if the user leaves while loading.
class PendingCardImageViewer extends StatefulWidget {
  final Future<ui.Image> Function() load;
  const PendingCardImageViewer({super.key, required this.load});
  @override
  State<PendingCardImageViewer> createState() => _PendingCardImageViewerState();
}
class _PendingCardImageViewerState extends State<PendingCardImageViewer> {
  ui.Image? image;
  Object? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        final result = await widget.load();
        if (!mounted) { result.dispose(); return; }
        setState(() => image = result);
      } catch (e) { if (mounted) setState(() => error = e); }
    });
  }
  @override
  void dispose() { image?.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => image != null
      ? CardImageViewer(image: image!)
      : Scaffold(appBar: AppBar(title: const Text('预览')),
          body: Center(child: error == null
              ? const CircularProgressIndicator()
              : Text('$error')));
}
