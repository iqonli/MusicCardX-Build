import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musiccardx/model.dart';
import 'package:musiccardx/update_source_history.dart';
import 'package:musiccardx/update_session.dart';
import 'package:musiccardx/vendor/vers.dart';

void main() {
  test('repeat check returns while only the original survey keeps running', () async {
    final slow = Completer<http.Response>();
    final reachedSlow = Completer<void>();
    final saved = Completer<void>();
    var slowRequests = 0;
    var saves = 0;
    final orders = <List<String>>[];
    final session = UpdateSession(
      sources: ['https://a.invalid', 'https://b.invalid'],
      history: UpdateSourceHistory(),
      createClient: (sources) {
        orders.add(List.of(sources));
        return VersClient(sources: sources, client: MockClient((request) async {
          if (request.url.host == 'b.invalid') {
            slowRequests++;
            if (!reachedSlow.isCompleted) reachedSlow.complete();
            return slow.future;
          }
          return http.Response('{"schemaVer":1,"app":"musiccardx","verName":"2"}', 200);
        }));
      },
      save: (_) async {
        saves++;
        saved.complete();
      },
    );
    const local = '{"schemaVer":1,"app":"musiccardx","verName":"1"}';
    expect((await session.check(local)).status, 'UPDATE');
    await reachedSlow.future;
    expect(session.surveyRunning, true);
    expect(session.history.samples, isEmpty);
    expect((await session.check(local)).status, 'UPDATE');
    expect(session.history.samples, isEmpty);
    expect(slowRequests, 1);
    expect(orders, [
      ['https://a.invalid', 'https://b.invalid'],
      ['https://a.invalid', 'https://b.invalid'],
    ]);
    slow.complete(http.Response('{"schemaVer":1,"app":"musiccardx","verName":"2"}', 200));
    await saved.future;
    await Future<void>.delayed(Duration.zero);
    expect(session.surveyRunning, false);
    expect(session.history.samples.keys, containsAll(['https://a.invalid', 'https://b.invalid']));
    expect(saves, 1);
  });

  test('CN fallback, partial averages and five-sample rolling window', () {
    final history = UpdateSourceHistory();
    const cn = ['a', 'b', 'c'];
    expect(history.order(cn), cn);
    history.record('a', 100, true);
    history.record('a', 300, true);
    history.record('b', 150, true);
    expect(history.order(cn), ['b', 'a', 'c']);
    for (var i = 0; i < 5; i++) {
      history.record('a', 10, true);
    }
    expect(history.samples['a']!.length, 5);
    expect(history.order(cn), ['a', 'b', 'c']);
    final restored = UpdateSourceHistory()..restore(jsonDecode(jsonEncode(history.samples)));
    expect(restored.order(cn), ['a', 'b', 'c']);
  });

  test('reports first result then continues surveying every source', () async {
    final visited = <String>[];
    final measurements = <String>[];
    final results = <VersResult>[];
    final client = VersClient(sources: ['https://a.invalid', 'https://b.invalid'],
      client: MockClient((request) async {
        visited.add(request.url.host);
        if (request.url.host == 'b.invalid') expect(results.length, 1);
        return http.Response('{"schemaVer":1,"app":"musiccardx","verName":"2"}', 200);
      }),
    );
    addTearDown(client.close);
    await client.checkAndSurvey('{"schemaVer":1,"app":"musiccardx","verName":"1"}',
      onResult: results.add,
      onLatency: (source, ms, success) async {
        expect(ms, greaterThanOrEqualTo(0));
        expect(success, true);
        measurements.add(source);
      },
    );
    expect(visited, ['a.invalid', 'b.invalid']);
    expect(measurements.length, 2);
    expect(results.single.status, 'UPDATE');
  });
  test('compilation date is passed to the library and takes precedence', () async {
    final client = VersClient(
      sources: ['https://example.invalid'],
      client: MockClient((request) async {
        expect(request.url.path, '/musiccardx.json');
        return http.Response(jsonEncode({
          'schemaVer': 1,
          'app': 'musiccardx',
          'verName': '1.5.3',
          'verDate': '2026-12-09T00:00:00Z',
          'urlWeb': 'https://example.invalid/download',
        }), 200);
      }),
    );
    addTearDown(client.close);
    final result = await client.check(jsonEncode({
      'schemaVer': 1,
      'app': 'musiccardx',
      'verName': '1.5.3',
      'verDate': '2026-12-08T00:00:00Z',
    }));
    expect(result.status, 'UPDATE');
    expect(result.comparedBy, 'verDate');
    expect(result.remote!['urlWeb'], 'https://example.invalid/download');
  });

  test('automatic checking is off by default and survives serialization', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await CardDocument.initialize();
    final doc = CardDocument.fresh();
    expect(doc.data['autoCheckUpdates'], false);
    doc.data['autoCheckUpdates'] = true;
    final restored = CardDocument.fromJson(
      jsonDecode(jsonEncode(doc.data)) as Map<String, dynamic>,
    );
    expect(restored.data['autoCheckUpdates'], true);
  });
}
