// SPDX-License-Identifier: LGPL-3.0-or-later
// FreeType outline API; no font data is modified.
#include <jni.h>
#include <cstdint>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_OUTLINE_H
#include FT_MULTIPLE_MASTERS_H
#include <vector>
#include <memory>
#include <cmath>
#include <stdexcept>

namespace {
struct Face {
    JNIEnv* env;
    jobject bytes = nullptr;
    FT_Library lib = nullptr;
    FT_Face face = nullptr;
    explicit Face(JNIEnv* e) : env(e) {}
    ~Face() {
        if (face) FT_Done_Face(face);
        if (lib) FT_Done_FreeType(lib);
        if (bytes) env->DeleteGlobalRef(bytes);
    }
};
void check(bool ok, const char* msg) { if (!ok) throw std::runtime_error(msg); }
void fail(JNIEnv* env, const char* msg) {
    if (!env->ExceptionCheck()) env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), msg);
}
struct Outline {
    std::vector<jfloat> data;
    double units;
    bool open = false;
    void point(const FT_Vector* v) {
        data.push_back(static_cast<float>(v->x / units));
        data.push_back(static_cast<float>(-v->y / units));
    }
    void close() { if (open) { data.push_back(4); open = false; } }
};
int move(const FT_Vector* v, void* p) {
    auto& o = *static_cast<Outline*>(p);
    try { o.close(); o.data.push_back(0); o.point(v); o.open = true; return 0; } catch (...) { return 1; }
}
int line(const FT_Vector* v, void* p) {
    auto& o = *static_cast<Outline*>(p);
    try { o.data.push_back(1); o.point(v); return 0; } catch (...) { return 1; }
}
int quad(const FT_Vector* a, const FT_Vector* b, void* p) {
    auto& o = *static_cast<Outline*>(p);
    try { o.data.push_back(2); o.point(a); o.point(b); return 0; } catch (...) { return 1; }
}
int cubic(const FT_Vector* a, const FT_Vector* b, const FT_Vector* c, void* p) {
    auto& o = *static_cast<Outline*>(p);
    try { o.data.push_back(3); o.point(a); o.point(b); o.point(c); return 0; } catch (...) { return 1; }
}
}
extern "C" JNIEXPORT jlong JNICALL
Java_com_iqonli_musiccardx_OutlineNative_open(JNIEnv* env, jobject, jobject buffer,
        jint index, jintArray tags, jfloatArray values) {
    try {
        auto f = std::make_unique<Face>(env);
        auto* ptr = static_cast<const FT_Byte*>(env->GetDirectBufferAddress(buffer));
        jlong size = env->GetDirectBufferCapacity(buffer);
        check(ptr && size > 0 && size <= 268435456, "Invalid font buffer");
        f->bytes = env->NewGlobalRef(buffer);
        check(f->bytes, "Cannot retain font buffer");
        check(!FT_Init_FreeType(&f->lib), "FreeType init failed");
        check(!FT_New_Memory_Face(f->lib, ptr, static_cast<FT_Long>(size), index, &f->face), "FreeType face load failed");
        check(FT_IS_SCALABLE(f->face) && f->face->units_per_EM > 0, "Font has no scalable outline");
        const auto n = env->GetArrayLength(tags);
        check(n == env->GetArrayLength(values), "Invalid variation axes");
        std::vector<jint> axisTags(n);
        std::vector<jfloat> axisValues(n);
        env->GetIntArrayRegion(tags, 0, n, axisTags.data());
        env->GetFloatArrayRegion(values, 0, n, axisValues.data());
        if (n) {
            FT_MM_Var* mm = nullptr;
            check(!FT_Get_MM_Var(f->face, &mm), "Font variation axes unavailable");
            struct MMGuard { FT_Library lib; FT_MM_Var* mm; ~MMGuard(){ FT_Done_MM_Var(lib, mm); } } guard{f->lib, mm};
            std::vector<FT_Fixed> coords(mm->num_axis);
            for (FT_UInt i = 0; i < mm->num_axis; ++i) coords[i] = mm->axis[i].def;
            for (int j = 0; j < n; ++j) {
                bool found = false;
                for (FT_UInt i = 0; i < mm->num_axis; ++i) {
                    if (mm->axis[i].tag != static_cast<FT_ULong>(static_cast<uint32_t>(axisTags[j]))) continue;
                    check(std::isfinite(axisValues[j]), "Invalid variation coordinate");
                    const auto v = static_cast<FT_Fixed>(std::llround(axisValues[j] * 65536.0));
                    check(v >= mm->axis[i].minimum && v <= mm->axis[i].maximum, "Variation outside axis range");
                    coords[i] = v;
                    found = true;
                    break;
                }
                check(found, "Unknown variation axis");
            }
            check(!FT_Set_Var_Design_Coordinates(f->face, mm->num_axis, coords.data()), "Variation instance failed");
        }
        // Scale to units_per_EM pixels so variable fractional coordinates survive
        // in 26.6 format; never run the TrueType hinter on the extracted geometry.
        check(!FT_Set_Char_Size(f->face, 0, static_cast<FT_F26Dot6>(f->face->units_per_EM) * 64, 72, 72), "Outline scale failed");
        return reinterpret_cast<jlong>(f.release());
    } catch (const std::exception& e) { fail(env, e.what()); return 0; }
}
extern "C" JNIEXPORT jfloatArray JNICALL
Java_com_iqonli_musiccardx_OutlineNative_glyph(JNIEnv* env, jobject, jlong handle, jint id) {
    try {
        auto* f = reinterpret_cast<Face*>(handle);
        check(f && id >= 0 && id < f->face->num_glyphs, "Invalid glyph ID");
        check(!FT_Load_Glyph(f->face, id, FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP | FT_LOAD_IGNORE_TRANSFORM), "Glyph load failed");
        const auto* g = f->face->glyph;
        check(g->format == FT_GLYPH_FORMAT_OUTLINE, "Glyph has no vector outline (bitmap/color glyph)");
        check(!FT_Outline_Check(const_cast<FT_Outline*>(&g->outline)), "Invalid glyph outline");
        Outline o{{}, f->face->units_per_EM * 64.0};
        o.data.push_back((g->outline.flags & FT_OUTLINE_EVEN_ODD_FILL) ? 1.0f : 0.0f);
        if (g->outline.n_points) {
            FT_Outline_Funcs funcs{move,line,quad,cubic,0,0};
            check(!FT_Outline_Decompose(const_cast<FT_Outline*>(&g->outline), &funcs, &o), "Outline decomposition failed");
            o.close();
        }
        check(o.data.size() <= static_cast<size_t>(INT32_MAX), "Outline exceeds JNI array representation");
        auto result = env->NewFloatArray(static_cast<jsize>(o.data.size()));
        if (result) env->SetFloatArrayRegion(result,0,static_cast<jsize>(o.data.size()),o.data.data());
        return result;
    } catch (const std::exception& e) { fail(env,e.what()); return nullptr; }
}
extern "C" JNIEXPORT void JNICALL
Java_com_iqonli_musiccardx_OutlineNative_close(JNIEnv*, jobject, jlong handle) {
    delete reinterpret_cast<Face*>(handle);
}
