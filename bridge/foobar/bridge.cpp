// MusicCardX: optional offline foobar2000 courier. LGPL-3.0-or-later.
#define NOMINMAX
#include <windows.h>
#include <shlobj.h>
#include <shellapi.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cwchar>
#include <string>
#include <vector>

namespace {
constexpr DWORD kMetadata = 256 * 1024;
constexpr DWORD kCover = 20 * 1024 * 1024;
constexpr unsigned kQueueLimit = 12;
constexpr uint64_t kRetain1Day = 24ull * 60 * 60 * 10000000;
constexpr char kMagic[8] = {'M','C','X','F','B','1',0,0};

class FileHandle {
 public:
  explicit FileHandle(HANDLE handle) : handle_(handle) {}
  ~FileHandle() { if (valid()) CloseHandle(handle_); }
  bool valid() const { return handle_ != INVALID_HANDLE_VALUE; }
  HANDLE get() const { return handle_; }
 private:
  HANDLE handle_;
};

std::wstring Folder() {
  PWSTR user = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &user))) return {};
  std::wstring value(user);
  CoTaskMemFree(user);
  return value;
}

bool SafeDirectory(const std::wstring& path) {
  if (!CreateDirectoryW(path.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) return false;
  const DWORD attrs = GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) && !(attrs & FILE_ATTRIBUTE_REPARSE_POINT);
}

