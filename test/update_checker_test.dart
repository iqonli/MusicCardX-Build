import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musiccardx/model.dart';
import 'package:musiccardx/vendor/vers.dart';

void main() {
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
