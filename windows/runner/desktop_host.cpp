#include "desktop_host.h"
#include "resource.h"

#include <flutter/standard_method_codec.h>
#include <commctrl.h>
#include <commdlg.h>
#include <dwrite_3.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <windowsx.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <cwchar>
#include <fstream>
#include <limits>
#include <map>
#include <set>
#include <utility>

using Microsoft::WRL::ComPtr;
using E = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;

namespace {
constexpr wchar_t kAuxClass[] = L"MusicCardX.W2.Auxiliary";
constexpr wchar_t kPreference[] = L"Software\\IQ Online Studio\\MusicCardX-Win2";
constexpr UINT kDropMessage = WM_APP + 91;
constexpr size_t kClipboardMax = 440U * 1024U * 1024U;

const E& At(const Map& m, const char* key) {
  static const E null;
  const auto it = m.find(E(key));
  return it == m.end() ? null : it->second;
}
std::string String(const E& e) {
  const auto s = std::get_if<std::string>(&e);
  return s ? *s : std::string{};
}
int Number(const E& e, int fallback = 0) {
  if (auto p = std::get_if<int32_t>(&e)) return *p;
  return fallback;
}
bool Flag(const E& v) {
  auto b = std::get_if<bool>(&v);
  return b && *b;
}
std::wstring Wide(const std::string& text) {
  if (text.empty()) return {};
  const int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), nullptr, 0);
  if (n <= 0) return {};
  std::wstring out(n, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), out.data(), n);
  return out;
}
std::string Utf(const std::wstring& text) {
  if (text.empty()) return {};
  const int n = WideCharToMultiByte(CP_UTF8, 0, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  std::string out(n, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
      out.data(), n, nullptr, nullptr);
  return out;
}
int Pixels(HWND window, int x) {
  return MulDiv(x, static_cast<int>(GetDpiForWindow(window)), 96);
}
DWORD Pref(const wchar_t* name, DWORD fallback) {
  DWORD value = 0, size = sizeof(value);
  return RegGetValueW(HKEY_CURRENT_USER, kPreference, name, RRF_RT_REG_DWORD,
                     nullptr, &value, &size) == ERROR_SUCCESS ? value : fallback;
}
bool SetPref(const wchar_t* name, DWORD value) {
  return RegSetKeyValueW(HKEY_CURRENT_USER, kPreference, name, REG_DWORD, &value,
                         sizeof(value)) == ERROR_SUCCESS;
}
List DropPaths(HDROP drop) {
  List out;
  const UINT count = std::min(DragQueryFileW(drop, 0xffffffff, nullptr, 0), 256U);
  for (UINT i = 0; i < count; ++i) {
    const UINT len = DragQueryFileW(drop, i, nullptr, 0);
    if (!len || len > 32767) continue;
    std::wstring path(static_cast<size_t>(len) + 1, L'\0');
    const UINT got = DragQueryFileW(drop, i, path.data(), len + 1);
    path.resize(got);
    if (got) out.emplace_back(Utf(path));
  }
  return out;
}
LRESULT CALLBACK DropSubclass(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp,
                             UINT_PTR id, DWORD_PTR data) {
  if (msg == WM_DROPFILES) {
    return SendMessageW(reinterpret_cast<HWND>(data), kDropMessage, wp, 0);
  }
  if (msg == WM_NCDESTROY) RemoveWindowSubclass(hwnd, DropSubclass, id);
  return DefSubclassProc(hwnd, msg, wp, lp);
}
std::string ItemPath(IShellItem* item) {
  PWSTR path = nullptr;
  if (!item || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) return {};
  const auto str = Utf(path);
  CoTaskMemFree(path);
  return str;
}

HRESULT Browse(HWND owner, const Map& args, bool save, E& result) {
  ComPtr<IFileDialog> dialog;
  HRESULT hr = CoCreateInstance(save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog,
      nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) return hr;
  DWORD options = 0;
  dialog->GetOptions(&options);
  const bool directory = Flag(At(args, "directory"));
  dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
      FOS_NOCHANGEDIR | (directory ? FOS_PICKFOLDERS : 0) |
      (Flag(At(args, "multiple")) ? FOS_ALLOWMULTISELECT : 0) |
      (save ? FOS_OVERWRITEPROMPT : FOS_FILEMUSTEXIST));
  auto initial = Wide(String(At(args, "initial")));
  std::replace(initial.begin(), initial.end(), L'/', L'\\');
  if (!initial.empty()) {
    ComPtr<IShellItem> folder;
    if (SUCCEEDED(SHCreateItemFromParsingName(initial.c_str(), nullptr,
                                               IID_PPV_ARGS(&folder)))) {
      dialog->SetFolder(folder.Get());
    }
  }
  std::wstring pattern;
  if (save) {
    const auto filename = Wide(String(At(args, "name")));
    dialog->SetFileName(filename.c_str());
    const auto pos = filename.find_last_of(L'.');
    if (pos != std::wstring::npos) {
      auto extension = filename.substr(pos + 1);
      dialog->SetDefaultExtension(extension.c_str());
      pattern = L"*." + extension;
    }
  } else if (auto exts = std::get_if<List>(&At(args, "extensions"))) {
    for (const auto& entry : *exts) {
      const auto part = Wide(String(entry));
      if (part.empty() || part.find_first_not_of(L"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") != std::wstring::npos) continue;
      if (!pattern.empty()) pattern += L';';
      pattern += L"*." + part;
    }
  }
  if (!pattern.empty() && !directory) {
    const COMDLG_FILTERSPEC filter[] = {{L"支持的文件", pattern.c_str()}};
    dialog->SetFileTypes(1, filter);
  }
  hr = dialog->Show(owner);
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return S_OK;
  if (FAILED(hr)) return hr;
  if (!save && Flag(At(args, "multiple"))) {
    ComPtr<IFileOpenDialog> open;
    dialog.As(&open);
    ComPtr<IShellItemArray> items;
    if (!open || FAILED(hr = open->GetResults(&items))) return open ? hr : E_FAIL;
    DWORD count = 0;
    items->GetCount(&count);
    List paths;
    for (DWORD i = 0; i < count; ++i) {
      ComPtr<IShellItem> item;
      if (SUCCEEDED(items->GetItemAt(i, &item))) paths.emplace_back(ItemPath(item.Get()));
    }
    result = E(paths);
  } else {
    ComPtr<IShellItem> item;
    if (FAILED(hr = dialog->GetResult(&item))) return hr;
    const auto path = ItemPath(item.Get());
    result = save ? E(path) : E(List{E(path)});
  }
  return S_OK;
}

