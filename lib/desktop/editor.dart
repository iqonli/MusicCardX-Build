part of '../main.dart';

String _desktopUiFamily(CardDocument doc) {
  final configured = doc.text('desktopUiFontName');
  return configured.isEmpty ? PlatformIO.systemUiFont : configured;
}

Future<void> _desktopTrace(String text) async {
  if (!PlatformIO.windows) return;
  try {
    await PlatformIO.desktop.invokeMethod<void>('startupTrace', {'text': text});
  } catch (_) {
    // Optional diagnostics must not make initialization fail.
  }
}

int get _desktopThreads => (Platform.numberOfProcessors ~/ 2).clamp(1, 4);
int get _desktopFairLimit => (Platform.numberOfProcessors ~/ 8).clamp(1, 4);

class _DesktopSession {
  final metrics = DesktopFrameMetrics();
  final renderStatus = ValueNotifier<int>(0);
  bool readySent = false, previewOpened = false, previewHidden = false;
  bool previewSending = false, previewPending = false, previewShow = false;
  int fairGeneration = 0, tab = 1;
  String root = '', renderer = 'Skia', element = styleLabels.keys.first;
  bool preferGpu = true;
  Future<void> fileQueue = Future.value();

  void dispose() {
    fairGeneration++;
    metrics.stop();
    renderStatus.dispose();
  }
}

extension _DesktopEditor on _EditorState {
  Future<bool> _handleDesktopCall(MethodCall call) async {
    switch (call.method) {
      case 'closing':
        _saveTimer?.cancel();
        commitInput();
        _saveTimer?.cancel();
        try {
          await _save();
        } finally {
          try {
            await _desktop.metrics.finish();
          } catch (_) {
            // A diagnostic write failure should never hold the window open.
          }
        }
        return true;
      case 'dropFiles':
        final paths = (call.arguments as List).whereType<String>().toList();
        _enqueueDesktopFileOperation(() => _importDesktopFiles(paths));
        return true;
      case 'previewClosed':
        _desktop.previewHidden = true;
        _desktop.previewShow = false;
        return true;
      case 'previewAction':
        if (call.arguments is String) {
          unawaited(_desktopAction(call.arguments as String));
        }
        return true;
      case 'fairSeed':
        if (call.arguments is String) {
          doc.data['seed'] = call.arguments;
          changed();
        }
        return true;
      case 'fairLoad':
        final a = mapv(call.arguments);
        if (a['workers'] is num && a['epoch'] is num) {
          unawaited(
            _loadDesktopFair(
              (a['workers'] as num).toInt(),
              (a['epoch'] as num).toInt(),
            ),
          );
        }
        return true;
      case 'fairClose':
        _desktop.fairGeneration++;
        return true;
      default:
        return false;
    }
  }

  Future<void> _loadDesktopPreferences() async {
    try {
      final renderer = await PlatformIO.desktop.invokeMethod<String>(
        'getRenderer',
      );
      final preferGpu = await PlatformIO.desktop.invokeMethod<bool>(
        'getGpuPreference',
      );
      final root = await platform.invokeMethod<String>('storageRoot');
      _updateDesktop(() {
        _desktop.renderer = renderer == 'Impeller' ? 'Impeller' : 'Skia';
        _desktop.preferGpu = preferGpu ?? true;
        _desktop.root = root ?? '';
      });
    } catch (e) {
      await _desktopTrace('native preference initialization failed: $e');
    }
  }

  Future<String> _ownDesktopCover(String path) async {
    final root = await platform.invokeMethod<String>('storageRoot');
    if (root == null) throw const FileSystemException('无法访问应用目录');
    final managed = PlatformIO.relativeTo(path, root);
    if (managed != null && managed.startsWith('covers/')) return path;
    final file = File(
      '$root/covers/current-${DateTime.now().microsecondsSinceEpoch}.image',
    );
    await file.parent.create(recursive: true);
    await File(path).copy(file.path);
    return file.path;
  }

