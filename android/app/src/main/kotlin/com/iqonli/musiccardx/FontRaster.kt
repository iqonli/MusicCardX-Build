package com.iqonli.musiccardx

import android.annotation.TargetApi
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.fonts.Font
import android.os.Build
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.TextShaper
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

internal object OutlineNative {
    init { System.loadLibrary("mcx_font") }
    external fun open(buffer: ByteBuffer, index: Int, tags: IntArray, values: FloatArray): Long
    external fun glyph(handle: Long, id: Int): FloatArray
    external fun close(handle: Long)
}

internal object FontRaster {
    private const val MAX_PIXELS = 16L * 1024 * 1024
    private const val MAX_GLYPHS = 32768
    private const val MAX_COMMANDS = 2_000_000

    fun render(args: Map<*, *>): Map<String, Any?> {
        val text = args["text"] as String
        val size = (args["size"] as Number).toFloat()
        val spacing = (args["spacing"] as Number).toFloat()
        val weight = (args["weight"] as Number).toInt().coerceIn(1, 1000)
        val italic = args["italic"] == true
        val faceItalic = args["faceItalic"] == true
        val axes = (args["axes"] as Map<*, *>).entries.associate {
            it.key.toString() to (it.value as Number).toFloat()
        }
        require(size.isFinite() && size > 0 && spacing.isFinite()) { "无效文字参数" }
        require(text.length <= MAX_GLYPHS) { "文字过长" }
        require(axes.all { (tag, value) -> tag.length == 4 && tag.all { it in ' '..'~' && it != '\'' } && value.isFinite() })
        val file = File(args["path"] as String)
        require(file.isFile) { "字体文件不存在" }
        val builder = Typeface.Builder(file).setTtcIndex((args["face"] as Number).toInt())
        // Apply the actual selected variable axes; keep synthetic skew separate.
        if (axes.isNotEmpty()) {
            builder.setFontVariationSettings(axes.entries.joinToString(",") { "'${it.key}' ${it.value}" })
        }
        val axisItalic = (axes["ital"] ?: 0f) != 0f || (axes["slnt"] ?: 0f) != 0f
        builder.setWeight(weight).setItalic(faceItalic || axisItalic)
        val face = builder.build() ?: error("Android 无法加载字体面")
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            typeface = face
            textSize = size
            color = Color.WHITE
            letterSpacing = spacing / size
            if (italic && !faceItalic && !axisItalic) textSkewX = -0.2f
        }
        val desired = Layout.getDesiredWidth(text, paint)
        require(desired.isFinite() && desired < 32764) { "原生文字宽度超限" }
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint,
            max(1, ceil(desired.toDouble()).toInt() + 2))
            .setTextDirection(TextDirectionHeuristics.LTR)
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setIncludePad(false)
            .setLineSpacing(0f, 1.2f)
            .build()
        var advance = 0f
        for (line in 0 until layout.lineCount) advance = max(advance, layout.getLineWidth(line))
        val base = layout.getLineBaseline(0).toFloat()
        if (args["mode"] == "outline") {
            require(Build.VERSION.SDK_INT >= 31) { "实时轮廓合并需要 Android 12 或更高版本" }
            return vectors(text, paint, layout, advance, base)
        }
        require(args["mode"] == "android")
        // Same software Bitmap/StaticLayout pipeline as ezCD. Preserve actual
        // ink bearing; padding is checked instead of silently clipping overhangs.
        val pad = max(2, ceil(size.toDouble()).toInt())
        val w = ceil(advance.toDouble()).toInt() + 2 * pad + 2
        val h = layout.height + 2 * pad + 2
        require(w in 1..32768 && h in 1..32768 && w.toLong() * h <= MAX_PIXELS) { "原生文字位图过大" }
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        try {
            Canvas(bitmap).apply { translate(pad.toFloat(), pad.toFloat()); layout.draw(this) }
            var left = w; var top = h; var right = 0; var bottom = 0
            val row = IntArray(w)
            for (y in 0 until h) {
                bitmap.getPixels(row, 0, w, 0, y, w, 1)
                for (x in 0 until w) if (row[x] ushr 24 != 0) {
                    left = min(left, x); top = min(top, y)
                    right = max(right, x+1); bottom = max(bottom, y+1)
                }
            }
            if (right == 0) return mapOf("advance" to advance, "lineHeight" to layout.height,
                "baseline" to base, "x" to 0, "y" to 0, "width" to 0, "height" to 0)
            require(left > 0 && top > 0 && right < w && bottom < h) { "原生字形超出预留边界" }
            val x = left - pad; val y = top - pad
            val minX = min(0, x); val minY = min(0, y)
            val crop = Bitmap.createBitmap(bitmap, left, top, right-left, bottom-top)
            try {
                val out = ByteArrayOutputStream()
                check(crop.compress(Bitmap.CompressFormat.PNG, 100, out)) { "文字 PNG 编码失败" }
                return mapOf("png" to out.toByteArray(),
                    "x" to x-minX, "y" to y-minY, "width" to crop.width, "height" to crop.height,
                    "advance" to max(advance, (right-pad).toFloat())-minX,
                    "lineHeight" to max(layout.height, bottom-pad)-minY, "baseline" to base-minY)
            } finally { if (crop !== bitmap) crop.recycle() }
        } finally { bitmap.recycle() }
    }

    @TargetApi(31)
    private fun vectors(text: String, paint: TextPaint, layout: StaticLayout,
                        advance: Float, base: Float): Map<String, Any?> {
        // TextShaper uses Android's contextual shaping, bidi and fallback.
        // The actual Font and glyph ID (not Unicode code point) are passed to FT.
        val faces = LinkedHashMap<Font, Long>()
        val cache = object : LinkedHashMap<Pair<Font, Int>, FloatArray>(128, .75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Pair<Font, Int>, FloatArray>?) = size > 512
        }
        val output = ArrayList<Map<String, Any>>()
        var commands = 0
        try {
            for (line in 0 until layout.lineCount) {
                val start = layout.getLineStart(line)
                var end = layout.getLineEnd(line)
                if (end > start && text[end-1] == '\n') end--
                if (end <= start) continue
                TextShaper.shapeText(text, start, end-start, TextDirectionHeuristics.LTR, paint) { _, _, glyphs, runPaint ->
                    for (i in 0 until glyphs.glyphCount()) {
                        val font = glyphs.getFont(i)
                        val id = glyphs.getGlyphId(i)
                        val handle = faces.getOrPut(font) {
                            require(faces.size < 64) { "字体回退数量超限" }
                            val a = font.axes ?: emptyArray()
                            val tags = a.map { axis -> axis.tag.fold(0) { v, c -> (v shl 8) or c.code } }.toIntArray()
                            val values = a.map { it.styleValue }.toFloatArray()
                            OutlineNative.open(font.buffer.slice(), font.ttcIndex, tags, values)
                        }
                        val raw = cache.getOrPut(font to id) { OutlineNative.glyph(handle, id) }
                        commands += raw.size
                        require(output.size < MAX_GLYPHS && commands <= MAX_COMMANDS) { "字形轮廓复杂度超限" }
                        output.add(mapOf("path" to raw,
                            "key" to "${faces.keys.indexOf(font)}:$id:${runPaint.textSize}:${runPaint.textSkewX}",
                            "x" to layout.getLineLeft(line)+glyphs.getGlyphX(i),
                            "y" to layout.getLineBaseline(line)+glyphs.getGlyphY(i),
                            "size" to runPaint.textSize, "skew" to runPaint.textSkewX))
                    }
                }
            }
            return mapOf("glyphs" to output, "advance" to advance,
                "lineHeight" to layout.height, "baseline" to base)
        } finally {
            for (handle in faces.values) OutlineNative.close(handle)
        }
    }
}