struct Frame {
  int w = 0, h = 0;
  std::vector<uint8_t> pixels;
  std::wstring name;
  bool Load(const Map& args, size_t max_bytes) {
    const int width = Number(At(args, "width")), height = Number(At(args, "height"));
    const auto rgba = std::get_if<std::vector<uint8_t>>(&At(args, "rgba"));
    if (width <= 0 || height <= 0 || !rgba ||
        static_cast<uint64_t>(width) * height * 4 > max_bytes ||
        static_cast<uint64_t>(width) * height * 4 != rgba->size()) return false;
    pixels = *rgba;
    for (size_t i = 0; i < pixels.size(); i += 4) std::swap(pixels[i], pixels[i + 2]);
    w = width;
    h = height;
    name = Wide(String(At(args, "seed")));
    return true;
  }
  BITMAPINFO Info() const {
    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    return bmi;
  }
  void Paint(HDC dc, RECT viewport) const {
    if (w <= 0 || h <= 0) return;
    const int areaW = viewport.right - viewport.left;
    const int areaH = viewport.bottom - viewport.top;
    if (areaW <= 0 || areaH <= 0) return;
    const double scale = std::min(static_cast<double>(areaW) / w, static_cast<double>(areaH) / h);
    const int targetW = static_cast<int>(scale * w), targetH = static_cast<int>(scale * h);
    Blit(dc, viewport.left + (areaW - targetW) / 2,
         viewport.top + (areaH - targetH) / 2, targetW, targetH);
  }
  void Blit(HDC dc, int x, int y, int width, int height) const {
    if (w <= 0 || h <= 0 || width <= 0 || height <= 0) return;
    auto info = Info();
    SetStretchBltMode(dc, width == w && height == h ? COLORONCOLOR : HALFTONE);
    SetBrushOrgEx(dc, 0, 0, nullptr);
    StretchDIBits(dc, x, y, width, height, 0, 0, w, h,
                  pixels.data(), &info, DIB_RGB_COLORS, SRCCOPY);
  }
};
class ClipboardSession {
 public:
  explicit ClipboardSession(HWND hwnd) : opened_(OpenClipboard(hwnd) != FALSE) {}
  ~ClipboardSession() { if (opened_) CloseClipboard(); }
  bool open() const { return opened_; }
 private:
  bool opened_;
};

std::vector<uint8_t> BitmapAsPng(HBITMAP handle) {
  ComPtr<IWICImagingFactory> factory;
  if (!handle || FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                   CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) return {};
  ComPtr<IWICBitmap> bitmap;
  if (FAILED(factory->CreateBitmapFromHBITMAP(handle, nullptr, WICBitmapIgnoreAlpha, &bitmap))) return {};
  UINT width = 0, height = 0;
  if (FAILED(bitmap->GetSize(&width, &height)) ||
      static_cast<uint64_t>(width) * height * 4 > kClipboardMax) return {};
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, nullptr)) || FAILED(frame->Initialize(nullptr)) ||
      FAILED(frame->WriteSource(bitmap.Get(), nullptr)) || FAILED(frame->Commit()) ||
      FAILED(encoder->Commit())) return {};
  STATSTG info{};
  HGLOBAL memory = nullptr;
  if (FAILED(stream->Stat(&info, STATFLAG_NONAME)) || info.cbSize.QuadPart > kClipboardMax ||
      FAILED(GetHGlobalFromStream(stream.Get(), &memory))) return {};
  const auto* bytes = static_cast<const uint8_t*>(GlobalLock(memory));
  if (!bytes) return {};
  std::vector<uint8_t> result(bytes, bytes + static_cast<size_t>(info.cbSize.QuadPart));
  GlobalUnlock(memory);
  return result;
}
bool CopyImage(HWND owner, const Map& args) {
  Frame frame;
  if (!frame.Load(args, kClipboardMax)) return false;
  HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, sizeof(BITMAPV5HEADER) + frame.pixels.size());
  if (!memory) return false;
  auto* header = static_cast<BITMAPV5HEADER*>(GlobalLock(memory));
  if (!header) { GlobalFree(memory); return false; }
  *header = {};
  header->bV5Size = sizeof(BITMAPV5HEADER);
  header->bV5Width = frame.w;
  header->bV5Height = -frame.h;
  header->bV5Planes = 1;
  header->bV5BitCount = 32;
  header->bV5Compression = BI_BITFIELDS;
  header->bV5SizeImage = static_cast<DWORD>(frame.pixels.size());
  header->bV5RedMask = 0x00ff0000;
  header->bV5GreenMask = 0x0000ff00;
  header->bV5BlueMask = 0x000000ff;
  header->bV5AlphaMask = 0xff000000;
  header->bV5CSType = LCS_sRGB;
  std::memcpy(header + 1, frame.pixels.data(), frame.pixels.size());
  GlobalUnlock(memory);
  ClipboardSession clipboard(owner);
  if (!clipboard.open() || !EmptyClipboard() || !SetClipboardData(CF_DIBV5, memory)) {
    GlobalFree(memory);
    return false;
  }
  const auto* encoded = std::get_if<std::vector<uint8_t>>(&At(args, "encoded"));
  if (encoded && !encoded->empty() && encoded->size() <= kClipboardMax) {
    const UINT format = RegisterClipboardFormatW(String(At(args, "format")) == "jpg" ? L"JFIF" : L"PNG");
    HGLOBAL encodedData = GlobalAlloc(GMEM_MOVEABLE, encoded->size());
    if (encodedData) {
      void* bytes = GlobalLock(encodedData);
      if (bytes) {
        std::memcpy(bytes, encoded->data(), encoded->size());
        GlobalUnlock(encodedData);
      }
      if (!bytes || !format || !SetClipboardData(format, encodedData)) GlobalFree(encodedData);
    }
  }
  return true;
}
E PasteData(HWND owner) {
  ClipboardSession clipboard(owner);
  if (!clipboard.open()) return E{};
  if (auto handle = GetClipboardData(CF_HDROP)) {
    return E(Map{{E("paths"), E(DropPaths(static_cast<HDROP>(handle)))}});
  }
  if (auto handle = GetClipboardData(RegisterClipboardFormatW(L"PNG"))) {
    const auto size = GlobalSize(handle);
    if (size > 0 && size <= kClipboardMax) {
      const auto* bytes = static_cast<const uint8_t*>(GlobalLock(handle));
      if (bytes) {
        std::vector<uint8_t> png(bytes, bytes + size);
        GlobalUnlock(handle);
        return E(Map{{E("png"), E(std::move(png))}});
      }
    }
  }
  if (auto bmp = GetClipboardData(CF_BITMAP)) {
    auto png = BitmapAsPng(static_cast<HBITMAP>(bmp));
    if (!png.empty()) return E(Map{{E("png"), E(std::move(png))}});
  }
  if (auto handle = GetClipboardData(CF_UNICODETEXT)) {
    const auto* text = static_cast<const wchar_t*>(GlobalLock(handle));
    if (text != nullptr) {
      const auto count = GlobalSize(handle) / sizeof(*text);
      const std::string copy = Utf(std::wstring(text, std::find(text, text + count, L'\0')));
      GlobalUnlock(handle);
      return E(Map{{E("text"), E(copy)}});
    }
  }
  return E{};
}

