import 'dart:async';

import 'update_source_history.dart';
import 'vendor/vers.dart';

/// Foreground requests finish independently of the single background survey.
class UpdateSession {
  final List<String> sources;
  final VersClient Function(List<String>) createClient;
  final Future<void> Function(UpdateSourceHistory) save;
  UpdateSourceHistory history;
  bool _surveyRunning = false;
  bool get surveyRunning => _surveyRunning;

  UpdateSession({
    required this.sources,
    required this.history,
    required this.createClient,
    required this.save,
  });

  Future<VersResult> check(String localJson) async {
    final client = createClient(history.order(sources));
    if (_surveyRunning) {
      try {
        return await client.check(localJson);
      } finally {
        client.close();
      }
    }
    _surveyRunning = true;
    final first = Completer<VersResult>();
    unawaited(_survey(client, localJson, first));
    return first.future;
  }

  Future<void> _survey(
    VersClient client, String localJson, Completer<VersResult> first,
  ) async {
    final pending = <(String, int, bool)>[];
    try {
      await client.checkAndSurvey(localJson,
        onResult: (result) {
          if (!first.isCompleted) first.complete(result);
        },
        onLatency: (source, ms, success) async {
          pending.add((source, ms, success));
        },
      );
      // Publish only a complete round. Foreground checks never see partial data.
      final next = UpdateSourceHistory()..restore(history.samples);
      for (final sample in pending) {
        next.record(sample.$1, sample.$2, sample.$3);
      }
      history = next;
      await save(next);
    } catch (error) {
      if (!first.isCompleted) {
        first.complete(VersResult('ERROR', null, null, null, '$error'));
      }
      // Persistence failure cannot invalidate an already delivered result.
    } finally {
      client.close();
      _surveyRunning = false;
    }
  }
}
