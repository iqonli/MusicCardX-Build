part of '../main.dart';

extension _WindowsEditor on _EditorState {
  Widget windowsWorkbench() {
    final selected = tab == 0 ? '输入' : '工作台';
    final sections = tab == 0
        ? pageChildren(fieldsPage())
        : [
            WindowsOutputBar(
              state: _desktopStatus,
              onPreview: windowsShowPreview,
              onSeed: windowsInputSeed,
              onCopySeed: windowsCopySeed,
              onRefresh: windowsRefreshSeed,
              onFair: windowsSeedFair,
              onExport: export,
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton(
                  onPressed: importConfig,
                  child: const Text('导入配置'),
                ),
                OutlinedButton(
                  onPressed: saveConfig,
                  child: const Text('导出配置'),
                ),
                OutlinedButton(onPressed: library, child: const Text('配置库')),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: const Text('设置')),
                        body: ListView(children: [settingsPage()]),
                      ),
                    ),
                  ),
                  child: const Text('设置'),
                ),
              ],
            ),
            backgroundPanel(),
            colorPanel(),
            textTable(),
            lyricsPanel(),
            if (doc.lyrics['enabled'] == true) dividerPanel(),
          ];
    return Scaffold(
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyP, control: true): () =>
              unawaited(windowsShowPreview()),
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
              unawaited(export('saveImage')),
          const SingleActivator(
            LogicalKeyboardKey.keyS,
            control: true,
            shift: true,
          ): () =>
              unawaited(export('saveAsImage')),
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent ||
                !HardwareKeyboard.instance.isControlPressed ||
                event.logicalKey != LogicalKeyboardKey.keyV) {
              return KeyEventResult.ignored;
            }
            final focus = FocusManager.instance.primaryFocus?.context;
            if (focus?.findAncestorWidgetOfExactType<EditableText>() != null ||
                focus?.widget is EditableText) {
              return KeyEventResult.ignored;
            }
            unawaited(windowsPaste());
            return KeyEventResult.handled;
          },
          child: Row(
            children: [
              SizedBox(
                width: 92,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 20),
                    const Text('MusicCardX', textAlign: TextAlign.center),
                    const SizedBox(height: 15),
                    for (final (index, label, icon) in [
                      (0, '输入', Icons.edit_note),
                      (1, '工作台', Icons.dashboard_customize_outlined),
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 3,
                        ),
                        child: TextButton.icon(
                          onPressed: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            commitInput();
                            _windowsRefresh(() => tab = index);
                          },
                          icon: Icon(icon, size: 15),
                          label: Text(label),
                          style: TextButton.styleFrom(
                            backgroundColor: tab == index
                                ? controlColor(context)
                                : Colors.transparent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 9, 16, 5),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              selected,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          if (tab == 0)
                            OutlinedButton(
                              onPressed: windowsShowPreview,
                              child: const Text('预览'),
                            ),
                          if (tab == 0)
                            IconButton(
                              tooltip: '从剪贴板导入',
                              onPressed: windowsPaste,
                              icon: const Icon(Icons.paste),
                            ),
                        ],
                      ),
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          error!,
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                    if (_working)
                      LinearProgressIndicator(
                        value: _workProgress,
                        semanticsLabel: _workLabel,
                      ),
                    Expanded(
                      child: WindowsWheelScroll(
                        key: ValueKey('windows-section-$tab'),
                        storageKey: 'windows-page-$tab',
                        children: sections,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void windowsStatus({String? status}) {
    final result = rendered;
    final size = result?.fullSize ?? result?.size;
    final value = WindowsOutputState(
      seed: doc.text('seed'),
      size: size == null ? '' : '${size.width.round()}×${size.height.round()}',
      millis: result?.milliseconds,
      scale: doc.n('exportScale', 1),
      seeded: seededBackgrounds.contains(doc.text('backgroundStyle')),
      status: status,
    );
    _desktopStatus.value = value;
    if (_desktopPreview) {
      unawaited(
        windows
            .invokeMethod<void>('previewStatus', {
              'size': value.size,
              'ms': value.millis,
              'seed': value.seed,
              'scale': value.scale,
              'status': status,
            })
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> windowsShowPreview() async {
    FocusManager.instance.primaryFocus?.unfocus();
    commitInput();
    try {
      await windows.invokeMethod<void>('showPreview');
      _desktopPreview = true;
      windowsStatus(status: _rendering ? '正在渲染' : null);
      final image = rendered?.image;
      if (image != null) await windowsFrame(image, revision);
    } catch (e) {
      message('预览窗口无法打开：$e');
    }
  }

  Future<void> windowsFrame(ui.Image image, int token) async {
    if (!_desktopPreview || !mounted) return;
    final live = image.clone();
    try {
      final pixels = await live.toByteData();
      if (!mounted || !_desktopPreview || token != revision || pixels == null) {
        return;
      }
      await windows.invokeMethod<void>('previewFrame', {
        'width': live.width,
        'height': live.height,
        'rgba': pixels.buffer.asUint8List(
          pixels.offsetInBytes,
          pixels.lengthInBytes,
        ),
      });
    } catch (e) {
      if (mounted) message('预览画面更新失败：$e');
    } finally {
      live.dispose();
    }
  }

  Future<void> windowsInputSeed() async {
    final value = await editText('Input', doc.text('seed'));
    if (value == null || !mounted) return;
    doc.data['seed'] = value.isEmpty ? newSeed() : value;
    changed();
  }

  void windowsCopySeed() {
    unawaited(Clipboard.setData(ClipboardData(text: doc.text('seed'))));
    message('种子已复制');
  }

  void windowsRefreshSeed() {
    doc.data['seed'] = newSeed();
    changed();
  }

  Future<void> windowsSeedFair() async {
    FocusManager.instance.primaryFocus?.unfocus();
    commitInput();
    try {
      await windows.invokeMethod<void>('showFair');
      if (!_desktopFair) {
        _desktopFair = true;
        await windowsMoreSeeds();
      }
    } catch (e) {
      message('种子博览会无法打开：$e');
    }
  }

  Future<void> windowsMoreSeeds() async {
    if (!_desktopFair || _desktopFairBusy || !mounted) return;
    _desktopFairBusy = true;
    final batch = _desktopFairGeneration;
    final snapshot = CardDocument(deepCopy(doc.data));
    final snapshotCover = cover?.clone();
    final requested = await windows.invokeMethod<int>('fairWorkerCount') ?? 1;
    final work = requested.clamp(1, 2);
    final renderers = List.generate(
      work,
      (_) => CardRenderer(widget.chinese, fonts, gallery: true),
    );
    Future<RenderedCard> generate(String seed, int worker) {
      final job = CardDocument(deepCopy(snapshot.data));
      job.data['seed'] = seed;
      return renderers[worker].render(
        job,
        cover: snapshotCover,
        previewSide: 360,
      );
    }

    try {
      for (
        var i = 0;
        i < 20 && mounted && _desktopFair && batch == _desktopFairGeneration;
        i += work
      ) {
        final frames = <RenderedCard>[];
        try {
          await Future.wait([
            for (var thread = 0; thread < work && i + thread < 20; thread++)
              generate(newSeed(), thread).then((frame) => frames.add(frame)),
          ]);
          for (final frame in frames) {
            if (!_desktopFair || !mounted || batch != _desktopFairGeneration) {
              return;
            }
            final data = await frame.image.toByteData();
            if (!_desktopFair ||
                !mounted ||
                data == null ||
                batch != _desktopFairGeneration) {
              return;
            }
            await windows.invokeMethod<void>('fairThumbnail', {
              'width': frame.image.width,
              'height': frame.image.height,
              'seed': frame.seed,
              'rgba': data.buffer.asUint8List(
                data.offsetInBytes,
                data.lengthInBytes,
              ),
            });
          }
        } finally {
          for (final frame in frames) {
            frame.image.dispose();
          }
        }
      }
    } catch (e) {
      message('种子预览失败：$e');
    } finally {
      for (final renderer in renderers) {
        renderer.clearBackgroundCache();
      }
      snapshotCover?.dispose();
      _desktopFairBusy = false;
      if (_desktopFair && mounted && batch != _desktopFairGeneration) {
        unawaited(windowsMoreSeeds());
      }
    }
  }

  Future<void> windowsEvent(MethodCall call) async {
    switch (call.method) {
      case 'previewClosed':
        _desktopPreview = false;
      case 'fairClosed':
        _desktopFair = false;
        _desktopFairGeneration++;
      case 'fairMore':
        await windowsMoreSeeds();
      case 'fairSelect':
        doc.data['seed'] = call.arguments as String;
        changed();
      case 'seedInput':
        await windowsInputSeed();
      case 'seedCopy':
        windowsCopySeed();
      case 'seedRefresh':
        windowsRefreshSeed();
      case 'exportCopy':
        await export('copyImage');
      case 'exportQuick':
        await export('saveImage');
      case 'exportAs':
        await export('saveAsImage');
      case 'drop':
        await windowsImportPaths(List<String>.from(call.arguments as List));
      case 'closeRequest':
        _saveTimer?.cancel();
        await _save();
        await windows.invokeMethod<void>('closeApproved');
    }
  }

  Future<String> windowsKeepCover(String path) async {
    final dir = Directory('${windowsStore.root.path}/covers');
    await dir.create(recursive: true);
    final selected = File(path);
    if (await selected.length() > 128 * 1024 * 1024) {
      throw const FormatException('封面超过128MiB');
    }
    final bytes = await selected.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      (await codec.getNextFrame()).image.dispose();
    } finally {
      codec.dispose();
    }
    final next = File(
      '${dir.path}/picked-${DateTime.now().microsecondsSinceEpoch}.image',
    );
    await next.writeAsBytes(bytes, flush: true);
    return next.path;
  }

  Future<void> windowsImportPaths(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    const images = {'png', 'jpg', 'jpeg', 'bmp', 'webp', 'gif', 'ico'};
    String ext(String path) => path.split('.').last.toLowerCase();
    final supported = paths
        .where(
          (p) =>
              images.contains(ext(p)) ||
              audioExtensions.contains(ext(p)) ||
              ext(p) == 'json',
        )
        .toList();
    if (supported.isEmpty) {
      message('没有支持的图片、音频或JSON文件');
      return;
    }
    String? chosen = supported.first;
    if (paths.length > 1) {
      chosen = await showDialog<String>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text('选择一个文件导入（共 ${paths.length} 项）'),
          children: [
            for (final p in supported)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, p),
                child: Text(p),
              ),
          ],
        ),
      );
    }
    if (chosen == null || !mounted) return;
    final selected = chosen;
    if (images.contains(ext(selected))) {
      await applyIncoming({'kind': 'image', 'path': selected});
    } else if (audioExtensions.contains(ext(selected))) {
      await applyIncoming({'kind': 'audio', 'path': selected});
    } else {
      final raw = await _readConfiguration(selected);
      if (!mounted) return;
      final looksLikePreset =
          raw.containsKey('style') ||
          raw.containsKey('backgroundStyle') ||
          raw.containsKey('exportScale');
      if (looksLikePreset) {
        if (await confirm('导入此卡片配置？')) {
          await busy(() => _applyImportedConfiguration(raw));
        }
      } else {
        await applyIncoming({
          'kind': 'text',
          'text': jsonEncode(raw),
          'jsonFile': true,
        });
      }
    }
  }

  Future<void> windowsPaste() async {
    try {
      final value = await windows.invokeMapMethod<String, dynamic>('pasteData');
      if (!mounted || value == null) return;
      if (value['paths'] is List) {
        await windowsImportPaths(List<String>.from(value['paths'] as List));
      } else if (value['png'] case final Uint8List bytes) {
        final stash = await Directory.systemTemp.createTemp('mcx-clipboard-');
        final file = await File('${stash.path}/clipboard.png')
            .writeAsBytes(bytes);
        try {
          await windowsImportPaths([file.path]);
        } finally {
          await stash.delete(recursive: true);
        }
      } else if (value['text'] case final String text
          when text.trim().isNotEmpty) {
        await applyIncoming({'kind': 'text', 'text': text});
      }
    } catch (e) {
      message('粘贴失败：$e');
    }
  }

  Future<void> windowsChooseStorage() async {
    final store = windowsStore;
    final next = await showDialog<WindowsStorageMode>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('配置存储位置'),
        children: [
          for (final option in WindowsStorageMode.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, option),
              child: Text(
                option == WindowsStorageMode.portable
                    ? '程序目录（Config）'
                    : '系统 AppData',
              ),
            ),
        ],
      ),
    );
    if (next == null || next == store.mode || !mounted) return;
    if (!await confirm('迁移配置、配置库和已保存的封面？旧目录会保留。')) return;
    await busy(() async {
      await store.switchTo(next, jsonEncode(configurationSnapshot()));
      final newState = await store.loadState();
      if (newState != null && mounted) {
        doc = CardDocument.fromJson(mapv(jsonDecode(newState)));
        changed();
        await _loadCover();
      }
      message('正在使用 ${store.root.path}');
    });
  }

  Future<bool> windowsPickFont(Map<String, dynamic> target) async {
    final fonts = WindowsFonts.instance;
    final prior = '${target['font'] ?? ''}';
    final selected = await fonts.pick(
      prior,
      (target['weight'] as num?)?.toInt() ?? 500,
      target['italic'] == true,
    );
    if (selected == null || !mounted) return false;
    final rows = await fonts.faces(selected.family);
    final row = rows.isEmpty
        ? null
        : matchFont(rows, selected.weight, selected.italic);
    void apply(Map<String, dynamic> s) {
      final variable =
          row != null && fontAxes(row).any((a) => a['tag'] == 'wght');
      applySelectedFont(s, selected.family, row);
      if (!variable) s['weight'] = selected.weight;
      s['italic'] = selected.italic;
    }

    apply(target);
    if (prior.isNotEmpty && fonts.find(prior) == null) {
      for (final style in [...doc.styles.values, doc.lyrics]) {
        if (style['font'] == prior && !identical(target, style)) apply(style);
      }
    }
    changed();
    return true;
  }

  Future<void> windowsResolveMissing(CardDocument next) async {
    final fonts = WindowsFonts.instance;
    await fonts.init();
    final styles = [...next.styles.values, next.lyrics];
    final missing = {
      for (final s in styles)
        if (s['font'] is String &&
            s['font'] != '' &&
            fonts.find(s['font'] as String) == null)
          s['font'] as String,
    };
    if (missing.isEmpty || !mounted || !await confirm('配置内有缺失字体，开始查找？')) return;
    if (!mounted) return;
    final replacements =
        await showDialog<
          Map<String, ({String family, int weight, bool italic})>
        >(
          context: context,
          builder: (c) {
            final values =
                <String, ({String family, int weight, bool italic})>{};
            return StatefulBuilder(
              builder: (c, update) => AlertDialog(
                title: const Text('替换配置内的缺失字体'),
                content: SizedBox(
                  width: 500,
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final id in missing)
                        ListTile(
                          title: Text(id),
                          subtitle: Text(values[id]?.family ?? '保留原名，使用系统回退'),
                          onTap: () async {
                            final value = await fonts.pick(id, 400, false);
                            if (value != null && c.mounted) {
                              update(() => values[id] = value);
                            }
                          },
                        ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('取消'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(c, values),
                    child: const Text('确定'),
                  ),
                ],
              ),
            );
          },
        );
    if (replacements == null) return;
    for (final s in styles) {
      final v = replacements[s['font']];
      if (v == null) continue;
      final rows = await fonts.faces(v.family);
      applySelectedFont(
        s,
        v.family,
        rows.isEmpty ? null : matchFont(rows, v.weight, v.italic),
      );
      if (rows.isEmpty) s['weight'] = v.weight;
      s['italic'] = v.italic;
    }
  }
}
