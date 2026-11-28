# MCX图片查看器

MusicCardX 的独立 Android 原生图片对比查看器。Java + Android Canvas，无 Flutter、Gradle 或第三方运行时依赖。

打开多张图片后预先解码原图；轻触直接循环下一张，不执行任何动画或重新解码；双指缩放和拖动保持 MusicCardX 的中心相对变换（适应视口倍率 1–8 倍）。不同尺寸的图片各自计算适应视口的基础倍率，相同尺寸的图片切换时位置和倍率完全一致。支持系统分享多张图片。白色背景。

Android 9/API 28 及以上；一次选择的图片受可用内存约束，不主动降低图片分辨率。APK 无 ABI 专用代码，使用现有 iqonli-1 签名，由 Actions 上传。

源代码沿用 MusicCardX LGPL-3.0-or-later 许可证。
