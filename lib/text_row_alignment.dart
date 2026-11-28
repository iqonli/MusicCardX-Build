import 'dart:math' as math;

/// The logical layout supplied by the actual painted text, not ink bounds.
/// All baselines use TextBaseline.alphabetic.
class TextBoxMetrics {
  final double fontSize;
  final double height;
  final double baseline;
  const TextBoxMetrics(this.fontSize, this.height, this.baseline);
}

class TextRowLayout {
  /// Top offsets measured from the beginning of this complete row.
  final List<double> offsets;
  final double height;
  final int referenceIndex;
  const TextRowLayout(this.offsets, this.height, this.referenceIndex);
}

/// The first item wins when the two text styles have the same font size.
/// In baseline mode the largest-font item retains its center-aligned
/// reference position, and all others are translated to its alphabetic
/// baseline. The occupied row expands to contain every translated line box.
TextRowLayout positionTextRow(List<TextBoxMetrics> items, String mode,
    {double minimumHeight = 40}) {
  if (items.isEmpty) throw ArgumentError('Empty text row');
  var reference = 0;
  for (var i = 1; i < items.length; i++) {
    if (items[i].fontSize > items[reference].fontSize) reference = i;
  }
  final nominalHeight = items.fold<double>(
      minimumHeight, (h, item) => math.max(h, item.height));
  final offsets = List<double>.filled(items.length, 0);
  if (mode == 'baseline') {
    final ref = items[reference];
    final refTop = (nominalHeight - ref.height) / 2;
    final sharedBaseline = refTop + ref.baseline;
    for (var i = 0; i < items.length; i++) {
      offsets[i] = sharedBaseline - items[i].baseline;
    }
  } else {
    for (var i = 0; i < items.length; i++) {
      switch (mode) {
        case 'top':
          offsets[i] = 0;
        case 'bottom':
          offsets[i] = nominalHeight - items[i].height;
        case 'middle':
        default:
          offsets[i] = (nominalHeight - items[i].height) / 2;
      }
    }
  }
  final first = offsets.fold<double>(0, math.min);
  var last = nominalHeight;
  for (var i = 0; i < items.length; i++) {
    last = math.max(last, offsets[i] + items[i].height);
  }
  return TextRowLayout(
      [for (final y in offsets) y - first], last - first, reference);
}
