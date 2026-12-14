import 'dart:async';
import 'dart:collection';
import 'dart:io';

/// Limits simultaneous Win32 C++ jobs without changing the Android renderer or
/// its equations. Gallery thumbnails never jump ahead of a waiting editor.
final class WindowsRenderBudget {
  WindowsRenderBudget(this.capacity) : assert(capacity > 0);
  static final instance = WindowsRenderBudget(
    (Platform.numberOfProcessors - 2).clamp(1, 4),
  );
  final int capacity;
  final _editor = Queue<_Job>();
  final _gallery = Queue<_Job>();
  int _active = 0;

  Future<T> run<T>(
    Future<T> Function(int workers) operation, {
    required bool background,
  }) {
    final result = Completer<T>();
    final workers = background ? 1 : capacity.clamp(1, 2);
    (background ? _gallery : _editor).add(
      _Job(workers, () async {
        try {
          result.complete(await operation(workers));
        } catch (e, stack) {
          result.completeError(e, stack);
        }
      }),
    );
    _drain();
    return result.future;
  }

  void _drain() {
    while (_editor.isNotEmpty || _gallery.isNotEmpty) {
      final queue = _editor.isEmpty ? _gallery : _editor;
      if (_active + queue.first.workers > capacity) return;
      final job = queue.removeFirst();
      _active += job.workers;
      unawaited(
        job.run().whenComplete(() {
          _active -= job.workers;
          _drain();
        }),
      );
    }
  }
}

final class _Job {
  const _Job(this.workers, this.run);
  final int workers;
  final Future<void> Function() run;
}