bool ValidId(const std::wstring& s) {
  return s.size() == 32 && std::all_of(s.begin(), s.end(), [](wchar_t c) {
    return (c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f');
  });
}
bool ReadRegular(const std::wstring& path, DWORD limit, std::vector<uint8_t>& bytes) {
  FileHandle file(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, nullptr));
  if (!file.valid() || GetFileType(file.get()) != FILE_TYPE_DISK) return false;
  BY_HANDLE_FILE_INFORMATION info{};
  if (!GetFileInformationByHandle(file.get(), &info) ||
      (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) ||
      info.nFileSizeHigh || info.nFileSizeLow == 0 || info.nFileSizeLow > limit) return false;
  bytes.resize(info.nFileSizeLow);
  DWORD read = 0;
  return ReadFile(file.get(), bytes.data(), info.nFileSizeLow, &read, nullptr) &&
      read == info.nFileSizeLow;
}
bool WriteFully(HANDLE file, const void* bytes, DWORD length) {
  DWORD written = 0;
  return WriteFile(file, bytes, length, &written, nullptr) && written == length;
}
bool ValidUtf8(const std::vector<uint8_t>& utf8) {
  return MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      reinterpret_cast<const char*>(utf8.data()), static_cast<int>(utf8.size()), nullptr, 0) > 0;
}
uint32_t Big32(const uint8_t* b) {
  return (uint32_t(b[0]) << 24) | (uint32_t(b[1]) << 16) | (uint32_t(b[2]) << 8) | b[3];
}
bool ValidatePng(const std::vector<uint8_t>& bytes) {
  constexpr std::array<uint8_t, 16> start = {137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82};
  if (bytes.size() < 45 || !std::equal(start.begin(), start.end(), bytes.begin())) return false;
  const auto width = Big32(bytes.data() + 16), height = Big32(bytes.data() + 20);
  return width > 0 && width <= 2048 && height > 0 && height <= 2048;
}
void Little32(uint8_t* b, DWORD n) {
  for (unsigned i = 0; i < 4; ++i) b[i] = static_cast<uint8_t>(n >> (8*i));
}
void Status(const std::wstring& root, const std::wstring& id, const char* text) {
  const auto path = root + L"\\receipts\\" + id + L".txt";
  FileHandle file(CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr,
      CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
  if (file.valid()) WriteFully(file.get(), text, static_cast<DWORD>(std::char_traits<char>::length(text)));
}

unsigned QueueSize(const std::wstring& root) {
  FILETIME nowTime{};
  GetSystemTimeAsFileTime(&nowTime);
  ULARGE_INTEGER now{};
  now.HighPart = nowTime.dwHighDateTime; now.LowPart = nowTime.dwLowDateTime;
  WIN32_FIND_DATAW item{};
  const auto queue = root + L"\\inbox\\";
  HANDLE dir = FindFirstFileW((queue + L"*.mcxb").c_str(), &item);
  if (dir == INVALID_HANDLE_VALUE) return 0;
  unsigned count = 0;
  do {
    if (item.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) continue;
    const std::wstring name(item.cFileName);
    if (name.size() != 37 || !ValidId(name.substr(0, 32))) continue;
    ULARGE_INTEGER stamp{};
    stamp.HighPart = item.ftLastWriteTime.dwHighDateTime; stamp.LowPart = item.ftLastWriteTime.dwLowDateTime;
    if (now.QuadPart > stamp.QuadPart && now.QuadPart - stamp.QuadPart > kRetain1Day &&
        DeleteFileW((queue + name).c_str())) continue;
    ++count;
  } while (FindNextFileW(dir, &item));
  FindClose(dir);
  return count;
}

int Send(const std::wstring& id) {
  std::wstring root = Folder();
  if (root.empty()) return 2;
  for (auto part : {L"IQ Online Studio", L"MusicCardX", L"FoobarBridgeV1"}) {
    root += L"\\"; root += part;
    if (!SafeDirectory(root)) return 3;
  }
  for (auto part : {L"draft", L"inbox", L"receipts"}) {
    if (!SafeDirectory(root + L"\\" + part)) return 3;
  }
  const auto draft = root + L"\\draft\\" + id;
  const auto coverPath = draft + L".png";
  const auto metadataPath = draft + L".json";
  const auto put = root + L"\\inbox\\" + id;
  if (QueueSize(root) >= kQueueLimit) { Status(root, id, "queue-full"); return 4; }
  if (GetFileAttributesW((put + L".mcxb").c_str()) != INVALID_FILE_ATTRIBUTES ||
      GetFileAttributesW((root + L"\\receipts\\" + id + L".txt").c_str()) != INVALID_FILE_ATTRIBUTES) return 5;
  std::vector<uint8_t> metadata, cover;
  if (!ReadRegular(metadataPath, kMetadata, metadata) || !ValidUtf8(metadata)) {
    Status(root, id, "invalid-metadata"); return 6;
  }
  const DWORD coverAttrs = GetFileAttributesW(coverPath.c_str());
  if (coverAttrs != INVALID_FILE_ATTRIBUTES &&
      (!ReadRegular(coverPath, kCover, cover) || !ValidatePng(cover))) {
    Status(root, id, "invalid-cover"); return 7;
  }
  const auto temporary = put + L".tmp";
  bool written = false;
  {
    FileHandle sink(CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr,
        CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (sink.valid()) {
      uint8_t lens[8]{};
      Little32(lens, static_cast<DWORD>(metadata.size()));
      Little32(lens + 4, static_cast<DWORD>(cover.size()));
      written = WriteFully(sink.get(), kMagic, sizeof(kMagic)) &&
          WriteFully(sink.get(), lens, sizeof(lens)) &&
          WriteFully(sink.get(), metadata.data(), static_cast<DWORD>(metadata.size())) &&
          (cover.empty() || WriteFully(sink.get(), cover.data(), static_cast<DWORD>(cover.size()))) &&
          FlushFileBuffers(sink.get());
    } else {
      return 8;  // Do not remove somebody else's existing temp file.
    }
  }
  if (!written || !MoveFileExW(temporary.c_str(), (put + L".mcxb").c_str(), MOVEFILE_WRITE_THROUGH)) {
    DeleteFileW(temporary.c_str());
    Status(root, id, "io-error");
    return 8;
  }
  DeleteFileW(metadataPath.c_str());
  if (!cover.empty()) DeleteFileW(coverPath.c_str());
  return 0;
}
}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int argc = 0;
  auto argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return 1;
  std::wstring id;
  if (argc == 3 && std::wstring(argv[1]) == L"--send") id = argv[2];
  LocalFree(argv);
  return ValidId(id) ? Send(id) : 1;
}
