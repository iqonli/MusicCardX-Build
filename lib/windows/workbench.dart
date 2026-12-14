import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

final class WindowsOutputState {
  const WindowsOutputState({
    this.seed = '',
    this.size = '',
    this.millis,
    this.scale = 1,
    this.seeded = false,
    this.status,
  });
  final String seed, size;
  final int? millis;
  final double scale;
  final bool seeded;
  final String? status;
}

class WindowsOutputBar extends StatelessWidget {
  const WindowsOutputBar({
    super.key,
    required this.state,
    required this.onPreview,
    required this.onSeed,
    required this.onCopySeed,
    required this.onRefresh,
    required this.onFair,
    required this.onExport,
  });
  final ValueNotifier<WindowsOutputState> state;
  final VoidCallback onPreview, onSeed, onCopySeed, onRefresh, onFair;
  final Future<void> Function(String) onExport;
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ValueListenableBuilder<WindowsOutputState>(
      valueListenable: state,
      builder: (context, value, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            [
              if (value.size.isNotEmpty) value.size,
              '${value.scale}×',
              if (value.millis != null) '${value.millis}ms',
              if (value.status != null) value.status!,
            ].join('  '),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              FilledButton.tonal(onPressed: onPreview, child: const Text('预览')),
              OutlinedButton(onPressed: onSeed, child: const Text('Input')),
              OutlinedButton(
                onPressed: onCopySeed,
                child: Text('Copy seed: ${value.seed}'),
              ),
              IconButton(
                tooltip: '刷新种子',
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh),
              ),
              if (value.seeded)
                OutlinedButton(onPressed: onFair, child: const Text('博览会')),
              OutlinedButton(
                onPressed: () => onExport('copyImage'),
                child: const Text('复制'),
              ),
              OutlinedButton(
                onPressed: () => onExport('saveImage'),
                child: const Text('快速保存'),
              ),
              OutlinedButton(
                onPressed: () => onExport('saveAsImage'),
                child: const Text('保存'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Fixed-speed, non-inertial wheel animation. Pointer signal competition is
/// decided by Flutter's resolver, so a nested editor gets the first refusal.
class WindowsWheelScroll extends StatefulWidget {
  const WindowsWheelScroll({
    super.key,
    required this.storageKey,
    required this.children,
  });
  final String storageKey;
  final List<Widget> children;
  @override
  State<WindowsWheelScroll> createState() => _WindowsWheelScrollState();
}

class _WindowsWheelScrollState extends State<WindowsWheelScroll> {
  final controller = _WheelController();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: controller,
    thumbVisibility: true,
    child: Listener(
      onPointerDown: (_) {
        if (controller.hasClients) {
          (controller.position as _WheelPosition).stop();
        }
      },
      child: DesktopListView(
        controller: controller,
        storageKey: widget.storageKey,
        children: widget.children,
      ),
    ),
  );
}

// Intercept before Scrollable registers its own instant scroll handler. Keep
// drag, keyboard and scrollbar behavior native to the standard ListView.
class DesktopListView extends StatelessWidget {
  const DesktopListView({
    super.key,
    required this.controller,
    required this.storageKey,
    required this.children,
  });
  final ScrollController controller;
  final String storageKey;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ListView.builder(
    key: PageStorageKey(storageKey),
    controller: controller,
    scrollCacheExtent: const ScrollCacheExtent.pixels(180),
    padding: const EdgeInsets.fromLTRB(16, 10, 18, 24),
    itemCount: children.length,
    itemBuilder: (_, i) => children[i],
  );
}

class _WheelController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _WheelPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _WheelPosition extends ScrollPositionWithSingleContext {
  _WheelPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });
  double? target;
  int sequence = 0;
  void stop() {
    sequence++;
    if (target != null && hasPixels) jumpTo(pixels);
    target = null;
  }

  @override
  void pointerScroll(double delta) {
    if (delta == 0) {
      stop();
      return;
    }
    final prior = target ?? pixels;
    final base = (prior - pixels) * delta < 0 ? pixels : prior;
    final limit = (base + delta - pixels).clamp(-240.0, 240.0);
    final next = (pixels + limit).clamp(minScrollExtent, maxScrollExtent);
    if (next == pixels) {
      stop();
      return;
    }
    target = next;
    final ticket = ++sequence;
    final duration = (1000 * (next - pixels).abs() / 900).round().clamp(1, 280);
    animateTo(
      next,
      duration: Duration(milliseconds: duration),
      curve: Curves.linear,
    ).whenComplete(() {
      if (ticket == sequence) target = null;
    });
  }
}