  Future<void> _switchDesktopStorage(bool appData) => busy(() async {
    commitInput();
    _saveTimer?.cancel();
    final old = await platform.invokeMethod<String>('storageRoot');
    // Abort on write failure; the copy has to include the active document.
    await platform.invokeMethod<void>('saveState', {
      'json': jsonEncode(configurationSnapshot()),
    });
    final next = await PlatformIO.migrate(appData);
    if (!mounted) return;
    if (old != null && old != next) {
      PlatformIO.mapCoverPaths(doc.data, (path) {
        final relative = PlatformIO.relativeTo(path, old);
        return relative == null ? path : '$next/$relative';
      });
    }
    _updateDesktop(() => _desktop.root = next);
    await _save();
    message('配置目录已切换到 $next');
  });

  Future<String?> _desktopSavePath(String name, String extension) async {
    final paths = await PlatformIO.desktop.invokeListMethod<String>(
      'saveFile',
      {
        'name': name,
        'extensions': [extension],
      },
    );
    if (paths == null || paths.isEmpty || !mounted) return null;
    final requested = paths.first;
    if (requested.toLowerCase().endsWith('.$extension')) return requested;
    final path = '$requested.$extension';
    // The native dialog only confirmed the path it actually returned.
    if (await File(path).exists() && !await confirm('覆盖已有文件：$path？')) {
      return null;
    }
    return path;
  }

  Future<void> _desktopAction(String action) async {
    if (!mounted || _working) return;
    try {
      switch (action) {
        case 'Input':
          final value = await editText('Input', doc.text('seed'));
          if (value == null || !mounted) return;
          doc.data['seed'] = value.isEmpty ? newSeed() : value;
          changed();
        case 'Copy seed':
          await Clipboard.setData(ClipboardData(text: doc.text('seed')));
        case '刷新':
          doc.data['seed'] = newSeed();
          changed();
        case '复制':
          await export('copyImage');
        case '快速保存':
          await export('saveImage');
        case '保存':
          await export('saveAsImage');
      }
    } catch (error) {
      message('操作失败：$error');
    }
  }

