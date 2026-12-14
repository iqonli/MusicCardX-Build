/// Private app history, independent of card presets and configuration imports.
class UpdateSourceHistory {
  final samples = <String, List<Map<String, dynamic>>>{};

  void restore(dynamic raw) {
    if (raw is! Map) return;
    for (final entry in raw.entries) {
      if (entry.key is! String || entry.value is! List) continue;
      final valid = <Map<String, dynamic>>[];
      for (final sample in entry.value as List) {
        if (sample is Map && sample['ms'] is int && sample['ms'] >= 0 &&
            sample['success'] is bool) {
          valid.add({'ms': sample['ms'], 'success': sample['success']});
        }
      }
      if (valid.isNotEmpty) {
        samples[entry.key as String] = valid.skip(valid.length > 5 ? valid.length - 5 : 0).toList();
      }
    }
  }

  void record(String source, int ms, bool success) {
    final list = samples.putIfAbsent(source, () => []);
    list.add({'ms': ms, 'success': success});
    if (list.length > 5) list.removeAt(0);
  }

  List<String> order(List<String> cn) {
    double average(String source) {
      final list = samples[source];
      if (list == null || list.isEmpty) return double.infinity;
      return list.fold<double>(0, (sum, item) => sum + (item['ms'] as int)) / list.length;
    }
    final indices = List<int>.generate(cn.length, (i) => i);
    indices.sort((a, b) {
      final comparison = average(cn[a]).compareTo(average(cn[b]));
      return comparison == 0 ? a.compareTo(b) : comparison;
    });
    return [for (final i in indices) cn[i]];
  }
}
