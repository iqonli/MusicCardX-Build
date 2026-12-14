import 'package:flutter/material.dart';

/// A family-only picker. The return type deliberately has no size, slant or weight.
class WindowsFontFamilyDialog extends StatefulWidget {
  const WindowsFontFamilyDialog({
    super.key,
    required this.families,
    required this.initial,
    this.onChooseFile,
    this.labels = const {},
  });
  final List<String> families;
  final String initial;
  final VoidCallback? onChooseFile;
  final Map<String, String> labels;
  String label(String id) => id.isEmpty ? '系统默认' : labels[id] ?? id;

  @override
  State<WindowsFontFamilyDialog> createState() =>
      _WindowsFontFamilyDialogState();
}

class _WindowsFontFamilyDialogState extends State<WindowsFontFamilyDialog> {
  late String _selected = widget.initial;
  late final TextEditingController _filter =
      TextEditingController(
          text:
              widget.initial.isNotEmpty &&
                  widget.families.contains(widget.initial)
              ? widget.label(widget.initial)
              : '',
        )
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset:
              widget.initial.isNotEmpty &&
                  widget.families.contains(widget.initial)
              ? widget.label(widget.initial).length
              : 0,
        );

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _filter.text.trim().toLowerCase();
    final visible = widget.families
        .where(
          (name) => q.isEmpty || widget.label(name).toLowerCase().contains(q),
        )
        .toList(growable: false);
    return AlertDialog(
      title: const Text('选择字体家族'),
      content: SizedBox(
        width: 490,
        height: 350,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.initial.isNotEmpty)
              Text(
                '当前字体：${widget.label(widget.initial)}',
                overflow: TextOverflow.ellipsis,
              ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('desktop-font-family-filter'),
              controller: _filter,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '搜索字体家族',
                suffixIcon: IconButton(
                  tooltip: '清空搜索',
                  onPressed: () {
                    _filter.clear();
                    setState(() {});
                  },
                  icon: const Icon(Icons.clear),
                ),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (visible.length == 1) Navigator.pop(context, visible.single);
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child: visible.isEmpty
                  ? const Center(child: Text('没有匹配的字体家族'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, i) {
                        final name = visible[i];
                        return ListTile(
                          selected: name == _selected,
                          title: Text(widget.label(name)),
                          onTap: () => setState(() => _selected = name),
                          trailing: _selected == name
                              ? const Icon(Icons.check)
                              : null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.onChooseFile != null)
          TextButton(
            onPressed: widget.onChooseFile,
            child: const Text('使用同一字体文件'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: widget.families.contains(_selected)
              ? () => Navigator.pop(context, _selected)
              : null,
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// Changes only the family; adjustments to weight or italic use their own controls.
void applyWindowsFamily(Map<String, dynamic> style, String id) {
  style['font'] = id;
}