  Future<void> _showDesktopPreview({bool show = true}) async {
    if (!mounted) return;
    if (show && (_pendingInput || renderedRevision != revision)) {
      FocusManager.instance.primaryFocus?.unfocus();
      commitInput();
      _timer?.cancel();
      if (!_rendering) {
        await _preview();
        if (!mounted) return;
      }
    }
    if (show) _desktop.previewHidden = false;
    if (rendered == null || _desktop.previewHidden) return;
    _desktop.previewPending = true;
    _desktop.previewShow |= show;
    if (_desktop.previewSending) return;
    _desktop.previewSending = true;
    try {
      while (mounted && _desktop.previewPending && !_desktop.previewHidden) {
        _desktop.previewPending = false;
        final shouldShow = _desktop.previewShow || !_desktop.previewOpened;
        _desktop.previewShow = false;
        final current = rendered!;
        final source = current.image.clone();
        try {
          final bytes = await _previewPixels(source);
          if (!mounted || _desktop.previewHidden) continue;
          await PlatformIO.desktop.invokeMethod<void>('preview', {
            'bytes': bytes.bytes,
            'width': bytes.width,
            'height': bytes.height,
            'seed': current.seed,
            'show': shouldShow,
            'title':
                'MusicCardX  ${source.width}×${source.height}  ${current.milliseconds}ms  ${doc.n('exportScale', 1)}x  seed ${current.seed}',
          });
          _desktop.previewOpened = true;
          if (!_desktop.readySent) {
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted) return;
            await PlatformIO.desktop.invokeMethod<void>('editorReady');
            _desktop.readySent = true;
          }
        } finally {
          source.dispose();
        }
      }
    } catch (e) {
      await _desktopTrace('native preview failed: $e');
      if (mounted) {
        error = '预览窗口更新失败：$e';
        _refreshRenderStatus();
      }
    } finally {
      _desktop.previewSending = false;
    }
  }

  Future<({Uint8List bytes, int width, int height})> _previewPixels(
    ui.Image source,
  ) async {
    const maxSide = 1600;
    final side = source.width >= source.height ? source.width : source.height;
    final image = side <= maxSide
        ? source.clone()
        : await _shrinkPreview(source, maxSide / side);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null) throw StateError('不能读取预览像素');
      return (
        bytes: bytes.buffer.asUint8List(),
        width: image.width,
        height: image.height,
      );
    } finally {
      image.dispose();
    }
  }

  Future<ui.Image> _shrinkPreview(ui.Image source, double scale) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(scale)
      ..drawImage(
        source,
        Offset.zero,
        Paint()..filterQuality = FilterQuality.high,
      );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(
        (source.width * scale).round().clamp(1, 1600),
        (source.height * scale).round().clamp(1, 1600),
      );
    } finally {
      picture.dispose();
    }
  }

  Future<void> _loadDesktopFair(int requested, int epoch) async {
    await _fontsReady.future;
    if (!mounted || _fontStartupFailed) return;
    final token = ++_desktop.fairGeneration;
    final snapshot = deepCopy(doc.data);
    final source = cover?.clone();
    final workers = requested.clamp(1, _desktopFairLimit);
    var next = 0;
    try {
      await Future.wait(
        List.generate(workers, (_) async {
          final localRenderer = CardRenderer(
            widget.chinese,
            FontRegistry(),
            nativeThreads: (_desktopThreads ~/ workers).clamp(1, 4),
          );
          try {
            while (mounted && token == _desktop.fairGeneration && next < 20) {
              final index = next++;
              final candidate = CardDocument(deepCopy(snapshot));
              candidate.data['seed'] = newSeed();
              final result = await localRenderer.render(
                candidate,
                cover: source,
                scaleOverride: .25,
              );
              try {
                if (!mounted || token != _desktop.fairGeneration) break;
                final bytes = await result.image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                );
                if (bytes == null ||
                    !mounted ||
                    token != _desktop.fairGeneration) {
                  break;
                }
                await PlatformIO.desktop.invokeMethod<void>('fairItem', {
                  'epoch': epoch,
                  'index': index,
                  'seed': result.seed,
                  'width': result.image.width,
                  'height': result.image.height,
                  'bytes': bytes.buffer.asUint8List(),
                });
              } finally {
                result.image.dispose();
              }
            }
          } finally {
            localRenderer.clearBackgroundCache();
          }
        }),
      );
    } catch (e) {
      if (token == _desktop.fairGeneration) message('博览会渲染失败：$e');
    } finally {
      source?.dispose();
    }
  }

  Future<Map<String, dynamic>> _readDesktopJsonFile(String path) async {
    final file = File(path);
    if (await file.length() > desktopJsonLimit) {
      throw const FormatException('配置文件过大');
    }
    return decodeDesktopJson(await file.readAsBytes());
  }

  bool _looksLikeConfiguration(Map<String, dynamic> raw) =>
      raw.containsKey('style') ||
      raw.containsKey('musicCardXSchemaVersion') ||
      raw.containsKey('backgroundStyle');

  Future<void> _importDesktopConfiguration(
    Map<String, dynamic> raw, {
    String? sourceDirectory,
  }) async {
    final prepared = prepareDesktopConfiguration(
      raw,
      doc.data,
      sourceDirectory: sourceDirectory,
    );
    final next = CardDocument.fromJson(prepared);
    final importedCover = next.text('coverPath');
    if (importedCover.isNotEmpty && importedCover != doc.text('coverPath')) {
      final owned = await _ownDesktopCover(importedCover);
      PlatformIO.mapCoverPaths(
        next.data,
        (path) => path == importedCover ? owned : path,
      );
    }
    if (!mounted) return;
    doc = next;
    await applyConfigurationPreferences(raw);
    if (!mounted) return;
    await _resolveDesktopFonts();
    if (!mounted) return;
    changed();
    _timer?.cancel();
    await _loadCover();
    await _save();
    message('配置已导入');
  }

  void _enqueueDesktopFileOperation(Future<void> Function() operation) {
    _desktop.fileQueue = _desktop.fileQueue.then((_) async {
      if (!mounted || _working) return;
      try {
        await operation();
      } catch (e) {
        message('导入失败：$e');
      }
    });
  }

  Future<void> _importDesktopFiles(List<String> paths) async {
    for (final path in paths) {
      if (!mounted) break;
      try {
        final ext = path.split('.').last.toLowerCase();
        if (const {'png', 'jpg', 'jpeg', 'bmp', 'webp', 'gif'}.contains(ext)) {
          await applyIncoming({'kind': 'image', 'path': path});
        } else if (audioExtensions.contains(ext)) {
          await applyIncoming({'kind': 'audio', 'path': path});
        } else if (ext == 'json') {
          final raw = await _readDesktopJsonFile(path);
          if (!mounted) break;
          if (_looksLikeConfiguration(raw)) {
            if (await confirm('导入配置：$path？')) {
              await _importDesktopConfiguration(
                raw,
                sourceDirectory: File(path).parent.path,
              );
            }
          } else {
            await applyIncoming({'jsonFile': true, 'text': jsonEncode(raw)});
          }
        } else {
          message('不支持的文件：$path');
        }
      } catch (e) {
        message('导入失败 $path：$e');
      }
    }
  }

  void _pasteDesktop() {
    _enqueueDesktopFileOperation(() async {
      final value = await PlatformIO.desktop.invokeMapMethod<String, dynamic>(
        'readClipboard',
      );
      if (!mounted || value == null) return;
      if (value['files'] case List files) {
        await _importDesktopFiles(files.whereType<String>().toList());
      } else if (value['bytes'] case Uint8List bytes) {
        final root = await platform.invokeMethod<String>('storageRoot');
        final cache = File(
          '$root/cache/clipboard-${DateTime.now().microsecondsSinceEpoch}.image',
        );
        await cache.parent.create(recursive: true);
        try {
          await cache.writeAsBytes(bytes, flush: true);
          if (mounted) {
            await applyIncoming({'kind': 'image', 'path': cache.path});
          }
        } finally {
          if (await cache.exists()) await cache.delete();
        }
      } else if (value['text'] case String text) {
        if (text.length > desktopJsonLimit) {
          throw const FormatException('剪贴板内容过大');
        }
        Map<String, dynamic>? raw;
        try {
          raw = decodeDesktopJson(Uint8List.fromList(utf8.encode(text)));
        } on FormatException {
          // Ordinary song-share text is handled by the shared song flow.
        }
        if (raw != null && _looksLikeConfiguration(raw)) {
          if (await confirm('导入剪贴板中的配置？')) {
            await _importDesktopConfiguration(raw);
          }
        } else if (mounted) {
          await applyIncoming({'text': text});
        }
      }
    });
  }

  Future<Map<String, dynamic>?> _chooseDesktopFont(
    Map<String, dynamic> style,
  ) => PlatformIO.desktop.invokeMapMethod<String, dynamic>('chooseFont', {
    'family': style['font'] ?? '',
    'weight':
        (style['weight'] as num?)?.round() ??
        (style['bold'] == true ? 700 : 400),
    'italic': style['italic'] == true,
  });

  Future<bool> _pickDesktopFont(Map<String, dynamic> style) async {
    try {
      final font = await _chooseDesktopFont(style);
      if (font == null || !mounted) return false;
      style.addAll(font);
      style['bold'] = false;
      changed();
      return true;
    } catch (e) {
      message('无法选择系统字体：$e');
      return false;
    }
  }

  Future<void> _pickDesktopUiFont() async {
    try {
      final font = await _chooseDesktopFont({'font': _desktopUiFamily(doc)});
      if (font?['font'] is! String || !mounted) return;
      doc.data['desktopUiFontName'] = font!['font'];
      await _loadUiFont();
      changed();
      themeChanges.value++;
    } catch (e) {
      message('无法选择界面字体：$e');
    }
  }

  Future<void> _resolveDesktopFonts() async {
    final repo = FontRepository.instance;
    await repo.init();
    final styles = <Map<String, dynamic>>[
      ...doc.styles.values.cast<Map<String, dynamic>>(),
      doc.lyrics,
    ];
    final missing = <String>{};
    for (final id in styles.map((s) => s['font']).whereType<String>().toSet()) {
      if (id.isNotEmpty &&
          repo.lookup(id) == null &&
          await PlatformIO.desktop.invokeMethod<bool>('fontExists', {
                'family': id,
              }) !=
              true) {
        missing.add(id);
      }
    }
    if (missing.isEmpty ||
        !mounted ||
        !await confirm('配置内有缺失字体，是否选择替代字体？') ||
        !mounted) {
      return;
    }
    final names = <String, String>{};
    final accepted = await showCardDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('缺失字体'),
          content: SizedBox(
            width: 480,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final name in missing)
                  ListTile(
                    title: Text(name),
                    subtitle: Text(names[name] ?? '点击选择替代字体'),
                    onTap: () async {
                      try {
                        final selected = await _chooseDesktopFont({
                          'font': name,
                        });
                        if (selected?['font'] case String id when ctx.mounted) {
                          update(() => names[name] = id);
                        }
                      } catch (e) {
                        message('无法选择系统字体：$e');
                      }
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('保留原值'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('应用已选替代'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted) return;
    for (final style in styles) {
      final replacement = names[style['font']];
      if (replacement != null) style['font'] = replacement;
    }
    changed();
  }

  List<Widget> _desktopSettings() => [
    normalSection('存储位置', [
      ListTile(
        title: const Text('配置目录'),
        subtitle: SelectableText(_desktop.root),
      ),
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            onPressed: () => _switchDesktopStorage(false),
            child: const Text('程序目录 Config'),
          ),
          TextButton(
            onPressed: () => _switchDesktopStorage(true),
            child: const Text('LocalAppData'),
          ),
        ],
      ),
    ]),
    normalSection('GPU', [
      ListTile(
        title: const Text('界面渲染器'),
        subtitle: const Text('重启生效；Skia 为默认，Impeller 仅供实验'),
        trailing: DropdownButton<String>(
          value: _desktop.renderer,
          items: const [
            DropdownMenuItem(value: 'Skia', child: Text('Skia')),
            DropdownMenuItem(value: 'Impeller', child: Text('Impeller（实验）')),
          ],
          onChanged: (value) async {
            if (value == null) return;
            try {
              await PlatformIO.desktop.invokeMethod<void>('setRenderer', {
                'renderer': value,
              });
              _updateDesktop(() => _desktop.renderer = value);
            } catch (e) {
              message('无法保存渲染器设置：$e');
            }
          },
        ),
      ),
      SwitchListTile(
        title: const Text('优先高性能 GPU'),
        subtitle: const Text('重启生效；卡片背景算法仍使用 CPU'),
        value: _desktop.preferGpu,
        onChanged: (enabled) async {
          try {
            await PlatformIO.desktop.invokeMethod<void>('gpuPreference', {
              'enabled': enabled,
            });
            _updateDesktop(() => _desktop.preferGpu = enabled);
          } catch (e) {
            message('无法保存 GPU 设置：$e');
          }
        },
      ),
    ]),
  ];

  Widget _desktopWorkbench() {
    final content = <Widget>[
      if (_desktop.tab == 0)
        inputPage()
      else ...[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            TextButton(onPressed: importConfig, child: const Text('导入配置')),
            TextButton(onPressed: saveConfig, child: const Text('导出配置')),
            TextButton(onPressed: library, child: const Text('选择配置')),
            TextButton(
              onPressed: _showDesktopPreview,
              child: const Text('预览窗口'),
            ),
            for (final label in ['复制', '快速保存', '保存'])
              TextButton(
                onPressed: () => _desktopAction(label),
                child: Text(label),
              ),
          ],
        ),
        ExpansionTile(title: const Text('程序与输出设置'), children: [settingsPage()]),
        backgroundPanel(),
        colorPanel(),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ValueListenableBuilder<int>(
              valueListenable: _desktop.renderStatus,
              builder: (context, _, _) {
                final card = rendered;
                return Text(
                  card == null
                      ? (_rendering ? '正在渲染' : '未生成预览')
                      : '${card.image.width}×${card.image.height}  ${_rendering ? '正在渲染' : '${card.milliseconds}ms'}',
                );
              },
            ),
            TextButton(
              onPressed: () => _desktopAction('Input'),
              child: Text('种子 ${doc.text('seed')}'),
            ),
            TextButton(
              onPressed: () => _desktopAction('Copy seed'),
              child: const Text('复制种子'),
            ),
            TextButton(
              onPressed: () => _desktopAction('刷新'),
              child: const Text('刷新种子'),
            ),
            if (seededBackgrounds.contains(doc.text('backgroundStyle')))
              TextButton(onPressed: seedFair, child: const Text('博览会')),
          ],
        ),
        ExpansionTile(
          title: const Text('文字样式表格'),
          initiallyExpanded: true,
          children: [RepaintBoundary(child: textTable())],
        ),
        ExpansionTile(
          title: const Text('项目属性'),
          children: [
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final element in styleLabels.entries)
                  ChoiceChip(
                    label: Text(element.value),
                    selected: _desktop.element == element.key,
                    onSelected: (_) =>
                        _updateDesktop(() => _desktop.element = element.key),
                  ),
              ],
            ),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: styleControls(doc.styles[_desktop.element]),
            ),
          ],
        ),
        lyricsPanel(),
        if (doc.lyrics['enabled'] == true) dividerPanel(),
      ],
      ValueListenableBuilder<int>(
        valueListenable: _desktop.renderStatus,
        builder: (context, _, _) => error == null
            ? const SizedBox.shrink()
            : Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
      ),
    ];
    final family = uiFamily ?? PlatformIO.systemUiFont;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: family),
        listTileTheme: theme.listTileTheme.copyWith(
          titleTextStyle: theme.listTileTheme.titleTextStyle?.copyWith(
            fontFamily: family,
          ),
          subtitleTextStyle: theme.listTileTheme.subtitleTextStyle?.copyWith(
            fontFamily: family,
          ),
        ),
      ),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
              unawaited(_desktopAction('快速保存')),
          const SingleActivator(
            LogicalKeyboardKey.keyS,
            control: true,
            shift: true,
          ): () =>
              unawaited(_desktopAction('保存')),
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            const paste = SingleActivator(
              LogicalKeyboardKey.keyV,
              control: true,
            );
            if (!paste.accepts(event, HardwareKeyboard.instance)) {
              return KeyEventResult.ignored;
            }
            final focus = FocusManager.instance.primaryFocus?.context;
            if (focus?.widget is EditableText ||
                focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
              return KeyEventResult.ignored;
            }
            _pasteDesktop();
            return KeyEventResult.handled;
          },
          child: Scaffold(
            appBar: AppBar(title: const Text('MusicCardX')),
            body: Stack(
              children: [
                Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _desktop.tab,
                      onDestinationSelected: (index) {
                        FocusManager.instance.primaryFocus?.unfocus();
                        commitInput();
                        _updateDesktop(() => _desktop.tab = index);
                      },
                      labelType: NavigationRailLabelType.all,
                      destinations: const [
                        NavigationRailDestination(
                          icon: Icon(Icons.edit_note),
                          label: Text('输入'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.tune),
                          label: Text('工作台'),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: DesktopSmoothScroll(
                        key: PageStorageKey('desktop-${_desktop.tab}'),
                        padding: const EdgeInsets.all(12),
                        children: content,
                      ),
                    ),
                  ],
                ),
                if (_working)
                  Positioned.fill(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _desktop.renderStatus,
                      builder: (context, _, _) => ColoredBox(
                        color: Colors.black38,
                        child: Center(
                          child: Card(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: SizedBox(
                                width: 280,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(_workLabel),
                                    const SizedBox(height: 12),
                                    LinearProgressIndicator(
                                      value: _workProgress,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