std::wstring UiFont() {
  NONCLIENTMETRICSW m{};
  m.cbSize = sizeof(m);
  if (SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(m), &m, 0)) return m.lfMessageFont.lfFaceName;
  return L"Segoe UI";
}
std::wstring FontName(IDWriteLocalizedStrings* strings, UINT index) {
  UINT length = 0;
  if (!strings || FAILED(strings->GetStringLength(index, &length))) return {};
  std::wstring out(static_cast<size_t>(length) + 1, L'\0');
  if (FAILED(strings->GetString(index, out.data(), length + 1))) return {};
  out.resize(length);
  return out;
}
ComPtr<IDWriteFontCollection> SystemCollection() {
  ComPtr<IDWriteFactory> factory;
  ComPtr<IDWriteFontCollection> fonts;
  if (SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
       reinterpret_cast<IUnknown**>(factory.GetAddressOf())))) {
    factory->GetSystemFontCollection(&fonts, FALSE);
  }
  return fonts;
}
List AllFamilies() {
  auto fonts = SystemCollection();
  List result;
  std::set<std::wstring> names;
  if (!fonts) return result;
  for (UINT i = 0; i < fonts->GetFontFamilyCount(); ++i) {
    ComPtr<IDWriteFontFamily> family;
    ComPtr<IDWriteLocalizedStrings> strings;
    if (SUCCEEDED(fonts->GetFontFamily(i, &family)) && SUCCEEDED(family->GetFamilyNames(&strings))) {
      for (UINT j = 0; j < strings->GetCount(); ++j) {
        auto name = FontName(strings.Get(), j);
        if (!name.empty() && name.front() != L'@') names.insert(std::move(name));
      }
    }
  }
  for (const auto& name : names) result.emplace_back(Utf(name));
  return result;
}
// A real file lets Dart use the very same SFNT/axis path as Android.
std::wstring LocalFontFile(IDWriteFontFace* face) {
  UINT32 count = 0;
  if (!face || FAILED(face->GetFiles(&count, nullptr)) || count != 1) return {};
  IDWriteFontFile* raw = nullptr;
  if (FAILED(face->GetFiles(&count, &raw)) || !raw) return {};
  ComPtr<IDWriteFontFile> file;
  file.Attach(raw);
  ComPtr<IDWriteFontFileLoader> loader;
  ComPtr<IDWriteLocalFontFileLoader> local;
  const void* key = nullptr;
  UINT32 keySize = 0, length = 0;
  if (FAILED(file->GetLoader(&loader)) || FAILED(loader.As(&local)) ||
      FAILED(file->GetReferenceKey(&key, &keySize)) ||
      FAILED(local->GetFilePathLengthFromKey(key, keySize, &length)) || length == 0 || length > 32767) return {};
  std::wstring name(static_cast<size_t>(length) + 1, L'\0');
  if (FAILED(local->GetFilePathFromKey(key, keySize, name.data(), length + 1))) return {};
  name.resize(length);
  return name;
}
List FamilyFaces(const std::wstring& name) {
  List out;
  auto fonts = SystemCollection();
  UINT index = 0;
  BOOL exists = FALSE;
  if (!fonts || FAILED(fonts->FindFamilyName(name.c_str(), &index, &exists)) || !exists) return out;
  ComPtr<IDWriteFontFamily> family;
  if (FAILED(fonts->GetFontFamily(index, &family))) return out;
  for (UINT i = 0; i < family->GetFontCount(); ++i) {
    ComPtr<IDWriteFont> font;
    if (FAILED(family->GetFont(i, &font))) continue;
    ComPtr<IDWriteFontFace> baseFace;
    ComPtr<IDWriteFontFace5> face;
    List axes;
    if (SUCCEEDED(font->CreateFontFace(&baseFace)) && SUCCEEDED(baseFace.As(&face)) && face->HasVariations()) {
      ComPtr<IDWriteFontResource> resource;
      if (SUCCEEDED(face->GetFontResource(&resource))) {
        const UINT count = std::min(resource->GetFontAxisCount(), 64U);
        if (count > 0) {
          std::vector<DWRITE_FONT_AXIS_RANGE> ranges(count);
          std::vector<DWRITE_FONT_AXIS_VALUE> defaults(count);
          if (SUCCEEDED(resource->GetFontAxisRanges(ranges.data(), count)) &&
              SUCCEEDED(resource->GetDefaultFontAxisValues(defaults.data(), count))) {
            for (UINT j = 0; j < count; ++j) {
              const auto tag = static_cast<uint32_t>(ranges[j].axisTag);
              const std::string str{static_cast<char>(tag), static_cast<char>(tag >> 8),
                  static_cast<char>(tag >> 16), static_cast<char>(tag >> 24)};
              axes.emplace_back(Map{{E("tag"), E(str)}, {E("min"), E(static_cast<double>(ranges[j].minValue))},
                  {E("max"), E(static_cast<double>(ranges[j].maxValue))},
                  {E("default"), E(static_cast<double>(defaults[j].value))}});
            }
          }
        }
      }
    }
    ComPtr<IDWriteLocalizedStrings> faces;
    font->GetFaceNames(&faces);
    out.emplace_back(Map{{E("family"), E(Utf(name))}, {E("fullName"), E(Utf(name))},
      {E("id"), E(Utf(name) + ":" + std::to_string(i))},
      {E("subfamily"), E(Utf(FontName(faces.Get(), 0)))},
      {E("weight"), E(static_cast<int>(font->GetWeight()))},
      {E("italic"), E(font->GetStyle() != DWRITE_FONT_STYLE_NORMAL)},
      {E("axes"), E(std::move(axes))},
      {E("sourceFile"), E(Utf(LocalFontFile(baseFace.Get())))},
      {E("faceIndex"), E(baseFace ? static_cast<int>(baseFace->GetIndex()) : 0)}});
  }
  return out;
}
}  // namespace

