# MusicCardX Windows x64（win2）
基线：正式 Android v1.5.3、提交 5a9658c258d037858931630c8de065528828db50。独立实现 Windows 工作台和 Win32 宿主；未复用之前的 Windows 移植源码。背景、配置、标签、搜索、表达式和文字排版还是同一套正式源码。

## 运行
把 APP 和 Flutter DLL 两个 ZIP 解压到同一目录，保持 DLL 和 EXE 同级。已安装的 DLL 只有在 SHA-256 与 APP 内 required-flutter-runtime.json 一致时才可复用。无需安装器。Windows 不查询 Android 的更新地址；可在“关于”打开项目主页。Config 与系统 AppData 可在工作台顶部设置里切换；迁移放入校验过的副本，覆盖前的目标内容留在 migration-backup 目录，源目录不删除。支持长路径还取决于 Windows 的系统策略。Bridge 仅包含内部数据边界，无监听、传输协议或自动覆盖。

## 验证边界
- GitHub Actions 的共享测试覆盖 Android 共用功能，新增 Windows 轻量预览、配置迁移失败回退、Unicode 命名、平滑滚轮和桥接入口测试；不等于真实 Windows 桌面测试。
- Windows Runner 上验证 MSVC 发行版、分包实际解压、任意工作目录启动、独立非置顶预览、预览滚轮消息、PNG 导出尺寸、图片剪贴板、刷新种子持久化和关闭。输出见 Verification artifact；其中启动和操作耗时仅代表该次 Runner，滚轮消息应答也不等于动画流畅度。渲染队列给界面预留 CPU，前台出图优先于等待中的博览会缩略图。
- 真机还需复测：在 Win10/11 的 100/125/150% DPI（含跨屏）对比 UI 字体清晰度；滚轮连滑/反向/编辑时应顺滑且到位即停；在输入改中文大段歌词、连续改字号/字重/对齐、反复换背景时拖动和缩放主窗口；导入缺字和老参数配置、切换字重与四档对齐、用高输出倍率比较预览和导出；打开系统另存为、分别测试 PNG/JPG、系统选择图片/音频/配置、拖放和粘贴图片及 JSON；博览会窗口位置、尺寸记忆、每行 1–10 与 1/2 个并行任务；使用同一 Windows 机器比较 Skia 和实验 Impeller。不要把以上尚未实测项说成已解决。
