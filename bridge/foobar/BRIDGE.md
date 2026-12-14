# 把 foobar2000 的歌曲发送给 MusicCardX

这是 Windows 版可选组件：已有 JS 面板宿主 + 本项目的 JS + 独立 C++ 小程序。foobar2000 本体不会直接运行此 JS。桥不是常驻服务，不需要管理员，不监听网络，也不读取或写入 MCX 配置。

## 安装

1. 先把 MusicCardX APP 和对应的 Flutter DLL 解压到同一目录并打开。在工作台→设置确认“接收 foobar2000”已开。
2. 将 Bridge ZIP 解压到你控制的本机目录，保留 MusicCardXBridge.exe 和同目录运行库。不要放在公共可写目录或网络共享。
3. 32 位 foobar2000 使用 [Spider Monkey Panel 1.6.1](https://github.com/TheQwertiest/foo_spider_monkey_panel/releases/tag/v1.6.1)。64 位 foobar2000 可试作者提供的 [JSplitter v4.4.6](https://github.com/dima-lur/jsplitter/releases/tag/v4.4.6) x64 版，本脚本使用其公开的 SMP 兼容 API；真实播放器两种架构的安装与播放未在 CI 中验证。
4. 安装与播放器位数相同的组件，启用一个 JS 面板。Default UI 在布局编辑模式下添加 UI Element，Columns UI 在布局里添加组件。把 MusicCardX-Foobar-Panel.js 加载进面板。Bridge ZIP 不包含第三方面板组件。
5. 右键面板，选择“配置 MusicCardXBridge.exe…”，填写刚才解压的 EXE 的完整本机路径。选中一首歌，点击“发送到 MusicCardX”。在 MCX 看到请求后，点“是”才应用。没打开 MCX 时可随后打开接收。若面板宿主禁用 COM/ActiveX，这个需要调用本机桥的脚本不能发送；不要为其他不受信任的脚本放宽宿主的安全配置。

## 发送内容

- 依次取当前播放列表的第一首已选曲目、焦点曲目、正在播放曲目；不自动跟随切歌。
- 发送标题、艺术家、专辑艺术家、专辑、日期、碟片号及总数、音轨号及总数。多值以斜杠连接。歌词只读取曲目已有的同步、未同步、普通歌词标签，不调用外部歌词插件。
- 封面取播放器给的正面封面，必要时把长边缩到 2048px，再作为 PNG 发送。未知字段不会传送；未提供的值不清空已有内容；MCX 禁用字段仍然被忽略。
- 不发送媒体文件名或路径。元数据上限 256 KiB、PNG 上限 20 MiB、边长不超过 2048px，单个歌曲字段至多 4096 字符，歌词至多 24576 字符。积压太多会给错误反馈；成功投递后删除草稿。超过一天的未读包会在新发送时清理。

## 改代码从哪里开始

- **MusicCardX-Foobar-Panel.js**：只在点击后收集数据。写入当前用户 LocalAppData 下 IQ Online Studio / MusicCardX / FoobarBridgeV1 / draft 目录。WScript.Shell.Run 直接调用用户选定的 EXE，不经 cmd.exe；参数是 --send 和请求 ID，不含任何歌曲资料。
- **bridge.cpp**：检查 32 个小写十六进制字符的 ID、正常文件类型、大小、UTF-8 与 PNG 头；把资料组合成一个文件，写妥后在当前用户目录原子重命名进入 inbox；进程随即退出。它不打开插件输入指定的任意路径、不执行输入命令、不碰 MCX Config。依赖本机用户目录的权限，同一用户进程不是可信身份，因此 MCX 每次都询问。
- **lib/windows/foobar_inbox.dart**：MCX 约每 700ms 检查一次队列，原子认领单个请求，复查版本、字段、长度和封面尺寸；仅在明确同意后用 MCX 的数据模型和保存流程更新。receipts/<id>.txt 回传 applied、declined 或 rejected，面板显示结果。
- **V1 文件布局**：8 字节魔数 4D 43 58 46 42 31 00 00，再接两个 little-endian uint32（JSON、PNG 字节数），然后是 UTF-8 JSON 与可选 PNG。JSON 键为 v、request、source、event、fields、lyrics、cover；v=1，source=foobar2000，event=selection 或 playback。协议不兼容变动请升级版本和目录名，不扩张 V1 的权限。

官方参考：[foobar2000 SDK](https://www.foobar2000.org/?page=SDK)（本桥不链接 SDK）、[SMP utils](https://theqwertiest.github.io/foo_spider_monkey_panel/assets/generated_files/docs/html/utils.html)、[SMP GdiBitmap](https://theqwertiest.github.io/foo_spider_monkey_panel/assets/generated_files/docs/html/GdiBitmap.html)、[JSplitter API](https://dima-lur.github.io/jsplitter/index.html)。
