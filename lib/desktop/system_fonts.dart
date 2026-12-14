part of '../fonts.dart';

/// Extract only metadata and a content ID for Android-imported fonts. The
/// system font remains in its Windows location and is never copied to Config.
List<Map<String, dynamic>> inspectWindowsSystemFonts(
  Map<String, Object?> args,
) {
  final index = File(args['index']! as String);
  var previous = <String, dynamic>{};
  try {
    final cache = jsonDecode(index.readAsStringSync()) as Map<String, dynamic>;
    if (cache['version'] == 2) {
      previous = Map<String, dynamic>.from(cache['files'] as Map);
    }
  } catch (_) {
    // Missing or obsolete cached metadata is rebuilt.
  }
  final next = <String, dynamic>{};
  final rows = <Map<String, dynamic>>[];
  for (final path in (args['paths']! as List).cast<String>()) {
    try {
      final file = File(path);
      final stat = file.statSync();
      final signature = '${stat.size}:${stat.modified.microsecondsSinceEpoch}';
      final stored = previous[path];
      final List<Map<String, dynamic>> faces;
      if (stored is Map && stored['signature'] == signature) {
        faces = (stored['rows'] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
      } else {
        final data = file.readAsBytesSync();
        final hash = sha256.convert(data).toString();
        final filename = file.uri.pathSegments.last;
        faces = [
          for (final face in Sfnt.inspect(data, filename))
            {
              ...face,
              'id': face['fullName'],
              'localPath': path,
              'sha256': hash,
              'contentId': '$hash:${face['faceIndex']}',
            },
        ];
      }
      rows.addAll(faces);
      next[path] = {'signature': signature, 'rows': faces};
    } catch (_) {
      // Removed, cloud-only and unsupported fonts cannot block app startup.
    }
  }
  try {
    // This is disposable index metadata. A bad file is rebuilt on next launch.
    index.writeAsStringSync(
      jsonEncode({'version': 2, 'files': next}),
      flush: true,
    );
  } on FileSystemException {
    /* Font use does not depend on the cache. */
  }
  return rows;
}
