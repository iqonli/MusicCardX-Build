#include "../runner/panel_layout.h"
#include <cstdlib>
#include <iostream>

using mcx::panel::Grid;
using mcx::panel::Layout;
using mcx::panel::Rect;

static void require(bool condition) {
  if (!condition) { std::cerr << "Panel geometry invariant failed\n"; std::exit(1); }
}

int main() {
  for (const int dpi : {96, 120, 144, 192, 240}) {
    for (const int width : {320, 412, 579, 580, 1000, 1920}) {
      const Layout layout{width * dpi / 96, 720 * dpi / 96, dpi};
      const auto check = [&](Rect r, int limit) {
        require(r.left >= 0 && r.right <= layout.width && r.width() > 0);
        require(r.top >= 0 && r.bottom <= limit && r.height() > 0);
      };
      for (int i = 0; i < 6; ++i) {
        check(layout.previewButton(i), layout.previewInfo().top);
        check(layout.fairControl(30 + i), layout.fairTop());
      }
      check(layout.previewInfo(), layout.previewTop());
      for (int count = 1; count <= 10; ++count) {
        const Grid grid{layout, count};
        require(grid.clampScroll(-1) == 0);
        require(grid.clampScroll(1000000) == grid.maxScroll());
        require(grid.hitTest(0, layout.fairTop(), 0) == -1);
        require(grid.hitTest(layout.margin(), layout.fairTop() - 1, 0) == -1);
        require(grid.hitTest(layout.width - 1, layout.fairTop(), 0) == -1);
        for (int i = 0; i < Layout::kCards; ++i) {
          const auto original = grid.cell(i, 0);
          const auto scroll = grid.clampScroll(original.top - layout.fairTop());
          const auto cell = grid.cell(i, scroll);
          require(grid.hitTest(cell.left, cell.top, scroll) == i);
          require(grid.hitTest(cell.right, cell.top, scroll) == -1);
          require(grid.hitTest(cell.left, cell.bottom, scroll) == -1);
        }
        // After jumping to the last page an increase in columns or height
        // must clamp both the animated offset and the target immediately.
        const Grid dense{layout, 10};
        require(dense.clampScroll(grid.maxScroll()) <= dense.maxScroll());
        if (Layout::kCards % count != 0) {
          const auto empty = grid.cell(Layout::kCards, grid.maxScroll());
          require(grid.hitTest(empty.left, empty.top, grid.maxScroll()) == -1);
        }
      }
    }
  }
  std::cout << "Panel layout passed: five DPI settings, six widths, 1-10 columns.\n";
}
