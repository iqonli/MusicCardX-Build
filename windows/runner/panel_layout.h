#pragma once

#include <algorithm>

namespace mcx::panel {

// Pure geometry, shared between paint, hit testing and the native regression
// tests. All Win32 input/output coordinates are physical client pixels.
struct Rect {
  int left, top, right, bottom;
  int width() const { return right - left; }
  int height() const { return bottom - top; }
  bool contains(int x, int y) const {
    return x >= left && x < right && y >= top && y < bottom;
  }
};

struct Layout {
  static constexpr int kCards = 20;
  int width, height, dpi;
  Layout(int w, int h, int dots)
      : width(std::max(1, w)), height(std::max(1, h)),
        dpi(std::max(48, dots)) {}
  int px(int logical) const { return (logical * dpi + 48) / 96; }
  int margin() const { return px(8); }

  int previewColumns() const {
    const int room = width - margin();
    return room >= 6 * px(92) ? 6 : (room >= 3 * px(92) ? 3 : 2);
  }
  Rect previewButton(int i) const {
    const int count = previewColumns();
    const int step = std::min(px(92), std::max(1, (width - margin()) / count));
    const int x = margin() + (i % count) * step;
    const int y = margin() + (i / count) * px(32);
    return {x, y, x + std::max(1, step - px(4)), y + px(28)};
  }
  Rect previewInfo() const {
    const int top = margin() + (6 / previewColumns()) * px(32);
    return {margin(), top, width - margin(), top + px(24)};
  }
  int previewTop() const { return previewInfo().bottom + margin(); }

  bool stacked() const { return width < px(580); }
  int fairTop() const { return px(stacked() ? 88 : 56); }
  Rect fairControl(int id) const {
    // At the 320-DIP minimum client width both rows remain usable. In the
    // wide layout the slider expands, not the numeric fields or action button.
    const int x = stacked() ? margin() : width - px(250);
    const int y = px(stacked() ? 48 : 12);
    const int right = stacked() ? width - margin() : x - px(12);
    switch (id) {
      case 30: return {margin(), px(12), px(78), px(40)};
      case 31: return {px(80), px(12), right - px(53), px(40)};
      case 32: return {right - px(45), px(12), right, px(40)};
      case 33: return {x, y, x + px(70), y + px(28)};
      case 34: return {x + px(76), y, x + px(121), y + px(28)};
      default: return {x + px(136), y, x + px(236), y + px(28)};
    }
  }
};

struct Grid {
  Layout layout;
  int columns;
  Grid(Layout area, int count)
      : layout(area), columns(std::clamp(count, 1, 10)) {}
  int cellWidth() const {
    return std::max(1, (layout.width - layout.margin()) / columns);
  }
  int rowHeight() const { return cellWidth() * 9 / 16 + layout.px(36); }
  int maxScroll() const {
    const int rows = (Layout::kCards + columns - 1) / columns;
    return std::max(0, rows * rowHeight() - (layout.height - layout.fairTop()));
  }
  int clampScroll(int scroll) const { return std::clamp(scroll, 0, maxScroll()); }
  Rect cell(int index, int scroll) const {
    const int left = layout.margin() + (index % columns) * cellWidth();
    const int top = layout.fairTop() + (index / columns) * rowHeight() - scroll;
    return {left, top, left + cellWidth() - layout.margin(),
            top + rowHeight() - layout.px(4)};
  }
  int hitTest(int x, int y, int scroll) const {
    if (x < layout.margin() || x >= layout.width ||
        y < layout.fairTop() || y >= layout.height) return -1;
    const int col = (x - layout.margin()) / cellWidth();
    const int row = (y - layout.fairTop() + scroll) / rowHeight();
    const int index = row * columns + col;
    if (col >= columns || index < 0 || index >= Layout::kCards) return -1;
    return cell(index, scroll).contains(x, y) ? index : -1;
  }
};
}  // namespace mcx::panel
