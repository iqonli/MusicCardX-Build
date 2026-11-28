# 1.5.3 可变字体毛刺处理
默认 off，存于 CardDocument.fontOverlapMode，与配置库及 JSON 使用同一规范化过程。卡片的去毛刺算法对静态及可变字体统一派发；TrueType 标志模式仅能修改含 glyf/loca 的字体，CFF/CFF2 不具备相应标志，保留原始绘制而不报错。卡片预览及导出共用 CardRenderer；文字光晕使用同一处理结果。字体管理器仍使用原有预览排版：特殊栅格模式只在可变字体预览启用；TrueType 标志模式由 FontLoader 负责，静态 TrueType 同样能够使用标志。切换字重、文本和字号时重新生成。应用界面文字本身仍使用 Flutter。共享字体临时副本在预览关闭且请求全部完成后清理。

- flags：运行时副本保守标记 TrueType glyf 的简单/复合字形，不判定各母版是否实际重叠；重算校验和；不同标志使用不同字体别名，CFF/CFF2 无此标志，按原始字形绘制。FreeType/Skia 是否采用标志取决于字体后端。
- oversample：FreeType 4×4 思路的 Flutter 独立实现，按输出像素倍率渲染白色字形 mask，16 个子像素取 alpha 算术平均并裁剪 ink bounds；不是 FreeType 原生 ft_smooth_raster_overlap。对彩色 emoji 只保留 alpha；卡片使用指定文字颜色。
- android：原始文件或本次渲染临时副本、TTC index、实际轴，Typeface.Builder + TextPaint + StaticLayout + software Bitmap Canvas；返回 ink bearing、advance、line height、baseline；不强行拉伸。字距使用 Android em spacing。输出度量可能不同于 Flutter。
- outline：Android 12+ TextShaper（Android 的上下文塑形及回退）、实际 Font/glyph ID、TTC index 和轴，FreeType 2.13.3 提取无 hint 的轮廓，Flutter Path.combine union empty 调用 Skia Simplify；保留 fill rule，检查路径/采样拓扑异常；不能证明所有 PathOps 结果正确。无向量轮廓的位图字形明确失败。系统回退字体的合成粗体/彩色图层不保证与普通路径相同。原生面及 glyph LRU 限制在单次文字调用，Dart 路径缓存也限定单次文字调用，渲染结束释放位图与临时文件；Flutter FontLoader 自身不能卸载动态别名。
- 旧版兼容模式仍以整段 shaping 的 letterSpacing 处理特殊渲染；统一基线下指定字距时则和普通 Flutter 模式一样，按 grapheme 独立计算 advance 并绘制。Android 一批次最多处理 24 个不同字素，共享 Typeface 解析；单张卡片对相同输入缓存无色字形图像。其他 VF 轴仍遵循现有 wght/ital/slnt 选择规则。超采样及 Android mask 使用固定尺寸分块（含 1px halo），不限制字号或文字位图总像素，不降低输出倍率。实际极限由设备资源、Android Layout 的整数范围及最终卡片输出决定。轮廓数据按实际字体和字形 ID 去重传输，不设字形总数或路径总指令数的应用级上限。
- 参考：OpenType glyf / FreeType ftsmooth.c / ezCD FontRuntime & FontImageRenderer / Android TextShaper / FreeType outline decomposition / Skia PathOps；Skia b029c60ae4544048aea882e7fc1716b39ff49bf7 移除自动重叠简化，因此不能承诺所有字形均正确。
- FreeType 通过固定源码 commit 42608f77f20749dd6ddc9e0536788eaad70ea4b5 由 NDK CMake 构建，FTL，禁用可选第三方依赖。
- 测试：新增配置往返、面积平均、真实 wght/gvar 合成 fixture checksum、孔洞与重叠路径测试。尚无 ACT-02/PingFangUI-VF 样本，也没有在真实 Android 设备上验证多字重、斜体、回退、复杂文本和不同倍率；不得据此声称苹方毛刺已消除。

- 分块扫描发现字形接触预留边缘时自动扩大留白重绘；PathOps 在统一 1024 em 坐标下合并，再缩放及斜切到目标尺寸。独立 Android checks 同时运行 v152/v153 专项测试。

- 三种替代渲染使用普通 Flutter TextPainter 的行高和首基线作为排版参考，将 mask、tile 裁剪区域和轮廓同时平移到参考基线；字体预览同样采用普通预览文字的样式度量。多行各行的原生排版差异仍可能存在。

- 基线一致仍可能因实际光栅化差异产生微小纵向偏移。三种替代绘制额外按最终输出倍率分块扫描普通 TextPainter 和处理后文字的实际 alpha 墨迹上下边界，按照墨迹中点差校正整体纵向位置，保留普通行高，不拉伸字形或使用固定偏移。空白文字按基线处理。该步骤增加一次参考与实际墨迹测量开销。

- 原版 1.5.2 采用 TextPainter(height:1.2) 的逻辑行框进行 top/center/bottom 对齐，同行文字未强制共同基线；显式字间距按 grapheme 分段布局。旧版兼容保留该规则；默认统一基线使用 1.20em 行高与 0.98em 基线。替代算法使用参考排版宽高，单独纠正可见墨迹纵向偏移；4×超采样在原字号下完成塑形及排版，随后对绘制 Canvas 放大采样，避免按高分辨率重新布局引入行高及基线舍入差。实际不同塑形引擎的字形宽度差异仍可能存在，复杂多行不保证逐行像素一致。


- 2026-11-29：新设统一基线模式固定 1.20em 逻辑框与 0.98em 基线，旧版兼容保留原布局及墨迹对齐。毛刺模式在卡片绘制时不再限制为可变字体，静态 TrueType 也可使用 glyf 重叠标志；CFF/CFF2 没有该 TrueType 标志，会保留原始绘制。Android/轮廓算法支持系统默认字体及缺失字体的系统回退；未指定源字体时无法改写其 glyf 标志。统一基线下显式字距仍按原来的独立字素 advance 计算；字素图形在单次卡片渲染中按字体、轴、字号、倍率、算法及内容共享，Android 不同字素按有限批次共享 Typeface 加载，均不改变逐字素实际渲染步骤。字体管理器的预览排版不受统一基线切换影响。
