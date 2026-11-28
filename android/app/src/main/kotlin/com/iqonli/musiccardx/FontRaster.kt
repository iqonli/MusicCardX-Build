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
    private const val TILE = 1024

    fun render(args: Map<*, *>): Map<String, Any?> =
        renderWithFace(args, resolveFace(args))

    // One Typeface loading per batch, with the exact same independent
    // StaticLayout/TextShaper render path used by the single-text API.
    fun renderBatch(args: Map<*, *>): List<Map<String, Any?>> {
        val texts = args["texts"] as List<*>
        require(texts.isNotEmpty() && texts.size <= 24) { "无效字素批次大小" }
        val face = resolveFace(args)
        return texts.map { text ->
            require(text is String) { "无效字素" }
            renderWithFace(args + mapOf("text" to text), face)
        }
    }

    private fun resolveFace(args: Map<*, *>): Typeface {
        val weight = (args["weight"] as Number).toInt().coerceIn(1, 1000)
        val italic = args["italic"] == true
        val faceItalic = args["faceItalic"] == true
        val axes = (args["axes"] as Map<*, *>).entries.associate {
            it.key.toString() to (it.value as Number).toFloat()
        }
        require(axes.all { (tag, value) -> tag.length == 4 &&
            tag.all { it in ' '..'~' && it != '\'' } && value.isFinite() })
        val path = args["path"] as? String
        if (path.isNullOrEmpty()) {
            // System/Roboto and missing-font fallbacks also honor the selected
            // correction mode. Typeface.create(weight, italic) requires API 28.
            val family = args["family"] as? String ?: "sans-serif"
            val default = Typeface.create(family, Typeface.NORMAL)
            return if (Build.VERSION.SDK_INT >= 28)
                Typeface.create(default, weight, italic)
            else Typeface.create(default, if (italic) Typeface.BOLD_ITALIC
                else if (weight >= 600) Typeface.BOLD else Typeface.NORMAL)
        }
        val file = File(path)
        require(file.isFile) { "字体文件不存在" }
        val builder = Typeface.Builder(file).setTtcIndex((args["face"] as Number).toInt())
        if (axes.isNotEmpty()) {
            builder.setFontVariationSettings(axes.entries.joinToString(",") {
                "'${it.key}' ${it.value}"
            })
        }
        val axisItalic = (axes["ital"] ?: 0f) != 0f || (axes["slnt"] ?: 0f) != 0f
        builder.setWeight(weight).setItalic(faceItalic || axisItalic)
        return builder.build() ?: error("Android 无法加载字体面")
    }

    private fun renderWithFace(args: Map<*, *>, face: Typeface): Map<String, Any?> {
        val text = args["text"] as String
        val size = (args["size"] as Number).toFloat()
        val spacing = (args["spacing"] as Number).toFloat()
        val italic = args["italic"] == true
        val faceItalic = args["faceItalic"] == true
        val axes = (args["axes"] as Map<*, *>).entries.associate {
            it.key.toString() to (it.value as Number).toFloat()
        }
        require(size.isFinite() && size > 0 && spacing.isFinite()) { "无效文字参数" }
        val axisItalic = (axes["ital"] ?: 0f) != 0f || (axes["slnt"] ?: 0f) != 0f
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            typeface = face
            textSize = size
            color = Color.WHITE
            letterSpacing = spacing / size
            if (italic && !faceItalic && !axisItalic) textSkewX = -0.2f
        }
        val desired = Layout.getDesiredWidth(text, paint)
        require(desired.isFinite() && desired.toDouble() < Int.MAX_VALUE - 2.0) { "文字宽度超出 Android Layout 的整数表示范围" }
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
        var pad = max(2L, ceil(size.toDouble()).toLong())
        while (true) {
        val w = ceil(advance.toDouble()).toLong() + 2 * pad + 2
        val h = layout.height.toLong() + 2 * pad + 2
        val tiles = ArrayList<Map<String, Any>>()
        var left = w; var top = h; var right = 0L; var bottom = 0L
        var y = 0L
        while (y < h) {
            val endY = min(h, y + TILE)
            var x = 0L
            while (x < w) {
                val endX = min(w, x + TILE)
                // A one-pixel halo preserves interpolation across tile edges.
                val sx = max(0L, x-1); val sy = max(0L, y-1)
                val tw = (min(w,endX+1)-sx).toInt()
                val th = (min(h,endY+1)-sy).toInt()
                val bitmap = Bitmap.createBitmap(tw, th, Bitmap.Config.ARGB_8888)
                try {
                    Canvas(bitmap).apply {
                        translate((pad-sx).toFloat(), (pad-sy).toFloat())
                        layout.draw(this)
                    }
                    val row = IntArray(tw)
                    var hasInk = false
                    for (yy in y until endY) {
                        bitmap.getPixels(row, 0, tw, 0, (yy-sy).toInt(), tw, 1)
                        for (xx in x until endX) {
                            if (row[(xx-sx).toInt()] ushr 24 == 0) continue
                            hasInk = true
                            left=min(left,xx); top=min(top,yy)
                            right=max(right,xx+1); bottom=max(bottom,yy+1)
                        }
                    }
                    if (hasInk) {
                        val out = ByteArrayOutputStream()
                        check(bitmap.compress(Bitmap.CompressFormat.PNG,100,out)) { "文字 PNG 编码失败" }
                        tiles.add(mapOf("png" to out.toByteArray(),
                            "x" to sx-pad, "y" to sy-pad, "width" to tw, "height" to th,
                            "clipX" to x-pad, "clipY" to y-pad,
                            "clipW" to endX-x, "clipH" to endY-y))
                    }
                } finally { bitmap.recycle() }
                x = endX
            }
            y = endY
        }
        if (right == 0L) return mapOf("advance" to advance, "lineHeight" to layout.height,
            "baseline" to base, "x" to 0, "y" to 0, "width" to 0, "height" to 0,
            "tiles" to emptyList<Map<String, Any>>(), "shiftX" to 0, "shiftY" to 0)
        if (left == 0L || top == 0L || right == w || bottom == h) {
            tiles.clear()
            pad *= 2
            continue
        }
        val minX = min(0L,left-pad); val minY = min(0L,top-pad)
        return mapOf("tiles" to tiles, "shiftX" to -minX, "shiftY" to -minY,
            "x" to left-pad-minX, "y" to top-pad-minY,
            "width" to right-left, "height" to bottom-top,
            "advance" to max(advance,(right-pad).toFloat())-minX.toFloat(),
            "lineHeight" to max(layout.height.toLong(),bottom-pad)-minY,
            "baseline" to base-minY.toFloat())
        }
    }

    @TargetApi(31)
    private fun vectors(text: String, paint: TextPaint, layout: StaticLayout,
                        advance: Float, base: Float): Map<String, Any?> {
        // TextShaper uses Android's contextual shaping, bidi and fallback.
        // The actual Font and glyph ID (not Unicode code point) are passed to FT.
        val faces = LinkedHashMap<Font, Long>()
        val output = ArrayList<Map<String, Any>>()
        val definitions = LinkedHashMap<String, FloatArray>()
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
                            val a = font.axes ?: emptyArray()
                            val tags = a.map { axis -> axis.tag.fold(0) { v, c -> (v shl 8) or c.code } }.toIntArray()
                            val values = a.map { it.styleValue }.toFloatArray()
                            OutlineNative.open(font.buffer.slice(), font.ttcIndex, tags, values)
                        }
                        val key = "${faces.keys.indexOf(font)}:$id"
                        definitions.getOrPut(key) { OutlineNative.glyph(handle, id) }
                        output.add(mapOf("key" to key,
                            "x" to layout.getLineLeft(line)+glyphs.getGlyphX(i),
                            "y" to layout.getLineBaseline(line)+glyphs.getGlyphY(i),
                            "size" to runPaint.textSize, "skew" to runPaint.textSkewX))
                    }
                }
            }
            return mapOf("glyphs" to output, "definitions" to definitions, "advance" to advance,
                "lineHeight" to layout.height, "baseline" to base)
        } finally {
            for (handle in faces.values) OutlineNative.close(handle)
        }
    }
}
