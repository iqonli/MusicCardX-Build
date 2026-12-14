# MusicCardX 1.5.3 Windows x64

Windows 工作分支是 MusicCardX-Build 的 **1.5.3win**。卡片核心对齐 [MusicCardX 1.5.3 正式源码](https://github.com/iqonli/MusicCardX/tree/5a9658c258d037858931630c8de065528828db50)，版本号为 1.5.3+39；从 [1.5.1win](https://github.com/iqonli/MusicCardX-Build/tree/5a6459f9e22dd61d3dfc0542672e2a18d5caca46) 沿用 Windows 宿主协议与使用习惯。本说明不把 Linux 上的交叉编译或模拟测试当作 Windows 实机验证。

## 构建与分装

- 使用 Windows 2022、MSVC x64、Windows SDK、Flutter 3.47.9 / Dart 3.13.7；依赖锁定在 pub.dev。
- [Windows Actions](../.github/workflows/build-windows.yml) 在 1.5.3win 推送时运行。也支持该 ref 的手动运行；首次创建分支时，GitHub 默认分支未包含该工作流的话，手动入口可能还不可见。
- 产物分为 APP、Flutter DLL、源码、验证日志，不自动创建 Release。首次将 APP 与 Flutter DLL 内层 ZIP 解压到同一目录，确保 flutter_windows.dll、MusicCardX.exe 和 data 目录同级。以后只有 DLL SHA‑256 与 APP 的 required-flutter-runtime.json 匹配才能复用。
- 默认 Skia 为发布门禁。Impeller 仅做单独诊断，不改变发布门禁或默认设置。

## 软件如何分层

- lib/main.dart、lib/model.dart、lib/config_normalization.dart、lib/renderer.dart 和有关业务模块以正式 1.5.3 为基准，同一份 CardDocument、UI 控件和渲染器负责文字、歌词、九种背景、OpenCC、封面形状、配色和 PNG/JPG 输出。
- lib/desktop/editor.dart 接入桌面操作、设置、工作台布局和独立窗口；lib/desktop/platform_io.dart 管理文件、位置和状态；lib/desktop/config_import.dart 只处理桌面文件编码与设备路径，不另造一套参数。
- windows/runner/ 使用 Win32/COM/WIC/DirectWrite。预览和种子博览会仍为独立窗口；博览会保留首开方式、网格列数/并发设置和批次协议。标题、工具条、移动/缩放、关闭后重新打开仍走原入口。
- lib/desktop/music_input.dart 保留预留 bridge 数据对象，包括来源、事件、歌曲字段、歌词、封面引用和接收时间；不新增 IPC、播放器监听或自动覆盖。
- 卡片字体与界面字体相互独立。Windows 用系统选字对话框和系统字体预览；可识别 Windows 名称以及已安装同一字体文件的 Android 哈希 ID。不能识别的字体保留原值并支持用户明确替换。不会自动安装字体，亦不会删改系统字体。Android SAF、Activity 快捷调用和 APK 更新入口不当作 Windows 功能使用。

## 使用与迁移

1. 工作台包含配置、独立预览、快速保存/另存为、背景配色、文字表格、项目属性和歌词。拖入多文件逐个处理；支持图片、音频和 JSON。Ctrl+V 在非文本编辑状态读取系统剪贴板，输入框仍走 Flutter 文本编辑粘贴；Ctrl+S 快速保存，Ctrl+Shift+S 另存为。
2. 程序启动后创建独立预览。关闭只隐藏，需从工作台重新打开；隐藏后停止传图。预览最多传输长边 1600 像素 RGBA，**不**改变卡片导出分辨率。快速保存使用导出格式、质量、倍率、模板及重名避让。另存为使用原生对话框；复制使用 Windows 图像剪贴板。
3. 建议升级前复制旧 Config 或 LocalAppData 的 MusicCardX 文件夹。1.5.3 可读有效的 1.5.1 state.json；如主文件损坏，会读有效备份，不以损坏文件覆盖备份。旧 center 保持原意转为 middle，旧 flags/android/outline 转为 oversample；新配置默认 baseline。选择“顶部／中／底部”可继续使用旧式行框对齐；修改时不回写旧格式。
4. 下载或移动便携包需保留 Config 和其中的 covers/、presets/。当前受管封面及来源元数据在本地状态内存相对路径。Config/AppData 切换先复制校验，再切换位置指针；原目录保留。外部输出目录保持原地址。导入 Android 文件时，不能使用的设备路径不会覆盖当前 Windows 地址；相对封面按 JSON 所在目录查找。
5. 右上相关入口在“程序与输出设置”；渲染器或 GPU 偏好需重启。优先高性能 GPU 影响界面选显卡，卡片背景计算仍用 CPU。APK 更新源不在 Windows 上自动使用。

## 验证说明

工作流先跑共享回归、桌面适配回归、C++ 背景一致性和原生 DPI 布局测试，再构建 Release，拆分并重新合并核验启动。Windows 发布门禁包括默认 Skia 启动、独立预览与关窗、旧版配置迁移、通过独立预览真实点击快速保存和检查 PNG 尺寸及落盘状态；Impeller 对照日志单独上传。

合并后仍需在个人 Windows 10/11 环境手测：双屏不同 DPI、中文或长路径对话框、Ctrl+V 文件/图片/文本和文本框粘贴、DirectWrite 静态/可变或缺失字体、博览会滚动与反复开关、剪贴板到画图/Office、只读便携目录和不同显卡。各种渲染耗时受 CPU、显卡、字体、图片尺寸和数据集影响，不预先承诺提升百分比。
