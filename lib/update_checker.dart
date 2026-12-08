import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'update_source_history.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dialog_buttons.dart';
import 'model.dart';
import 'vendor/vers.dart';

const appVerName = String.fromEnvironment('MCX_VER_NAME', defaultValue: '1.5.3');
// Release CI supplies the compilation timestamp, never the publication date.
const appVerDate = String.fromEnvironment('MCX_VER_DATE');

class AppUpdateChecker extends ChangeNotifier {
  final bool Function() autoEnabled;
  final Future<void> Function(bool) saveAuto;
  bool checking = false;
  bool _disposed = false;
  AppUpdateChecker({required this.autoEnabled, required this.saveAuto});

  Future<void> toggleAuto() async {
    final pending = saveAuto(!autoEnabled());
    notifyListeners();
    await pending;
  }

  Future<void> check(BuildContext context) async {
    if (checking || _disposed) return;
    checking = true;
    notifyListeners();
    VersClient? client;
    Future<void>? survey;
    try {
      final manifest = jsonDecode(
        await rootBundle.loadString('assets/vers_sources.json'),
      ) as Map<String, dynamic>;
      final history = UpdateSourceHistory();
      File? historyFile;
      try {
        final root = await platform.invokeMethod<String>('storageRoot');
        if (root != null) {
          historyFile = File('$root/update-source-history.json');
          if (await historyFile.exists()) {
            history.restore(jsonDecode(await historyFile.readAsString()));
          }
        }
      } catch (_) { /* A damaged history must not prevent checking. */ }
      client = VersClient(sources: history.order(
        List<String>.from(manifest['CN'] as List),
      ));
      final first = Completer<VersResult>();
      survey = client.checkAndSurvey(jsonEncode({
        'schemaVer': 1,
        'app': 'musiccardx',
        'verName': appVerName,
        'verDate': appVerDate,
      }), onResult: first.complete, onLatency: (source, ms, success) async {
        history.record(source, ms, success);
        try {
          final file = historyFile;
          if (file != null) {
            final temporary = File('${file.path}.tmp');
            await temporary.writeAsString(jsonEncode(history.samples), flush: true);
            await temporary.rename(file.path);
          }
        } catch (_) { /* Keep checking even when storage is unavailable. */ }
      });
      final result = await first.future;
      if (_disposed || !context.mounted) return;
      if (result.status == 'ERROR') {
        _failure(context);
      } else if (result.status == 'UPDATE') {
        final remote = result.remote!;
        final download = remote['urlDown'];
        final web = remote['urlWeb'];
        final url = download is String && download.trim().isNotEmpty
            ? download : web is String ? web : '';
        final note = remote['note'] is String ? remote['note'] as String : '';
        await showCardDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('有新版本'),
            content: SizedBox(
              width: 420,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(dialogContext).height * .55,
                ),
                child: Scrollbar(
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    primary: true,
                    child: SelectionArea(child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(TextSpan(children: [
                          const TextSpan(text: '$appVerName → '),
                          TextSpan(
                            text: remote['verName'] is String
                                ? remote['verName'] as String : '',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ])),
                        if (note.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Text(note),
                        ],
                      ],
                    )),
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  try {
                    await platform.invokeMethod('openUrl', {'url': url});
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                  } catch (_) {
                    if (dialogContext.mounted) _failure(dialogContext);
                  }
                },
                child: const Text('打开下载页面'),
              ),
            ],
          ),
        );
      }
    } catch (_) {
      if (!_disposed && context.mounted) _failure(context);
    } finally {
      await survey;
      client?.close();
      checking = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _failure(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      duration: Duration(milliseconds: 1500),
      content: Text('检查更新失败'),
    ));
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