struct DesktopHost::Impl {
  struct Aux {
    Impl* host;
    bool fair;
    HWND window = nullptr;
    std::vector<HWND> controls;
    std::vector<Frame> thumbnails;
    Frame preview;
    std::wstring status;
    int columns = 4, scroll = 0, destination = 0;
    int workers = 1, rowHeight = 130, statusTop = 40;
    double zoom = 1.0, panX = 0, panY = 0;
    POINT dragAnchor{};
    bool dragging = false;
    HWND viewStatus = nullptr;
    HFONT font = nullptr;
    Aux(Impl* h, bool f) : host(h), fair(f) {}
    ~Aux() { if (window) DestroyWindow(window); }

    enum { Input=101, CopySeed, Refresh, Copy, Quick, Save, Columns, More, Workers,
           WidthSlider, RowHeight, HeightSlider, ActualSize, ViewStatus, OpenFair };

    void Register() {
      WNDCLASSW w{};
      w.lpszClassName = kAuxClass;
      w.hInstance = GetModuleHandleW(nullptr);
      w.lpfnWndProc = WndProc;
      w.style = CS_DBLCLKS;
      w.hCursor = LoadCursorW(nullptr, IDC_ARROW);
      w.hIcon = LoadIconW(w.hInstance, MAKEINTRESOURCEW(IDI_APP_ICON));
      w.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
      RegisterClassW(&w);
    }
    void Show() {
      if (window) { ShowWindow(window, SW_RESTORE); SetForegroundWindow(window); return; }
      Register();
      RECT work{};
      const HMONITOR monitor = MonitorFromWindow(host->owner, MONITOR_DEFAULTTONEAREST);
      MONITORINFO info{};
      info.cbSize = sizeof(info);
      if (GetMonitorInfoW(monitor, &info)) work = info.rcWork;
      else SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
      columns = std::clamp(static_cast<int>(Pref(L"fairColumns", 4)), 1, 10);
      workers = std::clamp(static_cast<int>(Pref(L"fairWorkers", 1)), 1, 2);
      rowHeight = std::clamp(static_cast<int>(Pref(L"fairRowHeight", 130)), 70, 600);
      const bool first = fair && Pref(L"fairWidth", 0) == 0;
      const int w = std::min(static_cast<int>(work.right - work.left),
        Pixels(host->owner, fair ? static_cast<int>(Pref(L"fairWidth", 1120)) : 860));
      const int h = std::min(static_cast<int>(work.bottom - work.top),
        Pixels(host->owner, fair ? static_cast<int>(Pref(L"fairHeight", 760)) : 560));
      window = CreateWindowExW(0, kAuxClass, fair ? L"MusicCardX | 种子博览会" : L"MusicCardX | 实时预览",
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | (fair ? WS_VSCROLL : 0),
        work.left + (work.right-work.left-w)/2, work.top + (work.bottom-work.top-h)/2,
        w, h, nullptr, nullptr, GetModuleHandleW(nullptr), this);
      if (window) ShowWindow(window, (first || (fair && Pref(L"fairMax", 0))) ? SW_MAXIMIZE : (fair ? SW_SHOW : SW_SHOWNOACTIVATE));
    }
    HWND Control(const wchar_t* klass, const wchar_t* text, DWORD flags, int id) {
      return CreateWindowW(klass, text, WS_VISIBLE | WS_CHILD | WS_TABSTOP | flags,
          0, 0, 10, 10, window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
          GetModuleHandleW(nullptr), nullptr);
    }
    void Init() {
      if (fair) {
        INITCOMMONCONTROLSEX common{};
        common.dwSize = sizeof(common);
        common.dwICC = ICC_BAR_CLASSES;
        InitCommonControlsEx(&common);
        controls = {Control(L"STATIC", L"每行显示 (1–10)", SS_LEFT, 0),
          Control(L"EDIT", std::to_wstring(columns).c_str(), WS_BORDER | ES_NUMBER | ES_CENTER, Columns),
          Control(L"STATIC", L"并行渲染 (1–2)", SS_LEFT, 0),
          Control(L"EDIT", std::to_wstring(workers).c_str(), WS_BORDER | ES_NUMBER | ES_CENTER, Workers),
          Control(L"BUTTON", L"加载更多", BS_PUSHBUTTON, More),
          Control(TRACKBAR_CLASSW, L"每行显示", TBS_HORZ | TBS_NOTICKS, WidthSlider),
          Control(L"STATIC", L"行高 (70–600)", SS_LEFT, 0),
          Control(L"EDIT", std::to_wstring(rowHeight).c_str(), WS_BORDER | ES_NUMBER | ES_CENTER, RowHeight),
          Control(TRACKBAR_CLASSW, L"行高", TBS_HORZ | TBS_NOTICKS, HeightSlider)};
        if (controls[5]) {
          SendMessageW(controls[5], TBM_SETRANGE, TRUE, MAKELPARAM(1, 10));
          SendMessageW(controls[5], TBM_SETPOS, TRUE, columns);
        }
        if (controls[8]) {
          SendMessageW(controls[8], TBM_SETRANGE, TRUE, MAKELPARAM(70, 600));
          SendMessageW(controls[8], TBM_SETPOS, TRUE, rowHeight);
        }
      } else {
        controls = {Control(L"BUTTON", L"Input", BS_PUSHBUTTON, Input),
          Control(L"BUTTON", L"Copy seed", BS_PUSHBUTTON, CopySeed),
          Control(L"BUTTON", L"刷新", BS_PUSHBUTTON, Refresh),
          Control(L"BUTTON", L"复制", BS_PUSHBUTTON, Copy),
          Control(L"BUTTON", L"快速保存", BS_PUSHBUTTON, Quick),
          Control(L"BUTTON", L"保存", BS_PUSHBUTTON, Save),
          Control(L"BUTTON", L"原像素 1:1", BS_PUSHBUTTON, ActualSize),
          Control(L"BUTTON", L"博览会", BS_PUSHBUTTON, OpenFair)};
        viewStatus = Control(L"STATIC", L"", SS_LEFT | SS_ENDELLIPSIS, ViewStatus);
      }
      Layout();
    }
    void Layout() {
      RECT bounds{};
      GetClientRect(window, &bounds);
      const int dpi = static_cast<int>(GetDpiForWindow(window));
      const int h = Pixels(window, 28), gap = Pixels(window, 6);
      int x = gap, y = gap;
      const int previewWidths[] = {62, 96, 56, 56, 78, 56, 92, 76};
      const int fairWidths[] = {101, 38, 101, 38, 85, 115, 102, 49, 115};
      HFONT next = CreateFontW(-MulDiv(10, dpi, 72), 0, 0, 0, FW_NORMAL, 0, 0, 0,
          DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
          ANTIALIASED_QUALITY, DEFAULT_PITCH, UiFont().c_str());
      for (size_t i = 0; i < controls.size(); ++i) {
        const int width = Pixels(window, fair ? fairWidths[i] : previewWidths[i]);
        if (x + width > bounds.right && x > gap) { x = gap; y += h + gap; }
        MoveWindow(controls[i], x, y, width, h, TRUE);
        SendMessageW(controls[i], WM_SETFONT, reinterpret_cast<WPARAM>(next ? next : GetStockObject(DEFAULT_GUI_FONT)), TRUE);
        x += width + gap;
      }
      statusTop = y + h + gap;
      if (viewStatus) {
        MoveWindow(viewStatus, gap, statusTop, std::max(0, static_cast<int>(bounds.right) - gap * 2), Pixels(window, 24), TRUE);
        SendMessageW(viewStatus, WM_SETFONT, reinterpret_cast<WPARAM>(next ? next : GetStockObject(DEFAULT_GUI_FONT)), TRUE);
      }
      UpdateStatus();
      if (font) DeleteObject(font);
      font = next;
      UpdateScroll();
      InvalidateRect(window, nullptr, FALSE);
    }
    int Top() const { return statusTop + Pixels(window, 25); }
    int TileH() const { return Pixels(window, rowHeight); }
    void UpdateStatus() const {
      if (!viewStatus) return;
      std::wstring value = status;
      if (preview.w > 0) {
        value += L"   原图 " + std::to_wstring(preview.w) + L"×" +
                 std::to_wstring(preview.h) + L"  " +
                 std::to_wstring(static_cast<int>(zoom * 100 + .5)) + L"%  " +
                 L"平移 " + std::to_wstring(static_cast<int>(panX)) + L"," +
                 std::to_wstring(static_cast<int>(panY));
      }
      SetWindowTextW(viewStatus, value.c_str());
    }
    void UpdatePreview() {
      RECT box{};
      GetClientRect(window, &box);
      const double xLimit = std::max(0.0, (box.right + preview.w * zoom) / 2.0 - 24);
      const double yLimit = std::max(0.0, (box.bottom - Top() + preview.h * zoom) / 2.0 - 24);
      panX = std::clamp(panX, -xLimit, xLimit);
      panY = std::clamp(panY, -yLimit, yLimit);
      UpdateStatus();
      InvalidateRect(window, nullptr, FALSE);
    }
    int MaxScroll() const {
      RECT box{};
      GetClientRect(window, &box);
      const int rows = (static_cast<int>(thumbnails.size()) + columns - 1) / columns;
      return std::max(0, rows * TileH() - std::max(0, static_cast<int>(box.bottom) - Top()));
    }
    void UpdateScroll() {
      if (!fair) return;
      scroll = std::clamp(scroll, 0, MaxScroll());
      destination = std::clamp(destination, 0, MaxScroll());
      SCROLLINFO si{};
      si.cbSize = sizeof(si);
      si.fMask = SIF_RANGE | SIF_POS | SIF_PAGE;
      RECT rect{};
      GetClientRect(window, &rect);
      si.nPage = std::max(1, static_cast<int>(rect.bottom) - Top());
      si.nMax = MaxScroll() + static_cast<int>(si.nPage) - 1;
      si.nPos = scroll;
      SetScrollInfo(window, SB_VERT, &si, TRUE);
    }
    void MoveScroll(int target, bool smooth) {
      destination = std::clamp(target, 0, MaxScroll());
      if (smooth) SetTimer(window, 2, 15, nullptr);
      else { scroll = destination; UpdateScroll(); InvalidateRect(window, nullptr, FALSE); }
    }
    void Draw() {
      PAINTSTRUCT ps{};
      HDC display = BeginPaint(window, &ps);
      RECT rect{};
      GetClientRect(window, &rect);
      HDC dc = CreateCompatibleDC(display);
      HBITMAP surface = dc ? CreateCompatibleBitmap(display, rect.right, rect.bottom) : nullptr;
      if (!dc || !surface) {
        if (dc) DeleteDC(dc);
        EndPaint(window, &ps);
        return;
      }
      HGDIOBJ older = SelectObject(dc, surface);
      HGDIOBJ oldFont = SelectObject(dc, font ? font : GetStockObject(DEFAULT_GUI_FONT));
      FillRect(dc, &rect, GetSysColorBrush(COLOR_WINDOW));
      SetBkMode(dc, TRANSPARENT);
      SetTextColor(dc, GetSysColor(COLOR_WINDOWTEXT));
      if (fair) {
        RECT banner{Pixels(window, 8), statusTop, rect.right, Top()};
        const std::wstring count = L"点选种子 | " + std::to_wstring(thumbnails.size()) + L" 张";
        DrawTextW(dc, count.c_str(), -1, &banner, DT_SINGLELINE | DT_END_ELLIPSIS);
        IntersectClipRect(dc, 0, Top(), rect.right, rect.bottom);
        for (size_t i = 0; i < thumbnails.size(); ++i) {
          const int y = Top() + static_cast<int>(i) / columns * TileH() - scroll;
          if (y + TileH() <= Top() || y >= rect.bottom) continue;
          const int span = std::max(1, static_cast<int>(rect.right) / columns);
          const int x = static_cast<int>(i % columns) * span;
          RECT tile{x + 4, y + 4, x + span - 4, y + TileH() - 4};
          FillRect(dc, &tile, GetSysColorBrush(COLOR_BTNFACE));
          RECT image{tile.left+4, tile.top+4, tile.right-4, tile.bottom-Pixels(window, 20)};
          thumbnails[i].Paint(dc, image);
          RECT caption{tile.left, image.bottom, tile.right, tile.bottom};
          DrawTextW(dc, thumbnails[i].name.c_str(), -1, &caption, DT_CENTER | DT_SINGLELINE);
        }
      } else {
        IntersectClipRect(dc, 0, Top(), rect.right, rect.bottom);
        const int w = static_cast<int>(preview.w * zoom + .5);
        const int h = static_cast<int>(preview.h * zoom + .5);
        preview.Blit(dc, (rect.right - w) / 2 + static_cast<int>(panX),
                     Top() + (rect.bottom - Top() - h) / 2 + static_cast<int>(panY),
                     w, h);
      }
      BitBlt(display, 0, 0, rect.right, rect.bottom, dc, 0, 0, SRCCOPY);
      SelectObject(dc, oldFont);
      SelectObject(dc, older);
      DeleteObject(surface);
      DeleteDC(dc);
      EndPaint(window, &ps);
    }
    void Close() {
      if (fair) {
        WINDOWPLACEMENT place{};
        place.length = sizeof(place);
        if (GetWindowPlacement(window, &place)) {
          const int dpi = std::max(1, static_cast<int>(GetDpiForWindow(window)));
          SetPref(L"fairWidth", MulDiv(place.rcNormalPosition.right-place.rcNormalPosition.left, 96, dpi));
          SetPref(L"fairHeight", MulDiv(place.rcNormalPosition.bottom-place.rcNormalPosition.top, 96, dpi));
          SetPref(L"fairMax", IsZoomed(window) ? 1 : 0);
        }
      }
      DestroyWindow(window);
    }
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp) {
      switch (msg) {
        case WM_CREATE: Init(); return 0;
        case WM_SIZE: if (!controls.empty()) Layout(); return 0;
        case WM_ERASEBKGND: return 1;
        case WM_PAINT: Draw(); return 0;
        case WM_GETMINMAXINFO: {
          auto* m = reinterpret_cast<MINMAXINFO*>(lp);
          m->ptMinTrackSize.x = Pixels(window, 440);
          m->ptMinTrackSize.y = Pixels(window, 260);
          return 0;
        }
        case WM_DPICHANGED: {
          const RECT* place = reinterpret_cast<RECT*>(lp);
          SetWindowPos(window, nullptr, place->left, place->top, place->right-place->left,
                       place->bottom-place->top, SWP_NOACTIVATE | SWP_NOZORDER);
          Layout();
          return 0;
        }
        case WM_MOUSEWHEEL: {
          if (!fair) {
            POINT cursor{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(window, &cursor);
            if (cursor.y < Top()) return 0;
            RECT box{};
            GetClientRect(window, &box);
            const double oldZoom = zoom;
            zoom = std::clamp(zoom * (1.0 + (GET_WHEEL_DELTA_WPARAM(wp) / 120.0) * .16), .25, 6.0);
            const double x = cursor.x - box.right / 2.0;
            const double y = cursor.y - (box.bottom + Top()) / 2.0;
            panX = x - (x - panX) * zoom / oldZoom;
            panY = y - (y - panY) * zoom / oldZoom;
            UpdatePreview();
            return 0;
          }
          const int amount = MulDiv(GET_WHEEL_DELTA_WPARAM(wp), Pixels(window, 85), WHEEL_DELTA);
          const int base = (destination-scroll)*amount > 0 ? scroll : destination;
          MoveScroll(scroll + std::clamp(base - scroll - amount, -Pixels(window, 240), Pixels(window, 240)), true);
          return 0;
        }
        case WM_HSCROLL:
          if (fair && controls.size() == 9) {
            const auto slider = reinterpret_cast<HWND>(lp);
            if (slider == controls[5]) {
              columns = static_cast<int>(SendMessageW(slider, TBM_GETPOS, 0, 0));
              SetPref(L"fairColumns", columns);
              SetWindowTextW(controls[1], std::to_wstring(columns).c_str());
              MoveScroll(0, false);
              return 0;
            }
            if (slider == controls[8]) {
              const int previous = TileH();
              rowHeight = static_cast<int>(SendMessageW(slider, TBM_GETPOS, 0, 0));
              SetPref(L"fairRowHeight", rowHeight);
              SetWindowTextW(controls[7], std::to_wstring(rowHeight).c_str());
              MoveScroll(MulDiv(scroll, TileH(), previous), false);
              return 0;
            }
          }
          break;
        case WM_VSCROLL:
          if (fair) {
            int to = scroll;
            switch (LOWORD(wp)) {
              case SB_LINEUP: to -= Pixels(window, 32); break;
              case SB_LINEDOWN: to += Pixels(window, 32); break;
              case SB_PAGEUP: to -= TileH()*2; break;
              case SB_PAGEDOWN: to += TileH()*2; break;
              case SB_THUMBPOSITION:
              case SB_THUMBTRACK: {
                SCROLLINFO si{};
                si.cbSize = sizeof(si); si.fMask = SIF_TRACKPOS;
                GetScrollInfo(window, SB_VERT, &si); to = si.nTrackPos;
              }
            }
            MoveScroll(to, false);
            return 0;
          }
          break;
        case WM_TIMER:
          if (wp == 2) {
            const int distance = destination - scroll, step = Pixels(window, 13);
            scroll += std::clamp(distance, -step, step);
            if (scroll == destination) KillTimer(window, 2);
            UpdateScroll(); InvalidateRect(window, nullptr, FALSE);
            return 0;
          }
          break;
        case WM_LBUTTONDOWN:
          if (!fair && preview.w > 0 && GET_Y_LPARAM(lp) >= Top()) {
            dragAnchor = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            dragging = true;
            SetCapture(window);
            SetCursor(LoadCursorW(nullptr, IDC_SIZEALL));
            return 0;
          }
          break;
        case WM_MOUSEMOVE:
          if (!fair && dragging) {
            const POINT next{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            panX += next.x - dragAnchor.x;
            panY += next.y - dragAnchor.y;
            dragAnchor = next;
            UpdatePreview();
            return 0;
          }
          break;
        case WM_LBUTTONDBLCLK:
          if (!fair && GET_Y_LPARAM(lp) >= Top()) {
            zoom = 1.0;
            panX = panY = 0;
            UpdatePreview();
            return 0;
          }
          break;
        case WM_CAPTURECHANGED:
          dragging = false;
          break;
        case WM_LBUTTONUP: {
          if (!fair) {
            if (dragging) { dragging = false; ReleaseCapture(); }
            return 0;
          }
          if (HIWORD(lp) < Top()) break;
          RECT rect{};
          GetClientRect(window, &rect);
          const int span = std::max(1, static_cast<int>(rect.right) / columns);
          const int col = LOWORD(lp) / span;
          if (col >= columns) return 0;
          const int idx = ((HIWORD(lp) - Top() + scroll) / TileH()) * columns + col;
          if (idx >= 0 && static_cast<size_t>(idx) < thumbnails.size()) {
            host->Event("fairSelect", E(Utf(thumbnails[idx].name)));
            Close();
          }
          return 0;
        }
        case WM_COMMAND: {
          const int id = LOWORD(wp);
          if (id == Columns || id == Workers || id == RowHeight) {
            if (HIWORD(wp) != EN_KILLFOCUS) return 0;
            wchar_t b[12]{};
            auto entry = reinterpret_cast<HWND>(lp);
            GetWindowTextW(entry, b, 12);
            if (id == Columns) {
              columns = std::clamp(static_cast<int>(wcstol(b, nullptr, 10)), 1, 10);
              SetPref(L"fairColumns", columns);
              SetWindowTextW(entry, std::to_wstring(columns).c_str());
              if (controls.size() == 9 && controls[5]) SendMessageW(controls[5], TBM_SETPOS, TRUE, columns);
              MoveScroll(0, false);
            } else {
              if (id == RowHeight) {
                const int previous = TileH();
                rowHeight = std::clamp(static_cast<int>(wcstol(b, nullptr, 10)), 70, 600);
                SetPref(L"fairRowHeight", rowHeight);
                SetWindowTextW(entry, std::to_wstring(rowHeight).c_str());
                if (controls.size() == 9 && controls[8]) SendMessageW(controls[8], TBM_SETPOS, TRUE, rowHeight);
                MoveScroll(MulDiv(scroll, TileH(), previous), false);
                return 0;
              }
              workers = std::clamp(static_cast<int>(wcstol(b, nullptr, 10)), 1, 2);
              SetPref(L"fairWorkers", workers);
              SetWindowTextW(entry, std::to_wstring(workers).c_str());
            }
            return 0;
          }
          if (HIWORD(wp) == BN_CLICKED) {
            switch (id) {
              case Input: SetForegroundWindow(host->owner); host->Event("seedInput"); break;
              case Refresh: host->Event("seedRefresh"); break;
              case CopySeed: host->Event("seedCopy"); break;
              case Copy: host->Event("exportCopy"); break;
              case Quick: host->Event("exportQuick"); break;
              case Save: SetForegroundWindow(host->owner); host->Event("exportAs"); break;
              case More: host->Event("fairMore"); break;
              case ActualSize: zoom = 1.0; panX = panY = 0; UpdatePreview(); break;
              case OpenFair: SetForegroundWindow(host->owner); host->Event("fairOpen"); break;
            }
            return 0;
          }
          break;
        }
        case WM_CLOSE: Close(); return 0;
        case WM_DESTROY:
          controls.clear(); thumbnails.clear(); preview = {}; status.clear();
          scroll = destination = 0; zoom = 1; panX = panY = 0; dragging = false; viewStatus = nullptr;
          if (font) { DeleteObject(font); font = nullptr; }
          if (!host->shuttingDown) host->Event(fair ? "fairClosed" : "previewClosed");
          return 0;
        case WM_NCDESTROY: {
          HWND old = window;
          window = nullptr;
          SetWindowLongPtrW(old, GWLP_USERDATA, 0);
          return DefWindowProcW(old, msg, wp, lp);
        }
      }
      return DefWindowProcW(window, msg, wp, lp);
    }
    static LRESULT CALLBACK WndProc(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
      auto* self = reinterpret_cast<Aux*>(GetWindowLongPtrW(window, GWLP_USERDATA));
      if (msg == WM_NCCREATE) {
        self = static_cast<Aux*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
        self->window = window;
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
      }
      return self ? self->Handle(msg, wp, lp) : DefWindowProcW(window, msg, wp, lp);
    }
  };

  HWND owner, view;
  bool ready = false, closing = false, approved = false, shuttingDown = false;
  std::unique_ptr<flutter::MethodChannel<E>> channel;
  Aux preview{this, false}, fair{this, true};

  Impl(HWND hwnd, HWND child, flutter::BinaryMessenger* messenger) : owner(hwnd), view(child) {
    DragAcceptFiles(owner, TRUE);
    DragAcceptFiles(view, TRUE);
    SetWindowSubclass(view, DropSubclass, 1, reinterpret_cast<DWORD_PTR>(owner));
    channel = std::make_unique<flutter::MethodChannel<E>>(messenger,
      "com.iqonli.musiccardx/windows2", &flutter::StandardMethodCodec::GetInstance());
    channel->SetMethodCallHandler([this](const auto& call, auto result) {
      try { Method(call, *result); }
      catch (const std::exception&) { result->Error("NATIVE", "Windows 本机操作失败"); }
    });
  }
  ~Impl() {
    shuttingDown = true;
    RemoveWindowSubclass(view, DropSubclass, 1);
    channel->SetMethodCallHandler(nullptr);
  }
  void Event(const char* event, E args = E{}) {
    channel->InvokeMethod(event, std::make_unique<E>(std::move(args)));
  }
  void Method(const flutter::MethodCall<E>& call, flutter::MethodResult<E>& result) {
    static const Map empty;
    const auto* values = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    const Map& args = values ? *values : empty;
    const auto& name = call.method_name();
    if (name == "browse" || name == "saveDialog") {
      E selected;
      if (SUCCEEDED(Browse(owner, args, name == "saveDialog", selected))) result.Success(selected);
      else result.Error("FILE_DIALOG", "无法打开系统文件对话框");
    } else if (name == "fontFamilies") result.Success(E(AllFamilies()));
    else if (name == "fontFaces") result.Success(E(FamilyFaces(Wide(String(At(args, "font"))))));
    else if (name == "uiFont") result.Success(E(Utf(UiFont())));
    else if (name == "copyImage") {
      if (CopyImage(owner, args)) result.Success();
      else result.Error("CLIPBOARD", "剪贴板忙或图片无法复制");
    } else if (name == "pasteData") result.Success(PasteData(owner));
    else if (name == "openUrl") {
      const auto url = Wide(String(At(args, "url")));
      if ((url.rfind(L"https://", 0) == 0 || url.rfind(L"http://", 0) == 0) &&
          reinterpret_cast<INT_PTR>(ShellExecuteW(owner, L"open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32) result.Success();
      else result.Error("URL", "无法打开网页");
    } else if (name == "reviewFoobar") {
      const std::wstring summary = Wide(String(At(args, "summary")));
      if (summary.empty() || summary.size() > 2400) {
        result.Error("FOOBAR_INPUT", "无法显示该本机请求");
      } else {
        FlashWindow(owner, TRUE);
        const int accepted = MessageBoxW(owner, summary.c_str(), L"MusicCardX | foobar2000",
            MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2);
        result.Success(E(accepted == IDYES));
      }
    } else if (name == "rendererSetting") {
      const int choice = MessageBoxW(owner,
          L"选“是”启用 Impeller（实验），选“否”使用 Skia。下次启动生效。", L"图形引擎",
          MB_YESNOCANCEL | MB_ICONINFORMATION | MB_DEFBUTTON2);
      if (choice == IDCANCEL || SetPref(L"impeller", choice == IDYES ? 1 : 0)) result.Success();
      else result.Error("RENDERER", "图形引擎设置无法保存");
    } else if (name == "showPreview") { preview.Show(); result.Success(); }
    else if (name == "showFair") { fair.Show(); result.Success(); }
    else if (name == "fairWorkerCount") result.Success(E(fair.workers));
    else if (name == "previewStatus") {
      preview.status = Wide(String(At(args, "size"))) + L"  ";
      const auto ms = Number(At(args, "ms"), -1);
      if (ms >= 0) preview.status += std::to_wstring(ms) + L"ms   ";
      if (auto scale = std::get_if<double>(&At(args, "scale"))) {
        wchar_t text[40]{};
        swprintf_s(text, L"%.3g×  ", *scale);
        preview.status += text;
      }
      preview.status += L"种子 " + Wide(String(At(args, "seed"))) + L"  " + Wide(String(At(args, "status")));
      if (preview.window) {
        if (preview.controls.size() >= 8) EnableWindow(preview.controls[7], Flag(At(args, "seeded")));
        preview.UpdateStatus();
      }
      result.Success();
    } else if (name == "previewFrame") {
      if (!preview.window) {
        result.Success();
      } else if (preview.preview.Load(args, kClipboardMax)) {
        preview.UpdatePreview();
        result.Success();
      } else {
        result.Error("PREVIEW_LIMIT", "无法在预览中保留此原图（请减少输出倍率）");
      }
    } else if (name == "fairThumbnail") {
      if (fair.window && fair.thumbnails.size() < 100) {
        Frame frame;
        if (frame.Load(args, 600U * 1024U)) {
          fair.thumbnails.push_back(std::move(frame));
          fair.UpdateScroll(); InvalidateRect(fair.window, nullptr, FALSE);
        }
      } else if (fair.window && fair.controls.size() >= 5) {
        // Bound memory even if the user keeps requesting more.
        EnableWindow(fair.controls[4], FALSE);
      }
      result.Success();
    } else if (name == "editorReady") { ready = true; result.Success(); }
    else if (name == "closeApproved") {
      approved = true; result.Success(); PostMessageW(owner, WM_CLOSE, 0, 0);
    } else result.NotImplemented();
  }
};
DesktopHost::DesktopHost(HWND owner, HWND view, flutter::BinaryMessenger* messenger)
    : impl_(std::make_unique<Impl>(owner, view, messenger)) {}
DesktopHost::~DesktopHost() = default;
bool DesktopHost::Message(UINT msg, WPARAM wp, LPARAM) {
  if (msg == WM_DROPFILES || msg == kDropMessage) {
    auto drop = reinterpret_cast<HDROP>(wp);
    auto paths = DropPaths(drop); DragFinish(drop);
    if (impl_->ready) impl_->Event("drop", E(std::move(paths)));
    return true;
  }
  if (msg == WM_CLOSE && impl_->ready && !impl_->approved) {
    if (!impl_->closing) {
      impl_->closing = true;
      SetTimer(impl_->owner, 83, 4500, nullptr);
      impl_->Event("closeRequest");
    } else {
      impl_->approved = true;
      return false;
    }
    return true;
  }
  if (msg == WM_TIMER && wp == 83) {
    KillTimer(impl_->owner, 83);
    impl_->approved = true;
    PostMessageW(impl_->owner, WM_CLOSE, 0, 0);
    return true;
  }
  return false;
}
bool DesktopHost::WantsImpeller(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (arg == "--renderer=skia") return false;
    if (arg == "--renderer=impeller") return true;
  }
  return Pref(L"impeller", 0) != 0;
}
