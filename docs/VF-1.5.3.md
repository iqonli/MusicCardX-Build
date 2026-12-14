# 1.5.3 文字超采样与统一基线

“解决文字毛刺”现在只有“禁用”和“FreeType超采样（自实现）”两个选择。旧配置中 flags、android、outline 自动迁移到 oversample，避免无提示地关闭修正。静态、可变及系统默认字体均可使用超采样。

**算法说明**：原“FreeType超采样（自实现）”从始至终采用 Flutter TextPainter 按原始字号塑形，使用 4× Canvas 输出，再以 4×4 子像素 alpha 平均获得遮罩；不是直接调用 FreeType 的栅格器。曾用于轮廓合并的 FreeType C++、Android 原生绘制、TrueType 标志修改代码已删除。名称为兼容原设置保留，不能据此称其使用原生 FreeType。

超采样结果仍使用固定网格分块和 halo，遇到检测到墨迹触边时扩大留白。彩色 emoji 仅保留 alpha 遮罩。卡片渲染期间，相同字体、字号、可变轴、字素及输出倍率的无色遮罩可以复用；实际文字颜色在绘制时应用。显式字距在统一基线模式下按原有独立字素 advance 绘制。

默认使用“统一基线”：逻辑行框高度为 1.20 em，目标基线距框顶 0.98 em；“旧版兼容”仍使用原 Flutter TextPainter 行高及墨迹对齐校正。切换仅作用于卡片渲染；字体管理器保持原本的 TextPainter 行高与预览校正算法，不接受统一基线切换。

参考：1.5.2 原始 TextPainter 行高、Flutter PictureRecorder 与 ImageByteFormat.rawRgba；FreeType 超采样思想。原有非 FreeType 方案的历史代码可在 75f743a 提交中查阅。

“压缩图片”进度文本已按格式改为“编码 PNG”或“编码 JPG”。PNG 仍通过 Flutter Image.toByteData(png) 执行必要的无损编码；JPG 使用独立 isolate 进行 RGB 合成及有损编码。格式改名不代表省略 PNG 编码。
